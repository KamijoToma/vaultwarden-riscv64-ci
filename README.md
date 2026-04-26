# Vaultwarden RISC-V64 Cross-Compile

Cross-compile [Vaultwarden](https://github.com/dani-garcia/vaultwarden) for RISC-V 64-bit boards (LicheePi 4A, etc.) using Docker-based static cross-compilation on x86, with automated CI tracking of upstream releases.

## How It Works

```
x86 Linux / GitHub Actions
  └── Docker (rust-musl-cross)
        └── cross-compile → riscv64 static binary

scp binary + web vault

RISC-V board (RevyOS / Debian Trixie)
  └── Docker runtime image (debian:trixie-slim)
        └── Tailscale Serve → HTTPS
```

## Quick Start

### Option A: Use Pre-built Release

Download the latest binary from [Releases](../../releases), then:

```bash
scp vaultwarden web-vault.tar.gz Dockerfile.runtime deploy.sh <user>@<device>:/tmp/
ssh <user>@<device> 'ADMIN_TOKEN=$(vaultwarden hash) DOMAIN=https://<device>.<tailnet>.ts.net bash /tmp/deploy.sh'
```

### Option B: Build Locally

```bash
cd vaultwarden-riscv64
./build.sh
# Binary appears in out/vaultwarden
```

### Option C: Let CI Handle It

Push this repo to GitHub. The [workflow](.github/workflows/build.yml) will:

- Check daily for new Vaultwarden releases
- Cross-compile automatically
- Publish binaries to GitHub Releases

You can also trigger manually via GitHub Actions "Run workflow" with a specific version.

## Requirements

**Build host (x86):**
- Docker
- 8 GB+ RAM (for `lto = fat` build)

**Target board:**
- RISC-V 64-bit Linux
- Docker installed
- Tailscale (for HTTPS)

## Project Structure

```
├── .github/workflows/build.yml   # CI: auto-track & build
├── vaultwarden-riscv64/
│   ├── Dockerfile.builder         # Cross-compile environment
│   ├── build.sh                   # Local build script
│   ├── deploy.sh                  # One-click deployment script
│   └── runtime/Dockerfile         # Runtime image
├── blog.md                        # Full writeup with troubleshooting
├── deploy_plan.md                 # Original deployment plan
└── feasibility_report.md          # Pre-build feasibility analysis
```

## Configuration

| Variable | Required | Description |
|----------|----------|-------------|
| `DOMAIN` | Yes | External HTTPS URL (needed for WebAuthn/passkey) |
| `ADMIN_TOKEN` | Yes | Argon2 PHC hash (generate with `vaultwarden hash`) |
| `SIGNUPS_ALLOWED` | No | Default `false`. Set `true` to create first account, then disable. |

## Security

- Port binding is `127.0.0.1:8000` only — no external access
- HTTPS provided by Tailscale Serve (tailnet-only)
- ADMIN_TOKEN must be Argon2 hashed, not plaintext

## Known Issues & Workarounds

See [blog.md](blog.md) for the full troubleshooting guide covering 7 real-world pitfalls encountered during deployment, including:

- `rust-toolchain.toml` silently switching toolchains
- Dynamic vs static linking gotchas with `rust-musl-cross`
- Web Vault is packaged separately from the binary
- WebAuthn `rp.id` error when `DOMAIN` is unset

## License

This project is a build configuration wrapper. Vaultwarden itself is licensed under [AGPL-3.0](https://github.com/dani-garcia/vaultwarden/blob/main/LICENSE.txt).
