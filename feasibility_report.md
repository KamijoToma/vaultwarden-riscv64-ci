# Vaultwarden on LicheePi 4A：可行性调研报告

> 调研日期：2026-04-26  
> 基于 deploy_plan.md 方案进行逐项验证  
> 当前 Rust 稳定版：1.95.0（2026-04-16） | Vaultwarden 目标版本：1.35.8

---

## 1. 方案概述

原始方案采用混合构建路线：

```
x86 Linux Docker Builder
  → 交叉编译 riscv64gc-unknown-linux-musl 静态二进制
  → scp 到 LicheePi 4A
  → 本地构建 riscv64 Docker 运行时镜像（debian:trixie-slim）
  → Tailscale Serve HTTPS 暴露
```

该路线避免了在资源受限的 LicheePi 4A 上编译 Rust，也避免了在 x86 上使用 QEMU/buildx 构建 riscv64 镜像，思路合理。

---

## 2. 逐项可行性验证

### 2.1 交叉编译工具链：messense/rust-musl-cross:riscv64gc-musl

| 维度 | 调研结果 | 评级 |
|---|---|---|
| **镜像可用性** | Docker Hub API 确认标签存在，`last_pushed: 2026-03-17`，提供 amd64/arm64/arm 多架构 manifest。镜像大小约 788MB，可被 x86 宿主机直接拉取。 | ✅ 可用 |
| **Rust 版本覆盖** | 镜像基于 rustup stable。Vaultwarden 1.35.8 要求 `rust-version = "1.93.0"`。Rust 1.93.0 已于 2026-01-22 发布，当前稳定版为 1.95.0。若镜像维护正常，应已覆盖该版本要求。 | ⚠️ 需首次编译时验证 `rustc --version` |
| **GCC / Binutils 版本** | **已知风险**。rust-cross/rust-musl-cross Issue #206 指出，该镜像的 riscv64 工具链 GCC 版本偏旧，在编译 OpenSSL（vendored）时可能触发致命错误：`unsupported ISA subset 'z'`（旧版 Binutils 无法识别 `-march=rv64imafdc_zicsr_zifencei`）。社区验证需升级至 **GCC 12.4.0+** 方可解决。 | ⚠️ **高风险** |
| **替代源** | `ghcr.io/rust-cross/rust-musl-cross:riscv64gc-musl` 与 Docker Hub 同源，但 GitHub Container Registry 有时推送更及时，可作为 fallback。 | ✅ 有替代 |

**结论**：镜像可用，但内置交叉工具链版本是**最大不确定性来源**。建议在正式部署前先执行一次试验性编译。

---

### 2.2 Vaultwarden 源码编译可行性

#### 2.2.1 Rust 版本与目标平台

| 维度 | 调研结果 | 评级 |
|---|---|---|
| `rust-version` | `Cargo.toml` 指定 `rust-version = "1.93.0"`。当前日期（2026-04-26）该版本已发布，满足最低要求。 | ✅ 满足 |
| 目标平台等级 | `riscv64gc-unknown-linux-musl` 于 Rust **1.82.0（2024-10-17）** 晋升为 Tier 2，现通过 rustup 直接分发标准库，无需 nightly 或 `-Z build-std`。 | ✅ 官方支持 |
| 构建内存峰值 | Vaultwarden release 构建（`lto = fat`, `codegen-units = 1`）峰值内存需求约 **7GB+**。在 x86 宿主机上通常无压力，但在低内存主机上可能 OOM。 | ✅ x86 上可控 |

#### 2.2.2 关键原生依赖（C/ASM）

Vaultwarden 并非纯 Rust 项目，以下 crate 包含 C/ASM 代码，在交叉编译中最容易出问题：

| Crate | 版本 | 风险描述 | 评级 |
|---|---|---|---|
| **ring** | 0.17.14 | `ring` 0.16.x 时代**完全不支持 RISC-V**（`ASM_TARGETS` 不含 riscv64，会在 `build.rs` 中 panic）。0.17.x 重构了构建逻辑，采用动态架构匹配，但**没有明确的 riscv64 预生成汇编文件**。从 build.rs 代码看，若找不到 asm 实现，理论上会回退到纯 C 实现。然而，riscv64gc-unknown-linux-musl **并非 ring CI 验证过的目标**，实际编译结果未知。 | ⚠️ **中高风险** |
| **openssl (vendored)** | 0.10.78 | `vendored_openssl` 特性会触发 OpenSSL 源码本地编译。RISC-V 支持在 OpenSSL 3.x 中已存在，但编译过程对 GCC/Binutils 版本敏感（见 2.1 中的 "unsupported ISA subset 'z'" 问题）。 | ⚠️ **中高风险** |
| **libsqlite3-sys (bundled)** | 0.36.0 | `bundled` 特性会本地编译 SQLite。SQLite 对 RISC-V 支持成熟，且 builder 镜像中已安装 `perl`、`make`、`pkg-config`，预计无障碍。 | ✅ 低风险 |
| **mimalloc (可选)** | 0.1.50 | `enable_mimalloc` 用于替换 musl malloc，含少量 C 代码，RISC-V 支持一般无障碍。 | ✅ 低风险 |

