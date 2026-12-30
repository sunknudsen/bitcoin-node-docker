# Upgrading to v3.0.0

Follow these steps when upgrading from v2.2.0.

## Breaking changes

See [release notes](https://github.com/sunknudsen/bitcoin-node-docker/releases/tag/v3.0.0) for everything that changed.

- **External volume has to be APFS (Encrypted) volume**: `utilities/run.sh` and `utilities/clone.sh` refuse other volumes
- **Colima config has to be updated**: `utilities/run.sh` refuses to run unless `vmType: vz`, `mounts: null` and firewall rules are found in `colima.yaml`
- **Images have to be rebuilt after every upgrade**: `utilities/run.sh` refuses to run images built using another version of repo
- **Containers and networks have to be created again**: settings of containers and of network they share changed
- **Containers run as user and group 1001 (instead of 1000)**: group 1000 is group of virtual machine login account, so owner of files of Docker volumes has to be updated
- **Address of onion service changes**: onion service is hosted by Tor (instead of being created by Bitcoin Core using control port of Tor), which generates new key on first run
- **Destination volume node was set up on is refused by `utilities/clone.sh`**: `--force` was removed and volumes cloned using v2.2.0 hold virtual machine created on Mac used to clone them, so erase them before cloning to them again
- **Short options other than `-h` were removed**: use `--profile` and `--volume` (`utilities/run.sh`); `--source` and `--destination` (`utilities/clone.sh`); `--volume` and `--watch` (`utilities/monitor.sh`). Aliases created using [README](../../README.md#create-aliases) already use them

## Steps

### Step 1: complete upgrade section of README except last step

See [upgrade](../../README.md#upgrade) (steps stop Bitcoin node, upgrade dependencies and repo, update .env and Colima config, then start Colima to update Docker and rebuild images). Last step, which stops Colima once images are rebuilt, is completed in step 3 below, given step 2 requires Colima to be running.

### Step 2: remove containers and networks created by v2.2.0

Containers and networks are created again on next run using settings of v3.0.0 (Docker volumes are kept).

> Heads-up: run command in terminal used for previous step (which sets `COLIMA_HOME` and `DOCKER_HOST`).

```console
$ docker compose \
  --profile bitcoin-core-over-mullvad \
  --profile bitcoin-core-over-tor \
  --profile bitcoin-core-over-tor-outbound-only \
  down
```

### Step 3: stop Colima

> Heads-up: run command in terminal used for previous step.

```console
$ colima --profile bitcoin-node stop
```

### Step 4: update owner of Docker volumes

Files of Docker volumes (Bitcoin Core data directory, Electrs index and Tor state) are owned by 1000, so containers cannot read or write them until their owner is updated to 1001. Script only changes owner of files and can be run more than once.

> Heads-up: replace `Docker` with external volume name (if applicable).

> Heads-up: run script on every volume used with v2.2.0 (including cloned volumes).

```console
$ upgrades/v3.0.0/update-volume-owner.sh --volume /Volumes/Docker
```

### Step 5: run Bitcoin node

See [usage](../../README.md#usage).

### Step 6: remove previous onion service key and Tor control cookie

Previous key (`onion_v3_private_key` in Bitcoin Core data directory) is no longer used but can still be read by Bitcoin Core until removed (first command fails when node never accepted inbound connections, given key was never created).

Control cookie of Tor (`control_auth_cookie` in Tor state) is no longer used either, given control port of Tor is disabled (second command requires Tor profile, given Mullvad profile does not run `tor`).

> Heads-up: run commands in another terminal while Bitcoin node is running and replace `Docker` with external volume name (if applicable) and `bitcoin-core-over-tor` with profile used.

```console
$ export DOCKER_HOST=unix:///Volumes/Docker/bitcoin-node/docker.sock

$ docker exec bitcoin-core-over-tor rm /var/lib/bitcoind/onion_v3_private_key

$ docker exec tor rm /var/lib/tor/control_auth_cookie
```

### Step 7: remove previous log files of Electrs database

Database of Electrs writes its log (which records when node was started) to memory (instead of Electrs index), so previous log files are no longer used but are kept until removed.

> Heads-up: run command in terminal used for previous step (which sets `DOCKER_HOST`) while Bitcoin node is running.

```console
$ docker exec electrs sh -c "rm --force /var/lib/electrs/bitcoin/LOG /var/lib/electrs/bitcoin/LOG.old.*"
```
