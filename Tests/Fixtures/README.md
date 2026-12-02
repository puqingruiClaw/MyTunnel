# MyTunnel test fixtures

This directory contains the fixed keys and configuration used by the local Docker SSH service and `make sshd-smoke`. The Rust loopback integration tests generate their own temporary keys.

## Test keys

**These keys are public fixtures for the local Docker test environment only.**

The `tester_ed25519` private key and the private host keys are deliberately committed to Git in plaintext so a fresh clone can run the tests.

- Never add these keys to your personal `~/.ssh/authorized_keys`.
- Never install these host keys on a real server.
- GitHub secret-scanning alerts for these specific fixtures are expected and can be dismissed or allowlisted.

## Directory layout

```
Tests/Fixtures/
├── README.md
├── ssh-keys/                       # Client keys for the tester account
│   ├── tester_ed25519              # Private login key (mode 400) for tests and the CLI
│   └── tester_ed25519.pub          # Public key mounted by Compose for authorized_keys
├── sshd-host-keys/                 # Stable server fingerprints across container rebuilds
│   ├── ssh_host_ed25519_key(.pub)
│   └── ssh_host_rsa_key(.pub)      # RSA host key for the Docker service
└── known_hosts                     # Prepared on the host for use with -o UserKnownHostsFile
```

## Generate the keys

```bash
# Client key
ssh-keygen -t ed25519 -N "" -C "mytunnel-test-tester@local" \
  -f Tests/Fixtures/ssh-keys/tester_ed25519

# Host keys
ssh-keygen -t ed25519 -N "" -C "mytunnel-test-sshd-host" \
  -f Tests/Fixtures/sshd-host-keys/ssh_host_ed25519_key
ssh-keygen -t rsa -b 3072 -N "" -C "mytunnel-test-sshd-host" \
  -f Tests/Fixtures/sshd-host-keys/ssh_host_rsa_key
```

## Common commands

```bash
# Start the containers.
docker compose -f docker-compose.test.yml up -d

# Connect with the repository's known_hosts file in place of your personal one.
ssh -p 2222 \
    -i Tests/Fixtures/ssh-keys/tester_ed25519 \
    -o UserKnownHostsFile=Tests/Fixtures/known_hosts \
    -o IdentitiesOnly=yes \
    tester@127.0.0.1 echo hello-from-tunnel

# Reach the HTTP service on the container network through a local forward.
ssh -p 2222 -N -L 8080:target-http:80 \
    -i Tests/Fixtures/ssh-keys/tester_ed25519 \
    -o UserKnownHostsFile=Tests/Fixtures/known_hosts \
    -o IdentitiesOnly=yes \
    tester@127.0.0.1 &
curl -s http://127.0.0.1:8080/ | head -1  # Expect the nginx welcome page.

# Stop the containers and remove their volumes.
docker compose -f docker-compose.test.yml down -v
```
