FROM debian:bookworm-slim AS build
ARG BITCOIN_CORE_VERSION
RUN apt-get update \
  && apt-get install --yes curl git gnupg \
  && curl --fail --remote-name https://bitcoincore.org/bin/bitcoin-core-${BITCOIN_CORE_VERSION}/SHA256SUMS \
  && curl --fail --remote-name https://bitcoincore.org/bin/bitcoin-core-${BITCOIN_CORE_VERSION}/SHA256SUMS.asc \
  && curl --fail --remote-name https://bitcoincore.org/bin/bitcoin-core-${BITCOIN_CORE_VERSION}/bitcoin-${BITCOIN_CORE_VERSION}-aarch64-linux-gnu.tar.gz \
  && git clone https://github.com/bitcoin-core/guix.sigs.git \
  && gpg --import guix.sigs/builder-keys/*.gpg \
  && gpg --verify SHA256SUMS.asc \
  && shasum --algorithm 256 --check SHA256SUMS --ignore-missing \
  && tar --extract --gzip --file bitcoin-${BITCOIN_CORE_VERSION}-aarch64-linux-gnu.tar.gz

FROM debian:bookworm-slim
ARG BITCOIN_CORE_VERSION
COPY --from=build bitcoin-${BITCOIN_CORE_VERSION}/bin/bitcoin-cli /usr/local/bin/bitcoin-cli
COPY --from=build bitcoin-${BITCOIN_CORE_VERSION}/bin/bitcoind /usr/local/bin/bitcoind
RUN addgroup --gid 1001 --system bitcoin \
  && adduser --home /home/bitcoin --ingroup bitcoin --uid 1001 --system bitcoin
RUN mkdir -p /var/lib/bitcoind /var/lib/bitcoind-cookie /var/lib/tor-cookie \
  && chown bitcoin:bitcoin /var/lib/bitcoind /var/lib/bitcoind-cookie /var/lib/tor-cookie
# Copy version from repo (see additional_contexts in docker-compose.yml) last so changing it does not rebuild previous steps (compared to repo version by utilities/run.sh to detect stale image)
COPY --chmod=644 --from=repo VERSION /usr/share/bitcoin-node-docker/VERSION
USER bitcoin