#### 2.2.3 Cargo.toml 特性验证

原始方案使用 `--features sqlite,vendored_openssl`。从 Vaultwarden 1.35.8 的 `Cargo.toml` 确认：

- `sqlite` 特性存在：启用 `diesel/sqlite` + `diesel_migrations/sqlite` + `libsqlite3-sys`
- `vendored_openssl` 特性存在：映射到 `openssl/vendored`
- `libsqlite3-sys` 的 `bundled` 特性已在依赖中声明，无需额外指定

**结论**：特性组合正确，编译路线理论上可行，但 `ring` 和 `openssl/vendored` 在 riscv64-musl 交叉编译下的实际表现**必须经过真机/容器验证**。

---

### 2.3 运行时基础镜像：riscv64/debian:trixie-slim

| 维度 | 调研结果 | 评级 |
|---|---|---|
| **镜像可用性** | Debian 13 "Trixie" 已于 **2025-08-09** 正式发布，**首次官方支持 riscv64** 架构。Docker Hub 上 `riscv64/debian:trixie-slim` 镜像可用且持续维护。 | ✅ 可用 |
| **板子兼容性** | LicheePi 4A 官方推荐运行 **RevyOS**，这是基于 Debian 的定制发行版，内核针对玄铁 C910 优化。Debian Trixie 的 riscv64 软件包与 RevyOS 用户态高度兼容。 | ✅ 兼容 |
| **Docker 引擎** | 社区实践（NanoClaw on RISC-V 系列、RevyOS 文档）证实 LicheePi 4A / Banana Pi F3 上原生 Docker Engine 运行正常。无 Docker Desktop，但本方案无需 Desktop。 | ✅ 可行 |
| **CA 证书等依赖** | 运行时安装 `ca-certificates` + `sqlite3` 即可满足 Vaultwarden 的 HTTPS 请求、SMTP、图标下载等需求。 | ✅ 无问题 |

**结论**：运行时镜像路线完全可行，Debian Trixie 是当前 RISC-V 上最成熟的容器基础镜像选择之一。

---

### 2.4 Tailscale Serve HTTPS

| 维度 | 调研结果 | 评级 |
|---|---|---|
| **功能可用性** | Tailscale 官方文档明确支持 `tailscale serve https /path`，可将本地 HTTP 服务通过 tailnet 内网 HTTPS 暴露，由 Tailscale 基础设施自动终止 TLS。 | ✅ 可用 |
| **前置条件** | 需要 tailnet 管理员在控制台开启 **HTTPS certificates** 功能。CLI 首次使用时会自动引导用户开启。 | ⚠️ 需确认 tailnet 策略 |
| **Vaultwarden 兼容性** | Bitwarden Web Vault 依赖浏览器的 Web Crypto API，要求 Secure Context（HTTPS 或 localhost）。Tailscale Serve 提供的内网 HTTPS 域名（`<device>.<tailnet>.ts.net`）完全满足此要求，官方客户端/浏览器插件可正常连接。 | ✅ 满足需求 |
| **安全性** | 服务仅暴露于 tailnet，不面向公网，符合个人/家庭使用的最小暴露原则。 | ✅ 推荐 |

**结论**：网络暴露方案可靠，且避免了公网访问和端口转发的安全风险。

---

### 2.5 WebAuthn / YubiKey 支持

| 维度 | 调研结果 | 评级 |
|---|---|---|
| **WebAuthn (Passkey)** | Vaultwarden 依赖 `webauthn-rs = "0.5.4"`，其底层使用 `ring` 做加密运算。若 `ring` 在 riscv64 上构建并运行成功，服务端 WebAuthn 验证功能即可正常工作。实际的 FIDO2/U2F 硬件交互发生在用户浏览器端，与服务端架构无关。 | ✅ 理论上支持 |
| **YubiKey OTP** | 依赖 `yubico_ng` crate，通过在线 YubiCloud API 验证 OTP，不涉及本地 USB/HID 驱动，与 CPU 架构无关。 | ✅ 支持 |

**结论**：服务端加密功能不受 RISC-V 架构影响，唯一前提是 `ring` crate 能成功编译并在板子上运行。

---

## 3. 综合风险评估

