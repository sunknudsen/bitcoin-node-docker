#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)
project_name=$(basename "${project_directory}" | tr "[:upper:]" "[:lower:]")

colima_profile=bitcoin-node

clone_image=bitcoin-node-docker/clone

default_source=/Volumes/Docker
source="${default_source}"
destination=""

show_help() {
  cat << EOF
Usage: clone.sh [options]

Clone dataset to destination volume.

Options:
  --destination <destination>
                Volume to use as destination
  --source <source>
                Volume to use as source (defaults to
                ${default_source})
  -h, --help    Show this help message

Description:
  This script clones dataset by:
  1. Checking if source and destination volumes are mounted and are
     APFS (Encrypted) volumes
  2. Making sure source virtual machine is stopped
  3. Making sure node was never set up on destination volume (which
     also protects against reversing --source and --destination)
  4. Creating near-instant snapshot of source data disk (copy-on-write
     APFS clone, source data disk is never opened)
  5. Starting temporary virtual machine from source volume whose data
     disk is created on destination volume, and creating Docker
     volumes on it (data disk found on destination volume is refused
     when it holds anything other than dataset)
  6. Installing rsync in image, so container that copies dataset runs
     offline (and can only read what is copied)
  7. Attaching snapshot to temporary virtual machine as virtio block
     device (fastest disk I/O path), once rsync is installed
  8. Copying blocks, chainstate and indexes from bitcoind volume and
     everything from electrs volume using rsync (interrupted cloning
     can be resumed by running clone.sh again)
  9. Deleting temporary virtual machine and snapshot

  Cloned volume is meant to be handed over, so someone who trusts
  whoever cloned it can run node without waiting for initial block
  download and Electrs indexing (node does not validate dataset
  again).

  Destination volume only holds data disk and file Colima uses to keep
  track of it, so virtual machine is created on Mac that runs node
  from it (nothing about Mac used to clone dataset is written to
  destination volume).

  Node-specific files such as anchors.dat, banlist.json,
  fee_estimates.dat, mempool.dat, peers.dat and settings.json and Tor
  state (which holds onion service key) are not copied, so cloned
  volume does not reveal balances, transactions, peers or onion
  service of whoever cloned it (see security model for limits).

  To run node from cloned volume, complete setup of README using that
  volume on Mac that runs node (completing setup before handing
  volume over creates virtual machine on it, which names user of
  Mac).

  Destination volume should be as large as source volume.
EOF
}

while [[ $# -gt 0 ]]; do
  case "${1}" in
    --destination)
      if [[ -z "${2:-}" || "${2}" == -* ]]; then
        echo "${bold}${red}Error: missing destination${normal}" >&2
        exit 1
      fi
      destination="${2}"
      shift 2
      ;;
    --source)
      if [[ -z "${2:-}" || "${2}" == -* ]]; then
        echo "${bold}${red}Error: missing source${normal}" >&2
        exit 1
      fi
      source="${2}"
      shift 2
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    -*)
      echo "${bold}${red}Error: unknown option: ${1}${normal}" >&2
      exit 1
      ;;
    *)
      echo "${bold}${red}Error: unexpected argument: ${1}${normal}" >&2
      exit 1
      ;;
  esac
done

source="${source%/}"
destination="${destination%/}"

if [[ -z "${destination}" ]]; then
  echo "${bold}${red}Error: --destination is required${normal}" >&2
  exit 1
fi

if [[ "${destination}" == "${source}" ]]; then
  echo "${bold}${red}Error: --source cannot match --destination${normal}" >&2
  exit 1
fi

# Make sure Colima is recent enough (--mount none requires Colima 0.10.0 or later), check also fails when colima
# cannot be found
minimum_colima_version=0.10.0
colima_version=$(colima version 2> /dev/null | head -n 1 | grep --extended-regexp --only-matching '[0-9]+\.[0-9]+\.[0-9]+' || true)

if [[ "$(printf '%s\n' "${minimum_colima_version}" "${colima_version}" | sort --version-sort | head -n 1)" != "${minimum_colima_version}" ]]; then
  echo "${bold}${red}Error: Colima ${minimum_colima_version} or later is required${normal}" >&2
  exit 1
fi

# Make sure Lima is recent enough (Lima 2.2.1 and earlier formats data disk of temporary virtual machine again when
# it is started using limactl, which wipes image and Docker volumes created on it), check also fails when limactl
# cannot be found
minimum_lima_version=2.3.0
lima_version=$(limactl --version 2> /dev/null | head -n 1 | grep --extended-regexp --only-matching '[0-9]+\.[0-9]+\.[0-9]+' || true)

