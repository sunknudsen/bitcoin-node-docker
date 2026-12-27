FROM rust:slim-trixie AS build
ARG ELECTRS_VERSION
ARG ELECTRS_SIGNING_KEY="git@romanzey.de ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAZVq/3fgkildjN/MqEnhrP5550sDpFzGxMwevr5q/9w"
RUN apt-get update && \
    apt-get install --yes build-essential git libclang-dev openssh-client && \
    git clone https://github.com/romanz/electrs.git && \
    cd electrs && \
    echo "${ELECTRS_SIGNING_KEY}" > /tmp/allowed_signers && \
    git -c gpg.ssh.allowedSignersFile=/tmp/allowed_signers verify-tag refs/tags/v${ELECTRS_VERSION} && \
    test "$(git cat-file tag refs/tags/v${ELECTRS_VERSION} | sed --quiet 's/^tag //p' | head --lines 1)" = "v${ELECTRS_VERSION}" && \
    git checkout --detach refs/tags/v${ELECTRS_VERSION} && \
    cargo build --locked --no-default-features --release

FROM debian:trixie-slim
COPY --from=build electrs/target/release/electrs /usr/local/bin/electrs
RUN apt-get update && \
    apt-get install --yes adduser && \
    apt-get clean && \
    rm --force --recursive /var/lib/apt/lists/*
RUN addgroup --gid 1001 --system electrs && \
    adduser --home /home/electrs --ingroup electrs --uid 1001 --system electrs
RUN mkdir --parents /var/lib/bitcoind-cookie /var/lib/electrs && \
    chown electrs:electrs /var/lib/bitcoind-cookie /var/lib/electrs
# Copy version from repo (see additional_contexts in docker-compose.yml) last so changing it does not rebuild previous steps (compared to repo version by utilities/run.sh to detect stale image)
COPY --chmod=644 --from=repo VERSION /usr/share/bitcoin-node-docker/VERSION
USER electrs