| 编号 | 风险描述 | 概率 | 影响 | 缓解 / 应急方案 |
|---|---|---|---|---|
| **R1** | `ring 0.17.14` 在 `riscv64gc-unknown-linux-musl` 下编译失败（找不到 ASM target 或 C fallback 编译错误） | 中 | **阻断** | ① 先执行试验性编译（PoC）验证。<br>② 尝试 `cargo update -p ring` 到更新的 patch 版本。<br>③ 若始终失败，改用 `riscv64gc-unknown-linux-gnu` 目标（glibc 动态链接），在 RevyOS 上直接运行，放弃完全静态链接。 |
| **R2** | OpenSSL vendored 编译失败（GCC/Binutils 版本过低，触发 `unsupported ISA subset 'z'`） | 中-高 | **阻断** | ① 切换到 `ghcr.io/rust-cross/rust-musl-cross:riscv64gc-musl` 重试。<br>② 自行构建 builder 镜像，将 GCC 升级至 12.4.0+（参考社区 fork `ffgan/rust-musl-cross/tree/riscv64`）。<br>③ 若无法解决，同样 fallback 到 gnu 目标。 |
| **R3** | `libsqlite3-sys/bundled` 在 musl 交叉编译下缺少构建工具 | 低 | 可恢复 | builder 镜像中已安装 `perl`、`make`、`pkg-config`，预计不会出现。若出现，补充安装 `libsqlite3-dev` 或对应 musl 的 headers 即可。 |
| **R4** | x86 构建宿主机内存不足（< 8GB）导致编译 OOM | 低-中 | 可恢复 | ① 降低并行度：`-j1` 或 `-j2`。<br>② 使用 Vaultwarden 预定义的 `release-low` profile（`lto = thin`, `codegen-units = 16`，内存友好）。<br>③ 增加宿主机 swap。 |
| **R5** | 静态二进制在 LicheePi 4A 上运行时出现 musl 兼容性问题 | 低 | 可恢复 | 构建后务必用 `file` + `readelf -h` 双重验证。若使用 debian runtime（glibc），即使二进制非完全静态也能运行，但会退化为动态链接方案。 |
| **R6** | Vaultwarden 1.35.8 的 `rust-version = 1.93.0` 高于 builder 镜像内置 Rust 版本 | 低 | **阻断** | 在 builder 容器内执行 `rustup update` 升级工具链后再编译。 |

---

## 4. 总体结论与建议

### 4.1 总体可行性

| 评估项 | 结论 |
|---|---|
| **整体可行性** | **条件可行（Conditionally Feasible）** |
| **技术路线合理性** | 合理。x86 交叉编译 + 板子本地 Docker 是 RISC-V 部署的最佳实践之一。 |
| **最大不确定性** | `ring` crate 与 `openssl/vendored` 在 riscv64-musl 交叉编译下的实际表现。 |
| **推荐下一步** | **立即执行 PoC 编译**：使用计划中的 `Dockerfile.builder` + `build.sh` 跑一次完整构建，根据结果决定是否需要调整工具链或降级/切换目标平台。 |

### 4.2 执行建议

1. **PoC 优先**
   在正式落地完整脚本前，先用以下最小命令验证核心可行性：
   ```bash
   docker run --rm -it messense/rust-musl-cross:riscv64gc-musl bash -c \
     "rustc --version && rustup target list | grep riscv64gc-unknown-linux-musl"
   ```
   然后拉取 Vaultwarden 1.35.8 源码，仅编译到 `ring` 和 `openssl-sys` 过关即可判断路线是否成立。

2. **工具链 Fallback 策略**
   若 `messense` 镜像因 GCC 版本失败，按以下顺序替换：
   - 第一替代：`ghcr.io/rust-cross/rust-musl-cross:riscv64gc-musl`
   - 第二替代：基于 `ubuntu:24.04` 自行构建 builder，集成 `musl-cross-make` + GCC 13.x + Rust 1.95.0

3. **内存受限环境**
   若 x86 宿主机内存不足，修改 `build.sh`：
   ```bash
   cargo build --profile release-low \
     --target riscv64gc-unknown-linux-musl \
     --features sqlite,vendored_openssl
   ```
   `release-low` profile 已在 Vaultwarden `Cargo.toml` 中预定义，专为低资源环境优化。

4. **运行时镜像优化**
   当前方案使用 `riscv64/debian:trixie-slim`，这是推荐选择。未来若需进一步精简，可考虑 `riscv64/alpine:latest`（musl 基础，与静态二进制天然契合），但 Alpine 的 riscv64 支持目前不如 Debian Trixie 成熟，不建议现阶段切换。

5. **Tailscale 备选**
   如果 Tailscale 因账户/网络策略无法使用，可在 LicheePi 4A 上部署 Caddy 或 Nginx，使用自签名证书或本地 DNS（如 mDNS）提供 HTTPS，确保 Web Vault 的 Secure Context 要求。

---

## 5. 参考链接

- [rust-cross/rust-musl-cross](https://github.com/rust-cross/rust-musl-cross) — 预构建 musl 交叉编译 Docker 镜像
- [rust-cross/rust-musl-cross Issue #206](https://github.com/rust-cross/rust-musl-cross/issues/206) — riscv64 GCC 版本升级讨论
- [briansmith/ring Issue #1182](https://github.com/briansmith/ring/issues/1182) — RISC-V 支持请求
- [Vaultwarden Cargo.toml (1.35.8)](https://github.com/dani-garcia/vaultwarden/blob/1.35.8/Cargo.toml) — 依赖与特性定义
- [Debian 13 Trixie Release Notes](https://www.debian.org/News/2025/20250809) — 首次官方支持 riscv64
- [Tailscale Serve Documentation](https://tailscale.com/docs/features/tailscale-serve)
- [Rust Platform Support: riscv64gc-unknown-linux-musl](https://doc.rust-lang.org/rustc/platform-support/riscv64gc-unknown-linux-musl.html)

---

*本报告基于公开仓库源码、Docker Hub API、Rust 官方发布信息及社区实践验证生成。*