if [[ "$(printf '%s\n' "${minimum_lima_version}" "${lima_version}" | sort --version-sort | head -n 1)" != "${minimum_lima_version}" ]]; then
  echo "${bold}${red}Error: Lima ${minimum_lima_version} or later is required${normal}" >&2
  exit 1
fi

# Make sure volumes are mounted at these exact paths and are APFS (Encrypted) volumes (snapshot is copy-on-write
# clone, data disk is sparse file that is larger than what it holds and utilities/run.sh refuses other volumes)
for volume in "${source}" "${destination}"; do
  if ! grep --fixed-strings --quiet "on ${volume} (" <<< "$(mount)"; then
    echo "${bold}${red}Error: please connect ${volume}${normal}" >&2
    exit 1
  fi
  volume_info=$(diskutil info "${volume}" 2> /dev/null || true)
  if ! grep --extended-regexp --quiet "File System Personality:.*APFS" <<< "${volume_info}" || ! grep --extended-regexp --quiet "FileVault:[[:space:]]+Yes" <<< "${volume_info}"; then
    echo "${bold}${red}Error: ${volume} has to be APFS (Encrypted) volume${normal}" >&2
    exit 1
  fi
done

if grep --quiet '"status":"Running"' <<< "$(COLIMA_HOME="${source}" colima list --json 2> /dev/null)"; then
  echo "${bold}${red}Error: please stop Bitcoin node${normal}" >&2
  exit 1
fi

# Make sure node was never set up on destination volume (setup creates Colima config and virtual machine on volume,
# and so did cloning using earlier release), so cloned volume only holds dataset, which also protects against
# reversing --source and --destination
if [[ -e "${destination}/${colima_profile}" || -e "${destination}/_lima/colima-${colima_profile}" ]]; then
  echo "${bold}${red}Error: ${destination} holds Colima config or virtual machine (clone to volume node was never set up on)${normal}" >&2
  exit 1
fi

source_colima_config="${source}/${colima_profile}/colima.yaml"
source_data_disk="${source}/_lima/_disks/colima-${colima_profile}/datadisk"

destination_lima_disks="${destination}/_lima/_disks"
destination_data_disk="${destination_lima_disks}/colima-${colima_profile}/datadisk"
destination_data_disk_lock="${destination_lima_disks}/colima-${colima_profile}/in_use_by"
destination_state_file="${destination}/_store/colima-${colima_profile}.json"

# Temporary virtual machine runs from source volume (its files hold name of user, so they are kept off destination
# volume) and is named after profile of node, so data disk and state file it creates on destination volume carry
# names Colima looks for when node is run from destination volume
temporary_vm_home="${source}/bitcoin-node-clone"
temporary_vm_state_file="${temporary_vm_home}/_store/colima-${colima_profile}.json"

# Snapshot of source data disk is kept with temporary virtual machine and attached to it as disk, which Lima looks up
# in its disk directory (snapshot_link) and mounts at /mnt/lima-<disk name> (Colima stores /var/lib/docker in docker
# directory of data disk)
snapshot_disk=bitcoin-node-snapshot
snapshot_directory="${temporary_vm_home}/snapshot"
snapshot_link="${destination_lima_disks}/${snapshot_disk}"
snapshot_volumes="/mnt/lima-${snapshot_disk}/docker/volumes"
snapshot_bitcoind="${snapshot_volumes}/${project_name}_bitcoind/_data"
snapshot_electrs="${snapshot_volumes}/${project_name}_electrs/_data"

if [[ ! -f "${source_data_disk}" ]]; then
  echo "${bold}${red}Error: cannot find ${source_data_disk}${normal}" >&2
  exit 1
fi

# Data disk is created using size of source data disk (size set in colima.yaml of destination does not resize
# existing data disk)
data_disk_size=$(awk '$1 == "disk:" { print $2; exit }' "${source_colima_config}" 2> /dev/null || true)

if [[ ! "${data_disk_size}" =~ ^[0-9]+$ ]]; then
  echo "${bold}${red}Error: cannot read disk from ${source_colima_config}${normal}" >&2
  exit 1
fi

