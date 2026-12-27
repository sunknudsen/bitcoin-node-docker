FROM rust:slim-bookworm AS build
ARG ELECTRS_VERSION
RUN apt-get update \
  && apt-get install --yes build-essential git libclang-dev \
  && git clone https://github.com/romanz/electrs.git \
  && cd electrs \
  && git checkout v${ELECTRS_VERSION} \
  && cargo build --locked --no-default-features --release

FROM debian:bookworm-slim
COPY --from=build electrs/target/release/electrs /usr/local/bin/electrs
RUN addgroup --gid 1001 --system electrs \
  && adduser --home /home/electrs --ingroup electrs --uid 1001 --system electrs
RUN mkdir -p /var/lib/bitcoind-cookie /var/lib/electrs \
  && chown electrs:electrs /var/lib/bitcoind-cookie /var/lib/electrs
# Copy version from repo (see additional_contexts in docker-compose.yml) last so changing it does not rebuild previous steps (compared to repo version by utilities/run.sh to detect stale image)
COPY --chmod=644 --from=repo VERSION /usr/share/bitcoin-node-docker/VERSION
USER electrs