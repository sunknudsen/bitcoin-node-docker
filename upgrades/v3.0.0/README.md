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
- **Destination volume of clone can only hold dataset**: `utilities/clone.sh` refuses volume that node was set up on (`--force` was removed) and volumes cloned using v2.2.0 (which hold virtual machine), so erase them as APFS (Encrypted) volumes using Disk Utility before cloning to them again
- **Options have to use long form (other than `-h`)**: `utilities/clone.sh` takes `--destination` and `--source`, `utilities/monitor.sh` takes `--volume` and `--watch` and `utilities/run.sh` takes `--profile` and `--volume` (aliases created using [README](../../README.md#create-aliases) already use long form)

## Upgrade steps

### Step 1: complete upgrade section of README except last step

See [upgrade](../../README.md#upgrade) (steps stop Bitcoin node, upgrade dependencies and repo, update .env and Colima config, then start Colima to update Docker and rebuild images). Last step, which stops Colima once images are rebuilt, is completed in step 3 below, given step 2 requires Colima to be running.

### Step 2: remove containers and networks created by v2.2.0

Containers and networks are created again on next run using settings of v3.0.0 (Docker volumes are kept).

> Heads-up: run command in same terminal as previous step (which sets `COLIMA_HOME` and `DOCKER_HOST`).

```console
$ docker compose \
  --profile bitcoin-core-over-mullvad \
  --profile bitcoin-core-over-tor \
  --profile bitcoin-core-over-tor-outbound-only \
  down
```

### Step 3: stop Colima

> Heads-up: run command in same terminal as previous step (where `COLIMA_HOME` is set).

```console
$ colima --profile bitcoin-node stop
```

### Step 4: update Docker volumes

Files of Docker volumes (Bitcoin Core data directory, Electrs index and Tor state) are owned by 1000, so containers cannot read from or write to them until their owner is updated to 1001.

Script also removes files that are no longer used (previous onion service key, control cookie of Tor and log files of Electrs database). Nothing else is changed, so running it again is harmless.

> Heads-up: replace `Docker` with external volume name (if applicable).

```console
$ upgrades/v3.0.0/update-volumes.sh --volume /Volumes/Docker
```

### Step 5: run Bitcoin node

> Heads-up: replace `bitcoin-core-over-tor` with desired profile and `Docker` with external volume name (if applicable).

> Heads-up: Mullvad profile requires running `mullvad connect` first (see [usage](../../README.md#usage)).

```console
$ wakeful utilities/run.sh \
  --profile bitcoin-core-over-tor \
  --volume /Volumes/Docker
```
