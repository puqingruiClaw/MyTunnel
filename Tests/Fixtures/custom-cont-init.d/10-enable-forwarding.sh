#!/usr/bin/env bash
# linuxserver/openssh-server defaults to AllowTcpForwarding=no.
# Enable TCP forwarding for the T1.3 SOCKS, -L, and -R smoke tests.
# s6-overlay runs this script after OpenSSH initialization and before sshd starts.
set -eu

CONF=/etc/ssh/sshd_config
if [ -f "$CONF" ]; then
  if grep -qE '^\s*AllowTcpForwarding' "$CONF"; then
    sed -i -E 's|^\s*AllowTcpForwarding.*|AllowTcpForwarding yes|' "$CONF"
  else
    echo 'AllowTcpForwarding yes' >> "$CONF"
  fi
  # Allow remote forwarding (-R) while keeping GatewayPorts=no to avoid wildcard binds.
  if grep -qE '^\s*GatewayPorts' "$CONF"; then
    sed -i -E 's|^\s*GatewayPorts.*|GatewayPorts no|' "$CONF"
  fi
  echo "[custom-cont-init] enabled AllowTcpForwarding in $CONF"
fi