# From here on, colima, limactl and docker only reach temporary virtual machine (Colima is never run from destination
# volume)
export COLIMA_HOME="${temporary_vm_home}"
export LIMA_HOME="${temporary_vm_home}/_lima"
export DOCKER_HOST="unix://${temporary_vm_home}/${colima_profile}/docker.sock"

# Delete temporary virtual machine and snapshot, which may not exist (clean_up also runs before they are created).
# Data disk is kept given Colima only deletes it when --data is used
clean_up() {
  colima --profile "${colima_profile}" stop > /dev/null 2>&1 || true
  colima --profile "${colima_profile}" delete --force > /dev/null 2>&1 || true
  rm -f "${snapshot_link}"
  # Lock left on destination data disk by temporary virtual machine (when it was not stopped gracefully)
  if [[ "$(readlink "${destination_data_disk_lock}" 2> /dev/null || true)" == "${temporary_vm_home}/"* ]]; then
    rm -f "${destination_data_disk_lock}"
  fi
  # Disk directory of temporary virtual machine is symlink to destination volume, which rm does not follow
  rm -rf "${temporary_vm_home}"
}

trap clean_up EXIT

# Remove what interrupted cloning left behind
clean_up

printf "${bold}Creating snapshot of source data disk…${normal}\n"

mkdir -p "${snapshot_directory}" "${LIMA_HOME}" "${destination_lima_disks}"

# Snapshot is copy-on-write APFS clone of source data disk
cp -c "${source_data_disk}" "${snapshot_directory}/datadisk"

# Disk directory of temporary virtual machine is symlink to disk directory of destination volume, so data disk is
# created on destination volume
ln -s "${destination_lima_disks}" "${LIMA_HOME}/_disks"

ln -s "${snapshot_directory}" "${snapshot_link}"

# State file tells Colima that data disk was formatted (without it, Lima 2.2.1 and earlier formats existing data
# disk), so state file of destination volume is used when resuming or cloning again
if [[ -f "${destination_state_file}" ]]; then
  mkdir -p "${temporary_vm_home}/_store"
  cp "${destination_state_file}" "${temporary_vm_state_file}"
fi

printf "${bold}Starting temporary virtual machine…${normal}\n"

colima --profile "${colima_profile}" start \
  --activate=false \
  --cpu 2 \
  --disk "${data_disk_size}" \
  --memory 2 \
  --mount none \
  --vm-type vz

if [[ ! -f "${destination_data_disk}" ]]; then
  echo "${bold}${red}Error: cannot find ${destination_data_disk}${normal}" >&2
  exit 1
fi

# Data disk found on destination volume (when resuming or cloning again) can only hold Docker volumes dataset is
# cloned to (other volumes, such as one that holds Tor state, would otherwise be handed over)
destination_volumes=$(docker volume ls --format "{{.Name}}")

if [[ -n "${destination_volumes}" ]] && grep --fixed-strings --invert-match --line-regexp --quiet --regexp "${project_name}_bitcoind" --regexp "${project_name}_electrs" <<< "${destination_volumes}"; then
  echo "${bold}${red}Error: data disk of ${destination} holds Docker volumes other than bitcoind and electrs (clone to volume node was never set up on)${normal}" >&2
  exit 1
fi

for name in bitcoind electrs; do
  docker volume create \
    --label "com.docker.compose.project=${project_name}" \
    --label "com.docker.compose.volume=${name}" \
    "${project_name}_${name}" > /dev/null
done

printf "${bold}Installing rsync…${normal}\n"

# rsync is installed in image (which downloads packages) before snapshot is attached to temporary virtual machine,
# so container that copies dataset runs offline
if ! docker build --quiet --tag "${clone_image}" - > /dev/null << EOF
FROM debian:trixie-slim
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install --yes rsync
EOF
then
  echo "${bold}${red}Error: cannot install rsync${normal}" >&2
  exit 1
fi

colima --profile "${colima_profile}" stop

# State file is copied before dataset so interrupted cloning can be resumed
if [[ ! -f "${temporary_vm_state_file}" ]]; then
  echo "${bold}${red}Error: cannot find ${temporary_vm_state_file}${normal}" >&2
  exit 1
fi

mkdir -p "${destination}/_store"

cp "${temporary_vm_state_file}" "${destination_state_file}"

# Snapshot is attached after data disk of temporary virtual machine (which Colima expects first)
if ! limactl --log-level error edit "colima-${colima_profile}" --tty=false --set ".additionalDisks += [{\"name\": \"${snapshot_disk}\", \"format\": false}]"; then
  echo "${bold}${red}Error: cannot attach snapshot to temporary virtual machine${normal}" >&2
  exit 1
