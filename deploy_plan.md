# Vaultwarden on LicheePi 4A：静态交叉编译 + 本机 Docker 打包部署方案

## 1. 目标

在 **x86 Linux** 主机上通过 Docker 封装完整构建环境，交叉编译出适用于 **LicheePi 4A / RISC-V64** 的 Vaultwarden 静态二进制，然后将二进制复制到 LicheePi 4A，在板子上构建 Docker 镜像并通过 Tailscale Serve 以内网 HTTPS 方式访问。

目标特性：

* 不污染 x86 宿主机环境
* 不在 LicheePi 4A 上编译 Rust
* 使用 `riscv64gc-unknown-linux-musl` 静态编译路线
* 使用 SQLite
* 通过 Tailscale 内网 HTTPS 暴露
* 支持 Bitwarden 官方客户端 / 浏览器插件连接
* 支持 WebAuthn / YubiKey

## 2. 可行性结论

该方案 **实际可行**，但属于非官方构建路径。

Vaultwarden 是用 Rust 编写的 Bitwarden 兼容服务端，官方说明其适合自托管部署并兼容官方 Bitwarden 客户端。([GitHub][1])
当前 Vaultwarden 最新 release 页面显示项目仍在活跃发布，例如 2026 年 4 月 25 日发布了 `1.35.8`。([GitHub][2])
Rust 在 1.83.0 起将 `riscv64gc-unknown-linux-musl` 提升为 Tier 2 target，这降低了静态交叉编译风险。([Android Git][3])
Tailscale Serve 支持把本地 HTTP 服务通过 tailnet 内 HTTPS 暴露，并由 Tailscale 终止 HTTPS。([Tailscale][4])

## 3. 推荐架构

```text
[x86 Linux build host]
  └── Docker builder container
        └── cross-compile vaultwarden -> riscv64gc-unknown-linux-musl static binary

scp binary

[LicheePi 4A / RevyOS]
  ├── Docker image built locally
  │     └── vaultwarden static binary
  ├── SQLite data volume: /opt/vaultwarden/data
  └── Tailscale Serve
        └── https://<device>.<tailnet>.ts.net
```

## 4. 目录结构

Codex 应创建如下目录：

```text
vaultwarden-riscv64/
├── Dockerfile.builder
├── build.sh
├── runtime/
│   └── Dockerfile
└── README.md
```

## 5. x86 构建环境

### `Dockerfile.builder`

```dockerfile
# 主源：Docker Hub
# Fallback：ghcr.io/rust-cross/rust-musl-cross:riscv64gc-musl
FROM messense/rust-musl-cross:riscv64gc-musl

RUN apt-get update && apt-get install -y \
    git \
    make \
    perl \
    pkg-config \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build
```

### `build.sh`

```bash
#!/usr/bin/env bash
set -euo pipefail

VAULTWARDEN_VERSION="${VAULTWARDEN_VERSION:-1.35.8}"
IMAGE_NAME="${IMAGE_NAME:-vaultwarden-riscv64-builder}"

docker build -t "${IMAGE_NAME}" -f Dockerfile.builder .

# PoC：验证工具链版本和目标平台可用性
echo "=== PoC: 验证工具链 ==="
docker run --rm "${IMAGE_NAME}" bash -c \
  "echo 'Rust:' \$(rustc --version) && \
   echo 'Target:' \$(rustup target list --installed | grep riscv64 || echo 'NOT INSTALLED') && \
   echo 'GCC:' \$(riscv64-linux-musl-gcc --version | head -1)"
echo "=== PoC 结束 ==="

rm -rf out
mkdir -p out

docker run --rm \
  -v "$PWD/out:/out" \
  "${IMAGE_NAME}" \
  bash -lc "
    set -euo pipefail

    # 确保 Rust 版本满足 Vaultwarden MSRV (>= 1.93.0)
    rustup update stable || true
    rustup default stable

    git clone --depth 1 --branch ${VAULTWARDEN_VERSION} \
      https://github.com/dani-garcia/vaultwarden.git

    cd vaultwarden

    cargo build --release \
      --target riscv64gc-unknown-linux-musl \
      --features sqlite,vendored_openssl

    cp target/riscv64gc-unknown-linux-musl/release/vaultwarden /out/vaultwarden

    musl-strip /out/vaultwarden || true
  "

file out/vaultwarden

echo
echo 'Expected: ELF 64-bit LSB executable, UCB RISC-V, statically linked'
```

