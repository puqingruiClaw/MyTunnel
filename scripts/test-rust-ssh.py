"""Run loopback integration tests. The test environment needs asyncssh and bcrypt."""
import asyncio
from contextlib import contextmanager
import json
import os
from pathlib import Path
import secrets
import socket
import subprocess
import tempfile
import time

import asyncssh


@contextmanager
def isolated_agent(directory):
    address = directory / "agent.sock"
    with subprocess.Popen(["/usr/bin/ssh-agent", "-D", "-a", str(address)],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as process:
        try:
            deadline = time.monotonic() + 5
            while not address.exists():
                if process.poll() is not None or time.monotonic() > deadline:
                    raise RuntimeError("Fixture ssh-agent did not start")
                time.sleep(0.02)
            yield address
        finally:
            process.terminate()


class Server(asyncssh.SSHServer):
    def __init__(self, client_key, clients, jump_marker=None, password=None):
        self.client_key = client_key
        self.clients = clients
        self.jump_marker = jump_marker
        self.password = password

    def password_auth_supported(self):
        return self.password is not None

    def validate_password(self, username, password):
        return username == "fixture" and self.password is not None and secrets.compare_digest(password, self.password)

    def connection_made(self, connection):
        self.connection = connection
        self.clients.add(connection)

    def connection_lost(self, exc):
        self.clients.discard(self.connection)

    def begin_auth(self, username):
        return True

    def public_key_auth_supported(self):
        return True

    def validate_public_key(self, username, key):
        return username == "fixture" and key == self.client_key

    def connection_requested(self, destination, port, origin, origin_port):
        if destination != "127.0.0.1":
            return False
        if self.jump_marker:
            self.jump_marker.touch()
        return True

    def server_requested(self, address, port):
        return address == "127.0.0.1"


async def echo(reader, writer):
    try:
        while data := await reader.read(4096):
            writer.write(data)
            await writer.drain()
    finally:
        writer.close()


async def run(directory, agent):
    key = asyncssh.generate_private_key("ssh-ed25519")
    identity = directory / "identity"
    identity.write_bytes(key.export_private_key())
    identity.chmod(0o600)
    subprocess.run(["/usr/bin/ssh-add", str(identity)], check=True, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL, env={**os.environ, "SSH_AUTH_SOCK": str(agent)})
    password, phrase = secrets.token_urlsafe(), secrets.token_urlsafe()
    for kind, value in (("password", password), ("key", phrase)):
        (directory / f"{kind}-response").write_text(value)
    encrypted = directory / "encrypted"
    encrypted.write_bytes(key.export_private_key(passphrase=phrase))
    encrypted.chmod(0o600)
    client_key = key.convert_to_public()
    clients, jump_clients = set(), set()
    backend_key = asyncssh.generate_private_key("ssh-ed25519")
    jump_key = asyncssh.generate_private_key("ssh-ed25519")
    def check(process):
        if process.command == "fixture-check":
            process.stdout.write("fixture-ok\n")
            process.exit(0)
        else:
            process.exit(1)
    backend = await asyncssh.create_server(lambda: Server(client_key, clients, password=password),
                                           "127.0.0.1", 0, server_host_keys=[backend_key],
                                           process_factory=check)
    jump = await asyncssh.create_server(lambda: Server(client_key, jump_clients, directory / "jump-used"),
                                        "127.0.0.1", 0, server_host_keys=[jump_key])
    echo_server = await asyncio.start_server(echo, "127.0.0.1", 0)
    echo_port = echo_server.sockets[0].getsockname()[1]
    (directory / "port").write_text(str(echo_port))
    with socket.socket() as candidate:
        candidate.bind(("127.0.0.1", 0))
        config_port = candidate.getsockname()[1]
    (directory / "config-port").write_text(str(config_port))
    known = directory / "known_hosts"
    bad = directory / "different_host_key"
    entries = [(backend.get_port(), backend_key), (jump.get_port(), jump_key)]
    known.write_bytes(b"".join(f"[127.0.0.1]:{port} ".encode() + k.export_public_key() for port, k in entries))
    bad.write_bytes(f"[127.0.0.1]:{backend.get_port()} ".encode() + jump_key.export_public_key())
    base = f"""Host target
    ProxyJump jump
Host target direct
    Port {backend.get_port()}
Host jump
    Port {jump.get_port()}
Host *
    HostName 127.0.0.1
    User fixture
    IdentityFile "{identity}"
    IdentitiesOnly yes
    IdentityAgent none
    UserKnownHostsFile "{known}"
    GlobalKnownHostsFile /dev/null
    StrictHostKeyChecking yes
"""
    (directory / "config").write_text(base)
    (directory / "changed-host").write_text(base.replace(str(known), str(bad)))
    (directory / "configured").write_text(
        f"Host direct\n    LocalForward 127.0.0.1:{config_port} 127.0.0.1:{echo_port}\n" + base)
    (directory / "replay's ssh config").write_text(f'Include "{directory / "configured"}"\nHost direct\n')
    (directory / "credential-config").write_text(base.replace(str(identity), str(encrypted))
                                                + "    IdentityAgent none\n    AddKeysToAgent no\n    UseKeychain no\n")
    (directory / "agent-config").write_text(base.replace(f'IdentityFile "{identity}"', "IdentityFile none")
                                            .replace("IdentitiesOnly yes", "IdentitiesOnly no")
                                            .replace("IdentityAgent none", f'IdentityAgent "{agent}"'))

    build = await asyncio.create_subprocess_exec("cargo", "build", "--locked")
    if await build.wait():
        return 1
    metadata = await asyncio.create_subprocess_exec("cargo", "metadata", "--format-version=1", "--no-deps",
                                                     stdout=asyncio.subprocess.PIPE)
    raw, _ = await metadata.communicate()
    binary = Path(json.loads(raw)["target_directory"]) / "debug" / "mytunnel"
    proc = await asyncio.create_subprocess_exec(
        "cargo", "test", "--locked", "openssh_", "--", "--ignored", "--test-threads=1",
        env={**os.environ, "MYTUNNEL_SSH_FIXTURE": str(directory), "MYTUNNEL_FIXTURE_EXECUTABLE": str(binary)})
    try:
        while proc.returncode is None:
            request = directory / "disconnect"
            if request.exists():
                request.unlink()
                for connection in list(clients):
                    connection.abort()
            await asyncio.sleep(0.03)
        return proc.returncode
    finally:
        for server in (jump, backend, echo_server):
            server.close()
        for connection in list(clients | jump_clients):
            connection.abort()
        await asyncio.gather(jump.wait_closed(), backend.wait_closed(), echo_server.wait_closed())


if __name__ == "__main__":
    work = Path(__file__).resolve().parents[1] / ".tmp"
    work.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=work, prefix="ssh-fixture-") as folder:
        with isolated_agent(Path(folder)) as agent:
            raise SystemExit(asyncio.run(run(Path(folder), agent)))
