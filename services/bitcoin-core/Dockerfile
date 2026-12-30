FROM debian:trixie-slim AS build
ARG BITCOIN_CORE_VERSION
ARG BITCOIN_CORE_SIGNING_KEYS="152812300785C96444D3334D17565732E08E5E41 E777299FC265DD04793070EB944D35F9AC3DB76A ED9BDF7AD6A55E232E84524257FF9BDBCC301009"
# gpg exits using 2 when signature cannot be checked (key of signer is not found in guix.sigs), which is accepted given at least two of three expected builders have to be among signers, while bad signature (1) fails build (as contrib/verify-binaries/verify.py of Bitcoin Core does)
RUN apt-get update && \
    apt-get install --yes curl git gnupg && \
    curl --fail --location --proto '=https' --remote-name --show-error --silent https://bitcoincore.org/bin/bitcoin-core-${BITCOIN_CORE_VERSION}/SHA256SUMS && \
    curl --fail --location --proto '=https' --remote-name --show-error --silent https://bitcoincore.org/bin/bitcoin-core-${BITCOIN_CORE_VERSION}/SHA256SUMS.asc && \
    curl --fail --location --proto '=https' --remote-name --show-error --silent https://bitcoincore.org/bin/bitcoin-core-${BITCOIN_CORE_VERSION}/bitcoin-${BITCOIN_CORE_VERSION}-aarch64-linux-gnu.tar.gz && \
    git clone https://github.com/bitcoin-core/guix.sigs.git && \
    gpg --import guix.sigs/builder-keys/*.gpg && \
    { gpg --status-fd 1 --verify SHA256SUMS.asc SHA256SUMS > /tmp/status || test $? -eq 2; } && \
    printf '%s\n' ${BITCOIN_CORE_SIGNING_KEYS} > /tmp/signing_keys && \
    test "$(awk '$2 == "VALIDSIG" { print $NF }' /tmp/status | sort --unique | grep --count --fixed-strings --line-regexp --file /tmp/signing_keys)" -ge 2 && \
    sha256sum --check --ignore-missing SHA256SUMS && \
    tar --extract --file bitcoin-${BITCOIN_CORE_VERSION}-aarch64-linux-gnu.tar.gz --gzip

FROM debian:trixie-slim
ARG BITCOIN_CORE_VERSION
COPY --from=build bitcoin-${BITCOIN_CORE_VERSION}/bin/bitcoin-cli /usr/local/bin/bitcoin-cli
COPY --from=build bitcoin-${BITCOIN_CORE_VERSION}/bin/bitcoind /usr/local/bin/bitcoind
RUN apt-get update && \
    apt-get install --yes adduser && \
    apt-get clean && \
    rm --force --recursive /var/lib/apt/lists/*
RUN addgroup --gid 1001 --system bitcoin && \
    adduser --home /home/bitcoin --ingroup bitcoin --uid 1001 --system bitcoin
RUN mkdir --parents /var/lib/bitcoind /var/lib/bitcoind-cookie /var/lib/tor-hostname && \
    chown bitcoin:bitcoin /var/lib/bitcoind /var/lib/bitcoind-cookie /var/lib/tor-hostname
# Copy version from repo (see additional_contexts in docker-compose.yml) last so changing it does not rebuild previous steps (compared to repo version by utilities/run.sh to detect stale image)
COPY --chmod=644 --from=repo VERSION /usr/share/bitcoin-node-docker/VERSION
USER bitcoin