执行：

```bash
chmod +x build.sh
./build.sh
```

期望产物：

```text
out/vaultwarden
```

验证：

```bash
file out/vaultwarden
```

必须确认包含：

```text
RISC-V
statically linked
```

## 6. 复制到 LicheePi 4A

```bash
scp out/vaultwarden <user>@<licheepi-host>:/tmp/vaultwarden
```

## 7. LicheePi 4A runtime 镜像

建议先用 Debian runtime，而不是 `scratch`。原因是排错更容易，且后续如 SMTP、icon 下载、外部 HTTPS 请求需要 CA 证书。

### `runtime/Dockerfile`

```dockerfile
FROM riscv64/debian:trixie-slim

RUN apt-get update && apt-get install -y \
    ca-certificates \
    sqlite3 \
    && rm -rf /var/lib/apt/lists/*

COPY vaultwarden /usr/local/bin/vaultwarden

ENV ROCKET_ADDRESS=0.0.0.0
ENV ROCKET_PORT=80
ENV DATA_FOLDER=/data
ENV DATABASE_URL=/data/db.sqlite3

VOLUME ["/data"]
EXPOSE 80

CMD ["/usr/local/bin/vaultwarden"]
```

在 LicheePi 4A 上：

```bash
mkdir -p ~/vaultwarden-image
cd ~/vaultwarden-image

cp /tmp/vaultwarden .
chmod +x vaultwarden

cp /path/to/runtime/Dockerfile ./Dockerfile

docker build -t vaultwarden:riscv64 .
```

## 8. 运行 Vaultwarden

```bash
sudo mkdir -p /opt/vaultwarden/data

docker run -d \
  --name vaultwarden \
  --restart unless-stopped \
  -v /opt/vaultwarden/data:/data \
  -p 127.0.0.1:8000:80 \
  -e SIGNUPS_ALLOWED=false \
  -e ADMIN_TOKEN='REPLACE_WITH_STRONG_RANDOM_TOKEN' \
  vaultwarden:riscv64
```

检查：

```bash
docker logs -f vaultwarden
curl http://127.0.0.1:8000
```

## 9. Tailscale Serve

Tailscale Serve 可以把本地服务暴露给 tailnet 内其他设备，并使用 HTTPS。Tailscale 文档说明 Serve 需要 tailnet 启用 HTTPS certificates；CLI 会在需要时引导开启。([Tailscale][5])

执行：

```bash
sudo tailscale serve https 443 http://127.0.0.1:8000
```

验证：

```bash
tailscale serve status
```

客户端访问：

```text
https://<licheepi-device-name>.<tailnet>.ts.net
```

Bitwarden 浏览器插件 / App 中设置：

```text
Server URL = https://<licheepi-device-name>.<tailnet>.ts.net
```

## 10. 备份策略

SQLite 数据位于：

```text
/opt/vaultwarden/data/db.sqlite3
```

建议备份整个目录：

```bash
sudo tar -czf vaultwarden-backup-$(date +%F).tar.gz /opt/vaultwarden/data
```

更稳妥的备份方式：

```bash
docker stop vaultwarden
sudo tar -czf vaultwarden-backup-$(date +%F).tar.gz /opt/vaultwarden/data
docker start vaultwarden
```

## 11. 安全配置建议

最低要求：

```bash
-e SIGNUPS_ALLOWED=false
-e ADMIN_TOKEN='强随机字符串'
```

建议后续再配置：

```bash
-e DOMAIN='https://<licheepi-device-name>.<tailnet>.ts.net'
-e INVITATIONS_ALLOWED=false
-e WEBSOCKET_ENABLED=true
```

如果暂时只用于个人，不建议开启公网访问，也不建议使用 Tailscale Funnel。

## 12. 已知风险与处理

### 风险 1：ring crate 在 riscv64-musl 下编译失败（中高风险）

`ring 0.17.x` 没有针对 riscv64 的预生成汇编文件，也不在 ring CI 验证目标中。编译时可能找不到 ASM target 或 C fallback 编译错误。

处理：

* 先执行 PoC 验证（`build.sh` 中已包含）
* 尝试 `cargo update -p ring` 升级到最新 patch 版本
* 若始终失败，改用 `riscv64gc-unknown-linux-gnu` 目标（glibc 动态链接），在 RevyOS 上直接运行

