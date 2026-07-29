#!/usr/bin/env bash
# linuxserver/openssh-server 默认 AllowTcpForwarding=no。
# 这里在 sshd 启动前打开 TCP forwarding，供 T1.3 SOCKS/-L/-R 冒烟使用。
# 本脚本会被 s6-overlay 在 openssh init 之后、sshd 启动之前执行。
set -eu

CONF=/etc/ssh/sshd_config
if [ -f "$CONF" ]; then
  if grep -qE '^\s*AllowTcpForwarding' "$CONF"; then
    sed -i -E 's|^\s*AllowTcpForwarding.*|AllowTcpForwarding yes|' "$CONF"
  else
    echo 'AllowTcpForwarding yes' >> "$CONF"
  fi
  # 允许 -R (远端转发) 也走通，但仍保持 GatewayPorts=no（不绑到 0.0.0.0）
  if grep -qE '^\s*GatewayPorts' "$CONF"; then
    sed -i -E 's|^\s*GatewayPorts.*|GatewayPorts no|' "$CONF"
  fi
  echo "[custom-cont-init] enabled AllowTcpForwarding in $CONF"
fi
