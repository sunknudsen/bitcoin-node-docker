# bitcoin-node-docker

## Run a Bitcoin node on Apple silicon

This [Docker Compose](https://docs.docker.com/compose/) template is used to run a Bitcoin node on Apple silicon Mac running macOS storing blockchain dataset on external APFS (Encrypted) volume.

[Bitcoin Core](https://bitcoincore.org/) traffic is routed over [Mullvad](https://mullvad.net/en) or [Tor](https://www.torproject.org/) (direct connections are blocked), and Docker containers are isolated from macOS host, run as read-only and, except `tor`, do not have direct Internet access.

An [Electrs](https://github.com/romanz/electrs) server is the only exposed service to which [Electrum](https://electrum.org/) can connect on macOS via `127.0.0.1:50001`.

See [security model](docs/security-model.md) for boundaries, safeguards and known residual risks.

If you wish to support project, please star [repo](https://github.com/sunknudsen/bitcoin-node-docker) and consider a [donation](https://sunknudsen.com/donate).

## Required hardware

- Apple silicon Mac running macOS
- External APFS (Encrypted) volume (faster is better, aluminum NVMe enclosure recommended)

If you don’t have a spare enclosure and 2TB NVMe disk, here are two options:

**Budget option:** [sharge Disk Plus](https://sharge.com/products/disk-plus) + [2TB WD_BLACK SN7100 M.2 2280 NVMe](https://shop.sandisk.com/en-us/products/ssd/internal-ssd/wd-black-sn7100-nvme-internal-ssd?sku=WDS200T4X0E-00CJA0)

**Performance option:** [OWC Express 1M2](https://www.owc.com/solutions/express-1m2) + [2TB SAMSUNG 990 PRO M.2 2280 NVMe](https://www.samsung.com/us/computing/memory-storage/solid-state-drives/990-pro-pcie-4-0-nvme-ssd-2tb-mz-v9p2t0b-am/)

Both of these options can usually be purchased on Amazon (preferably shipped and sold by Amazon for warranty).

When using a Mac with passive cooling, running [utilities/monitor.sh](utilities/monitor.sh) is recommended. If thermal pressure isn’t nominal (green), using a stand and a fan is recommended during initial block download.

## Setup

### Step 1: clone repo

> Heads-up: running `git` will trigger “Command Line Tools” install unless already installed.

> Heads-up: replace `v2.2.0` with desired [release](https://github.com/sunknudsen/bitcoin-node-docker/releases) tag.

```console
$ git clone https://github.com/sunknudsen/bitcoin-node-docker.git

$ cd bitcoin-node-docker

$ git checkout v2.2.0
```

### Step 2: install [Homebrew](https://brew.sh/)

```console
$ /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/master/install.sh)"

$ echo 'export PATH=$PATH:/opt/homebrew/bin' >> ~/.zshrc && source ~/.zshrc
```

### Step 3: disable Homebrew analytics

```console
$ brew analytics off
```

### Step 4: install dependencies

[wakeful](https://github.com/sunknudsen/wakeful) is used to prevent automatic sleep, stop Docker Compose services and eject external volume before computer sleeps (see [caveats](#sleep-during-initial-block-download)).

```console
$ brew install colima docker docker-buildx docker-compose sunknudsen/tap/wakeful
```

### Step 5: configure [Docker](https://docs.docker.com/)

```console
$ mkdir -p $HOME/.docker

$ cp config.json.sample $HOME/.docker/config.json
```

### Step 6: configure [Colima](https://github.com/abiosoft/colima)

`colima.yaml.sample` provisions firewall rules and installs security updates of virtual machine (including kernel) in background when virtual machine starts and daily while it is running (upgraded kernel is used on next start).

Colima virtual machine image ships with Docker and containerd that may be months old and are not covered by security updates, so they are updated using `colima update` (see [upgrade](#upgrade)).

Package manager is locked while security updates are being installed, so command that precedes `colima update` waits until they are installed (which may take a few minutes).

> Heads-up: replace `Docker` with external volume name and adjust `cpu` and `memory` if hardware can handle heavier workloads (defaults are optimized for Apple silicon MacBook Air computers with 8GB of memory and passive cooling).

> Heads-up: when using [cloned](#clone-bitcoin-node-docker-dataset) volume, node does not validate dataset again (dataset that was tampered with could report balances or transactions that do not exist), so only use volume cloned by someone trusted.

```console
$ export COLIMA_HOME=/Volumes/Docker

$ mkdir -p ${COLIMA_HOME}/bitcoin-node

$ cp colima.yaml.sample ${COLIMA_HOME}/bitcoin-node/colima.yaml

$ colima --profile bitcoin-node start \
  --cpu 2 \
  --disk 2048 \
  --memory 4

$ colima --profile bitcoin-node ssh -- sh -c "while systemctl is-active --quiet security-upgrades; do sleep 5; done"

$ colima --profile bitcoin-node update

$ colima --profile bitcoin-node stop
```

### Step 7: configure .env

`utilities/update-dotenv.sh` updates .env to desired versions.

> Heads-up: use `BITCOIND_DB_CACHE` to set database cache memory allocation (defaults to `2048`).

> Heads-up: use `BITCOIND_MAX_UPLOAD_TARGET` to set daily upload target (defaults to unlimited, use `500M` for a 500MB per day upload target).

> Heads-up: use `BITCOIND_PERSIST_MEMPOOL` to set mempool persistence (defaults to non-persistent, use `1` to enable mempool persistence if node runs 24/7[<sup>1</sup>](#fee-estimates)).

> Heads-up: updating `TOR_VERSION` to latest version is required given Tor package repository only indexes latest version.

```console
$ cp .env.sample .env

$ utilities/update-dotenv.sh
```

## Caveats

### Fee estimates

When Bitcoin node does not run 24/7 or mempool persistence is disabled and node restarts, mempool is stale and, as a result, fee estimates are not consistent with network averages.

Before broadcasting transactions, it is recommended to allow node to sync to tip, wait a few hours for mempool to calibrate and confirm fee estimates using public mempool explorer such as [https://mempool.space/](https://mempool.space/).

### Sleep during initial block download

During initial block download (or when catching up after node has been offline for a while), bitcoind holds large amount of unsaved data in memory and can take well over 30 seconds to shut down gracefully.

[wakeful](https://github.com/sunknudsen/wakeful) prevents automatic sleep, but forced sleep (closing lid or using Apple menu → Sleep) cannot be prevented — macOS sleeps 30 seconds after sleep is requested. wakeful uses that window to stop node: services are asked to stop gracefully and, when still running after 15 seconds, killed so Colima can be stopped and external volume ejected before computer sleeps. When bitcoind needs more time than that, it is killed mid-shutdown (or computer sleeps while node is still writing to external volume), which can lead to data corruption.

Before closing lid or putting computer to sleep, stop node using <kbd>Ctrl+C</kbd> and wait for volume to be ejected.

## Usage

Using Mullvad profile is recommended during initial block download to considerably speed things up (initial block download is expected to take about 48-72 hours using defaults on fast Internet connection and using wired Ethernet connection is recommended).

**Do not close lid or put computer to sleep during initial block download as this can lead to data corruption (see [caveats](#sleep-during-initial-block-download)).**

Using Tor outbound-only profile is recommended when running node on the go over cellular networks (**warning:** block download can still use considerable bandwidth so syncing node beforehand is recommended).

**Using Tor profile is recommended after initial block download has completed.**

**Use <kbd>Ctrl+C</kbd> to stop node and eject volume.**

> Heads-up: containers can read and write clipboard of host using terminal emulator, in iTerm2 (Settings → General → Selection), uncheck “Applications in terminal may access clipboard” and set “Allow sending of clipboard contents?” to “Never” (see [security model](docs/security-model.md)).

### Run Bitcoin Core and route traffic over Mullvad

> Heads-up: replace `Docker` with external volume name (if applicable).

> Heads-up: requires Mullvad [app](https://mullvad.net/en/download/vpn/macos) and [subscription](https://mullvad.net/en/pricing) and using [WireGuard](https://mullvad.net/en/servers?status=true&type=wireguard) server.

```console
$ mullvad connect

$ wakeful utilities/run.sh \
  --profile bitcoin-core-over-mullvad \
  --volume /Volumes/Docker
```

### Run Bitcoin Core and route traffic over Tor

> Heads-up: replace `Docker` with external volume name (if applicable).

```console
$ wakeful utilities/run.sh \
  --profile bitcoin-core-over-tor \
  --volume /Volumes/Docker
```

### Run Bitcoin Core and route traffic over Tor (outbound-only)

> Heads-up: replace `Docker` with external volume name (if applicable).

```console
$ wakeful utilities/run.sh \
  --profile bitcoin-core-over-tor-outbound-only \
  --volume /Volumes/Docker
```

### Run Electrum

`electrum/run.sh` starts Electrum without wallet persistence using RAM disk.

> Heads-up: requires Electrum [app](https://electrum.org/#download).

```console
$ electrum/run.sh
```

## Upgrade

> Heads-up: when release breaks existing setups, follow steps found in its folder of [upgrades](upgrades) instead (they say when to complete steps below).

### Step 1: stop Bitcoin node using <kbd>Ctrl+C</kbd> (if running)

### Step 2: upgrade dependencies

```console
$ brew upgrade colima docker docker-buildx docker-compose lima sunknudsen/tap/wakeful
```

### Step 3: upgrade repo

> Heads-up: replace `v2.2.0` with desired [release](https://github.com/sunknudsen/bitcoin-node-docker/releases) tag (use `utilities/run.sh --version` to show current version).

```console
$ git fetch

$ git checkout v2.2.0
```

### Step 4: update .env

`utilities/update-dotenv.sh` updates .env to desired versions.

> Heads-up: updating `TOR_VERSION` to latest version is required given Tor package repository only indexes latest version.

```console
$ utilities/update-dotenv.sh
```

### Step 5: update Colima config

`colima.yaml.sample` may have changed since Colima was configured, so `utilities/update-colima-config.sh` replaces `colima.yaml` with `colima.yaml.sample` while keeping `cpu`, `disk` and `memory`.

> Heads-up: replace `Docker` with external volume name (if applicable) and reconnect external volume if it was ejected when stopping Bitcoin node.

> Heads-up: other changes made to `colima.yaml` are not kept (see `colima.yaml.backup`).

```console
$ utilities/update-colima-config.sh --volume /Volumes/Docker
```

### Step 6: update Docker

Updates Docker and containerd running in virtual machine, which are not covered by security updates installed in background.

Package manager is locked while security updates are being installed, so command that precedes `colima update` waits until they are installed (which may take a few minutes).

> Heads-up: replace `Docker` with external volume name (if applicable).

```console
$ export COLIMA_HOME=/Volumes/Docker

$ colima --profile bitcoin-node start

$ colima --profile bitcoin-node ssh -- sh -c "while systemctl is-active --quiet security-upgrades; do sleep 5; done"

$ colima --profile bitcoin-node update
```

### Step 7: rebuild images

Images are rebuilt after every upgrade (containers are created again using rebuilt images on next run, Docker volumes are kept).

Electrs is built from source, which takes a while unless Docker build cache holds previous build.

> Heads-up: run commands in terminal used for previous step (which sets `COLIMA_HOME`) and replace `bitcoin-core-over-tor` with desired profile.

> Heads-up: each profile has its own Bitcoin Core image, so run last command once per profile used.

> Heads-up: `utilities/run.sh` refuses to run images built using another version of repo.

```console
$ export DOCKER_HOST=unix://${COLIMA_HOME}/bitcoin-node/docker.sock

$ docker compose --profile bitcoin-core-over-tor build
```

### Step 8: stop Colima

```console
$ colima --profile bitcoin-node stop
```

## Extras

### Create aliases

Once aliases have been created, one can run `bitcoin-node` to start Bitcoin node and `electrum` to start Electrum without wallet persistence.

**Use <kbd>Ctrl+C</kbd> to stop Bitcoin node and eject volume.**

> Heads-up: replace `$HOME/bitcoin-node-docker` with path to bitcoin-node-docker folder, `bitcoin-core-over-tor` with desired profile and `Docker` with external volume name (if applicable).

```console
$ cat << 'EOF' >> $HOME/.zshrc
# Set bitcoin-node-docker aliases
alias bitcoin-node="wakeful $HOME/bitcoin-node-docker/utilities/run.sh --profile bitcoin-core-over-tor --volume /Volumes/Docker"
alias electrum="$HOME/bitcoin-node-docker/electrum/run.sh"
EOF

$ source $HOME/.zshrc
```

### Clone bitcoin-node-docker dataset

Cloning copies dataset to destination volume, which can be handed over so someone who trusts whoever cloned it can run node without waiting for initial block download and Electrs indexing. Cloned volume only holds blockchain dataset (which is public), so it does not reveal balances, transactions, peers or onion service of whoever cloned it or user of Mac used to clone it (see [security model](docs/security-model.md#cloned-volume-only-holds-dataset) for limits).

To run node from cloned volume, complete [setup](#setup) using that volume, then run node, which syncs blocks mined since dataset was cloned.

> Heads-up: replace `/Volumes/Clone` with destination volume name and use `--source` to override source volume (if applicable).

> Heads-up: destination volume has to be APFS (Encrypted) volume node was never set up on and should be as large as source volume.

> Heads-up: do not complete setup using cloned volume before handing it over (setup creates virtual machine on volume, which names user of Mac).

```console
$ utilities/clone.sh --destination /Volumes/Clone
```