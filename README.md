# bitcoin-node-docker

## Run a Bitcoin node on Apple silicon

This [Docker Compose](https://docs.docker.com/compose/) template is used to run a Bitcoin node on Apple silicon Mac running macOS storing blockchain dataset on external APFS (Encrypted) volume.

One can route [Bitcoin Core](https://bitcoincore.org/) traffic over [Mullvad](https://mullvad.net/en) or [Tor](https://www.torproject.org/) for additional privacy (Docker containers are isolated from macOS host, run as read-only and, except `tor`, do not have direct Internet access).

An [Electrs](https://github.com/romanz/electrs) server is the only exposed service to which [Electrum](https://electrum.org/) can connect on macOS via `127.0.0.1:50001`.

If you wish to support this project, please star [repo](https://github.com/sunknudsen/bitcoin-node-docker) and consider a [donation](https://sunknudsen.com/donate).

## Required hardware

- Apple silicon Mac running macOS
- External APFS (Encrypted) volume (faster is better, aluminum NVMe enclosure recommended)

If you don’t have a spare enclosure and 2TB NVMe disk, here are two great options:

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

> Heads-up: [wakeful](https://github.com/sunknudsen/wakeful) is used to prevent automatic sleep, stop Docker Compose services and eject external volume before computer sleeps (see [caveats](#sleep-during-initial-block-download)).

```console
$ brew install colima docker docker-buildx docker-compose sunknudsen/tap/wakeful
```

### Step 5: configure [Docker](https://docs.docker.com/)

```console
$ mkdir -p $HOME/.docker

$ cp config.json.sample $HOME/.docker/config.json
```

### Step 6: configure [Colima](https://github.com/abiosoft/colima)

> Heads-up: skip this step when using [cloned dataset](#clone-bitcoin-node-docker-dataset) (Colima is already configured on cloned volume).

> Heads-up: replace `Docker` with external volume name and adjust `cpu` and `memory` if hardware can handle heavier workloads (defaults are optimized for Apple silicon MacBook Air computers with 8GB of memory and passive cooling).

> Heads-up: `colima.yaml.sample` provisions firewall rules and installs security updates of virtual machine (including kernel) in background whenever virtual machine is running (upgraded kernel is used on next start).

> Heads-up: Colima virtual machine image ships with Docker and containerd that may be months old and are not covered by security updates, so they are updated using `colima update` (see [upgrade](#upgrade)).

> Heads-up: package manager is locked while security updates are being installed, so command that precedes `colima update` waits until they are installed (which may take a few minutes).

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
```

### Step 7: configure .env

> Heads-up: use `BITCOIND_DB_CACHE` to set database cache memory allocation (defaults to `2048`).

> Heads-up: use `BITCOIND_MAX_UPLOAD_TARGET` to set daily upload target (defaults to unlimited, use `500M` for a 500MB per day upload target).

> Heads-up: use `BITCOIND_PERSIST_MEMPOOL` to set mempool persistence (defaults to non-persistent, use `1` to enable mempool persistence if node runs 24/7[<sup>1</sup>](#fee-estimates)).

> Heads-up: use `utilities/update-dotenv.sh` to update .env to desired versions (updating `TOR_VERSION` to latest version is required given Tor package repository only indexes latest version).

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

> Heads-up: requires Electrum [app](https://electrum.org/#download).

> Heads-up: `electrum/run.sh` starts Electrum without data persistence using RAM disk.

```console
$ electrum/run.sh
```

## Upgrade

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

> Heads-up: use `utilities/update-dotenv.sh` to update .env to desired versions (updating `TOR_VERSION` to latest version is required given Tor package repository only indexes latest version).

```console
$ utilities/update-dotenv.sh
```

### Step 5: update Colima config

> Heads-up: replace `Docker` with external volume name (if applicable) and reconnect external volume if it was ejected when stopping Bitcoin node.

> Heads-up: `colima.yaml.sample` may have changed since Colima was configured, so `utilities/update-colima-config.sh` replaces `colima.yaml` with `colima.yaml.sample` while keeping `cpu`, `disk` and `memory` (other changes made to `colima.yaml` are not kept, see `colima.yaml.backup`).

```console
$ utilities/update-colima-config.sh --volume /Volumes/Docker
```

### Step 6: update Docker

> Heads-up: replace `Docker` with external volume name (if applicable).

> Heads-up: updates Docker and containerd running in virtual machine, which are not covered by security updates installed in background.

> Heads-up: package manager is locked while security updates are being installed, so command that precedes `colima update` waits until they are installed (which may take a few minutes).

```console
$ export COLIMA_HOME=/Volumes/Docker

$ colima --profile bitcoin-node start

$ colima --profile bitcoin-node ssh -- sh -c "while systemctl is-active --quiet security-upgrades; do sleep 5; done"

$ colima --profile bitcoin-node update
```

### Step 7: rebuild images

> Heads-up: replace `bitcoin-core-over-tor` with desired profile and `Docker` with external volume name (if applicable).

> Heads-up: `utilities/run.sh` refuses to run images built using another version of repo, so images are rebuilt after every upgrade (containers are created again using rebuilt images on next run, Docker volumes are kept).

> Heads-up: Electrs is built from source, which takes a while unless Docker build cache holds previous build.

```console
$ export DOCKER_HOST=unix://${COLIMA_HOME}/bitcoin-node/docker.sock

$ docker compose --profile bitcoin-core-over-tor build
```

### Step 8: stop Colima

```console
$ colima --profile bitcoin-node stop
```

### Step 9: run Bitcoin node

> Heads-up: replace `bitcoin-core-over-tor` with desired profile and `Docker` with external volume name (if applicable).

```console
$ wakeful utilities/run.sh \
  --profile bitcoin-core-over-tor \
  --volume /Volumes/Docker
```

## Extras

### Create aliases

> Heads-up: replace `$HOME/bitcoin-node-docker` with path to bitcoin-node-docker folder, `bitcoin-core-over-tor` with desired profile and `Docker` with external volume name (if applicable).

Once aliases have been created, one can run `bitcoin-node` to start Bitcoin node and `electrum` to start Electrum without data persistence.

**Use <kbd>Ctrl+C</kbd> to stop Bitcoin node and eject volume.**

```console
$ cat << 'EOF' >> $HOME/.zshrc
# Set bitcoin-node-docker aliases
alias bitcoin-node="wakeful $HOME/bitcoin-node-docker/utilities/run.sh --profile bitcoin-core-over-tor --volume /Volumes/Docker"
alias electrum="$HOME/bitcoin-node-docker/electrum/run.sh"
EOF

$ source $HOME/.zshrc
```

### Clone bitcoin-node-docker dataset

Cloning copies dataset to destination volume (once cloned, run node from destination volume using `utilities/run.sh`). Cloned volume can be shared without revealing anything about one’s addresses or transactions.

When using cloned volume on another Mac, complete [setup](#setup) steps 1 to 5 and step 7 (skip step 6 given Colima is already configured on cloned volume) and run node (images are built on first run and node syncs blocks mined since dataset was cloned).

> Heads-up: replace `/Volumes/Clone` with destination volume name (destination volume should be as large as source volume and keep same volume name when running node) and use `--source` to override source volume (if applicable).

```console
$ utilities/clone.sh --destination /Volumes/Clone
```