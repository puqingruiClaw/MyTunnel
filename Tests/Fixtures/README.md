# MyTunnel · 测试固件（Test Fixtures）

本目录存放本地 Docker SSH 测试服务和 `make sshd-smoke` 使用的固定密钥与配置。Rust 回环集成测试另行生成临时密钥。

## ⚠️ 安全声明

**这些密钥专供本地 Docker 测试环境使用。**

- 私钥 `tester_ed25519` 与 host key 私钥都**明文提交到 git**——这是刻意的，
  为了让每个开发者 clone 后无需额外步骤即可跑测试。
- 因此：
  - 不要把这些密钥加到你个人的 `~/.ssh/authorized_keys`
  - 不要把这些 host key 装到任何真实服务器
  - GitHub 的 secret-scanning 会告警，属于**预期行为**，可忽略/加白名单

## 目录说明

```
Tests/Fixtures/
├── README.md
├── ssh-keys/                       # 客户端密钥（tester 用户）
│   ├── tester_ed25519              # 私钥（400）——测试代码/CLI 用它登录
│   └── tester_ed25519.pub          # 公钥——被 compose 挂载到容器作 authorized_keys
├── sshd-host-keys/                 # 服务端 host key（保证容器重建后指纹不变）
│   ├── ssh_host_ed25519_key(.pub)
│   └── ssh_host_rsa_key(.pub)      # Docker 测试服务的 RSA 主机密钥
└── known_hosts                     # 预计算好的宿主机 known_hosts，可直接 -o UserKnownHostsFile 使用
```

## 密钥生成方式（可复现）

```bash
# 客户端密钥
ssh-keygen -t ed25519 -N "" -C "mytunnel-test-tester@local" \
  -f Tests/Fixtures/ssh-keys/tester_ed25519

# Host keys
ssh-keygen -t ed25519 -N "" -C "mytunnel-test-sshd-host" \
  -f Tests/Fixtures/sshd-host-keys/ssh_host_ed25519_key
ssh-keygen -t rsa -b 3072 -N "" -C "mytunnel-test-sshd-host" \
  -f Tests/Fixtures/sshd-host-keys/ssh_host_rsa_key
```

## 常用命令

```bash
# 起容器
docker compose -f docker-compose.test.yml up -d

# 直接连（走本仓库的 known_hosts、忽略你个人的 ~/.ssh/known_hosts）
ssh -p 2222 \
    -i Tests/Fixtures/ssh-keys/tester_ed25519 \
    -o UserKnownHostsFile=Tests/Fixtures/known_hosts \
    -o IdentitiesOnly=yes \
    tester@127.0.0.1 echo hello-from-tunnel

# 使用本地转发访问容器网络中的 HTTP 服务
ssh -p 2222 -N -L 8080:target-http:80 \
    -i Tests/Fixtures/ssh-keys/tester_ed25519 \
    -o UserKnownHostsFile=Tests/Fixtures/known_hosts \
    -o IdentitiesOnly=yes \
    tester@127.0.0.1 &
curl -s http://127.0.0.1:8080/ | head -1  # 应看到 nginx 欢迎页

# 停容器
docker compose -f docker-compose.test.yml down -v
```