### 风险 2：OpenSSL vendored 编译因 GCC 版本过低失败（中高风险）

`rust-musl-cross` 镜像内置的 GCC/Binutils 版本可能偏旧，在编译 vendored OpenSSL 时触发 `unsupported ISA subset 'z'` 错误（旧版 Binutils 无法识别 `-march=rv64imafdc_zicsr_zifencei`）。参考 [rust-cross/rust-musl-cross Issue #206](https://github.com/rust-cross/rust-musl-cross/issues/206)。

处理：

* 切换到 `ghcr.io/rust-cross/rust-musl-cross:riscv64gc-musl` 重试（GitHub Container Registry 有时推送更及时）
* 若仍失败，基于 `ubuntu:24.04` 自行构建 builder 镜像，集成 `musl-cross-make` + GCC 13.x + Rust stable
* 最终 fallback：切换到 `riscv64gc-unknown-linux-gnu` 目标

### 风险 3：builder 镜像 Rust 版本不满足 MSRV（低风险）

Vaultwarden 1.35.8 要求 `rust-version = "1.93.0"`。若镜像内置版本过低，编译会立即失败。

处理：

* `build.sh` 中已加入 `rustup update stable` 步骤，确保工具链最新
* PoC 阶段会输出 `rustc --version`，便于提前判断

### 风险 4：x86 宿主机内存不足导致编译 OOM（低风险）

Vaultwarden release 构建（`lto = fat`, `codegen-units = 1`）峰值内存约 7GB+。

处理：

* 降并行度：`-j1` 或 `-j2`
* 使用 Vaultwarden 预定义的 `release-low` profile（`lto = thin`, `codegen-units = 16`）：

```bash
cargo build --profile release-low \
  --target riscv64gc-unknown-linux-musl \
  --features sqlite,vendored_openssl
```

* 增加宿主机 swap

### 风险 5：runtime 镜像启动失败

检查：

```bash
docker logs vaultwarden
```

如果是权限问题：

```bash
sudo chown -R 1000:1000 /opt/vaultwarden/data
```

或直接保持容器默认 root 运行，先确保服务可用。

### 风险 6：Tailscale HTTPS 不可用

检查 tailnet 是否启用 HTTPS certificates。Tailscale 文档明确说明 Serve HTTPS 依赖该能力。([Tailscale][5])

备选：在 LicheePi 4A 上部署 Caddy，使用自签名证书或 Let's Encrypt（需公网域名）提供 HTTPS。

### 风险 7：`scratch` 镜像缺 CA 证书

本方案默认不使用 `scratch`。如果未来切换到 `scratch`，需要确认是否使用 SMTP、图标下载、外部 HTTPS 等能力。

## 13. Codex 执行清单

Codex 应完成：

1. 创建 `vaultwarden-riscv64/`
2. 写入 `Dockerfile.builder`
3. 写入 `build.sh`
4. 写入 `runtime/Dockerfile`
5. 写入 `README.md`
6. 在 README 中记录：

   * x86 构建命令
   * scp 命令
   * LicheePi Docker build 命令
   * docker run 命令
   * Tailscale Serve 命令
   * 备份命令
7. 不修改宿主机 Rust / Cargo / OpenSSL 环境
8. 不依赖 x86 buildx 构建 riscv64 镜像
9. 不在 LicheePi 4A 上编译 Rust

## 14. 最终推荐

执行路线固定为：

```text
x86 Docker builder
  -> riscv64gc-unknown-linux-musl static vaultwarden binary
  -> scp to LicheePi 4A
  -> local riscv64 Docker image build
  -> SQLite volume
  -> localhost-only port binding
  -> Tailscale Serve HTTPS
```

这是当前最简单、可控、可调试的方案。

[1]: https://github.com/dani-garcia/vaultwarden "GitHub - dani-garcia/vaultwarden: Unofficial Bitwarden compatible server written in Rust, formerly known as bitwarden_rs · GitHub"
[2]: https://github.com/dani-garcia/vaultwarden/releases "Releases · dani-garcia/vaultwarden · GitHub"
[3]: https://android.googlesource.com/toolchain/rustc/%2B/HEAD/RELEASES.md "Version 1.83.0 (2024-11-28)"
[4]: https://tailscale.com/docs/reference/tailscale-cli/serve "tailscale serve command · Tailscale Docs"
[5]: https://tailscale.com/docs/features/tailscale-serve "Tailscale Serve · Tailscale Docs"
