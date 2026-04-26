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