fi

if ! limactl --log-level error start "colima-${colima_profile}"; then
  echo "${bold}${red}Error: cannot start temporary virtual machine${normal}" >&2
  exit 1
fi

# Docker socket is forwarded to host once Docker is running in temporary virtual machine, which may be after
# virtual machine is reported as started
docker_ready=false
for attempt in $(seq 1 60); do
  if docker info > /dev/null 2>&1; then
    docker_ready=true
    break
  fi
  sleep 1
done

if [[ "${docker_ready}" != true ]]; then
  echo "${bold}${red}Error: cannot reach Docker of temporary virtual machine${normal}" >&2
  exit 1
fi

# Directories that are copied are looked up at exact path in snapshot (instead of being searched for), so directory
# created by container in its volume cannot be mistaken for them
for directory in "${snapshot_bitcoind}/blocks" "${snapshot_bitcoind}/chainstate" "${snapshot_bitcoind}/indexes" "${snapshot_electrs}"; do
  if ! limactl --log-level error shell --workdir / "colima-${colima_profile}" sudo test -d "${directory}" < /dev/null; then
    echo "${bold}${red}Error: cannot find source Docker volumes (make sure source virtual machine was stopped gracefully)${normal}" >&2
    exit 1
  fi
  # Make sure directory is not symbolic link (which could point container that copies dataset to files outside
  # dataset, such as Tor state)
  if limactl --log-level error shell --workdir / "colima-${colima_profile}" sudo test -L "${directory}" < /dev/null; then
    echo "${bold}${red}Error: ${directory} is symbolic link (source volume may have been tampered with)${normal}" >&2
    exit 1
  fi
done

# Temporary virtual machine is deleted whether cloning succeeds or not, so status is kept for later, and Ctrl+C is
# noted so interrupted cloning can be told apart from failed cloning
status=0
interrupted=false

trap 'interrupted=true' INT

# Container can only read directories that are copied (--mount fails when directory is missing, whereas --volume
# would create it) and write to Docker volumes of destination. Docker only sends Ctrl+C to first process of
# container, so init process is used to pass it on to rsync (which would otherwise keep copying)
docker run --env TERM --env TINI_KILL_PROCESS_GROUP=1 --init --interactive --network none --pull never --rm --security-opt no-new-privileges:true \
  --mount "type=bind,source=${snapshot_bitcoind}/blocks,target=/mnt/source/bitcoind/blocks,readonly" \
  --mount "type=bind,source=${snapshot_bitcoind}/chainstate,target=/mnt/source/bitcoind/chainstate,readonly" \
  --mount "type=bind,source=${snapshot_bitcoind}/indexes,target=/mnt/source/bitcoind/indexes,readonly" \
  --mount "type=bind,source=${snapshot_electrs},target=/mnt/source/electrs,readonly" \
  --volume "${project_name}_bitcoind:/mnt/destination/bitcoind" \
  --volume "${project_name}_electrs:/mnt/destination/electrs" \
  "${clone_image}" \
  bash -s < "${project_directory}/utilities/clone-guest.sh" || status=$?

trap - INT

printf "${bold}Deleting temporary virtual machine and snapshot…${normal}\n"

# Image and build cache used to clone dataset are stored on data disk, so they are removed from it
docker image rm "${clone_image}" > /dev/null 2>&1 || true
docker builder prune --all --force > /dev/null 2>&1 || true

# Failing to stop or delete temporary virtual machine does not end script (clean_up tries again when script exits),
# so reason cloning was refused or failed is still reported
colima --profile "${colima_profile}" stop || true

colima --profile "${colima_profile}" delete --force || true

# Script that copies dataset exits using 64 when it refuses to (see clone-guest.sh)
if [[ "${status}" == 64 ]]; then
  echo "${bold}${red}Error: bitcoind volume of ${destination} holds files other than dataset (clone to volume node was never set up on)${normal}" >&2
  exit 1
fi

if [[ "${status}" != 0 && "${interrupted}" == true ]]; then
  echo "${bold}${red}Error: cloning was interrupted, please run clone.sh again to resume${normal}" >&2
  exit 1
fi

if [[ "${status}" != 0 ]]; then
  echo "${bold}${red}Error: cloning failed, please run clone.sh again to resume${normal}" >&2
  exit 1
fi

printf "${bold}Cloned dataset to %s${normal}\n" "${destination}"
