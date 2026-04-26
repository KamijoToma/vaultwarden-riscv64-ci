# Main: Docker Hub
# Fallback: ghcr.io/rust-cross/rust-musl-cross:riscv64gc-musl
FROM messense/rust-musl-cross:riscv64gc-musl

RUN apt-get update && apt-get install -y \
    git \
    make \
    perl \
    pkg-config \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /build
