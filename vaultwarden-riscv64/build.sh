#!/usr/bin/env bash
set -euo pipefail

VAULTWARDEN_VERSION="${VAULTWARDEN_VERSION:-1.35.8}"
IMAGE_NAME="${IMAGE_NAME:-vaultwarden-riscv64-builder}"

docker build -t "${IMAGE_NAME}" -f Dockerfile.builder .

# PoC: verify toolchain
echo "=== PoC: verifying toolchain ==="
docker run --rm "${IMAGE_NAME}" bash -c \
  "echo 'Rust:' \$(rustc --version) && \
   echo 'Target:' \$(rustup target list --installed | grep riscv64 || echo 'NOT INSTALLED') && \
   echo 'GCC:' \$(riscv64-linux-musl-gcc --version | head -1)"
echo "=== PoC done ==="

rm -rf out
mkdir -p out

docker run --rm \
  -e "VAULTWARDEN_VERSION=${VAULTWARDEN_VERSION}" \
  -v "$PWD/out:/out" \
  "${IMAGE_NAME}" \
  bash -lc '
    set -euo pipefail

    git clone --depth 1 --branch "${VAULTWARDEN_VERSION}" \
      https://github.com/dani-garcia/vaultwarden.git

    cd vaultwarden

    # Vaultwarden rust-toolchain.toml may specify a newer Rust channel
    # which triggers rustup to install a new toolchain without the target.
    # Install the target for whatever toolchain is active here.
    rustup target add riscv64gc-unknown-linux-musl

    FEATURES="sqlite"
    if grep -qE "^vendored_openssl[[:space:]]*=" Cargo.toml; then
      FEATURES="sqlite,vendored_openssl"
    fi

    echo "=== Building (features: ${FEATURES}) ==="
    CARGO_TARGET_RISCV64GC_UNKNOWN_LINUX_MUSL_RUSTFLAGS="-C target-feature=+crt-static" \
    cargo build --release \
      --target riscv64gc-unknown-linux-musl \
      --features "${FEATURES}"

    cp target/riscv64gc-unknown-linux-musl/release/vaultwarden /out/vaultwarden

    musl-strip /out/vaultwarden || true
  '

file out/vaultwarden

echo
echo 'Expected: ELF 64-bit LSB executable, UCB RISC-V, statically linked'
