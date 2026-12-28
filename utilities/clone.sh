#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)
project_name=$(basename "${project_directory}" | tr "[:upper:]" "[:lower:]")

colima_profile=bitcoin-node
colima_worker_profile=bitcoin-node-worker

clone_image=bitcoin-node-docker/clone

default_source=/Volumes/Docker
source="${default_source}"
destination=""
force=false

show_help() {
  cat << EOF
Usage: clone.sh [options]

Clone dataset to destination volume.

Options:
  --destination <destination>
                Volume to use as destination
  --force       Clone even if destination dataset is ahead of source
                dataset
  --source <source>
                Volume to use as source (defaults to
                ${default_source})
  -h, --help    Show this help message

Description:
  This script clones dataset by:
  1. Checking if source and destination volumes are mounted
  2. Making sure source virtual machine is stopped
  3. Provisioning destination virtual machine and Docker volumes
  4. Creating near-instant copy-on-write APFS clone of source data
     disk (source data disk is never opened)
  5. Starting temporary worker virtual machine (profile
     bitcoin-node-worker) and attaching source data disk clone and
     destination data disk as virtio block devices (fastest disk I/O
     path)
  6. Installing rsync in image, so container that has access to data
     disks runs offline
  7. Making sure destination dataset is not ahead of source dataset
     (protects against reversing --source and --destination)
  8. Copying blocks, chainstate and indexes from bitcoind volume and
     everything from electrs volume using rsync (interrupted cloning
     can be resumed by running clone.sh again)
  9. Deleting temporary worker virtual machine and source data disk
     clone

  Node-specific files such as anchors.dat, banlist.json,
  fee_estimates.dat, mempool.dat, onion_v3_private_key, peers.dat and
  settings.json are excluded so dataset can be shared without
  revealing anything about one’s addresses or transactions.

  Once cloned, run node using run.sh --volume <destination>.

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
    --force)
      force=true
      shift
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

if [[ -z "${destination}" ]]; then
  echo "${bold}${red}Error: --destination is required${normal}" >&2
  exit 1
fi

if [[ "${destination}" == "${source}" ]]; then
  echo "${bold}${red}Error: --source cannot match --destination${normal}" >&2
  exit 1
fi

if ! command -v limactl > /dev/null; then
  echo "${bold}${red}Error: cannot find limactl${normal}" >&2
  exit 1
fi

minimum_colima_version=0.10.0
colima_version=$(colima version 2> /dev/null | head -n 1 | grep --extended-regexp --only-matching '[0-9]+\.[0-9]+\.[0-9]+' || true)

if [[ "$(printf '%s\n' "${minimum_colima_version}" "${colima_version}" | sort --version-sort | head -n 1)" != "${minimum_colima_version}" ]]; then
  echo "${bold}${red}Error: Colima ${minimum_colima_version} or later is required${normal}" >&2
  exit 1
fi

export COLIMA_HOME="${source}"

source_mount=$(grep --fixed-strings "on ${COLIMA_HOME} (" <<< "$(mount)" || true)

if ! grep --quiet "apfs" <<< "${source_mount}"; then
  echo "${bold}${red}Error: please connect ${COLIMA_HOME} (must be APFS volume)${normal}" >&2
  exit 1
fi

if ! grep --fixed-strings --quiet "on ${destination} (" <<< "$(mount)"; then
  echo "${bold}${red}Error: please connect ${destination}${normal}" >&2
  exit 1
fi

if grep --quiet '"status":"Running"' <<< "$(colima list --json 2> /dev/null)"; then
  echo "${bold}${red}Error: please stop Bitcoin node${normal}" >&2
  exit 1
fi

source_datadisk="${source}/_lima/_disks/colima-${colima_profile}/datadisk"
destination_datadisk="${destination}/_lima/_disks/colima-${colima_profile}/datadisk"
clone_directory="${source}/bitcoin-node-dataset-source"
source_symlink="${destination}/_lima/_disks/bitcoin-node-dataset-source"
destination_symlink="${destination}/_lima/_disks/bitcoin-node-dataset-destination"

if [[ ! -f "${source_datadisk}" ]]; then
  echo "${bold}${red}Error: cannot find ${source_datadisk}${normal}" >&2
  exit 1
fi

destination_docker_host="unix://${destination}/${colima_profile}/docker.sock"
worker_docker_host="unix://${destination}/${colima_worker_profile}/docker.sock"

if [[ ! -f "${destination}/${colima_profile}/colima.yaml" ]]; then
  mkdir -p "${destination}/${colima_profile}"
  cp "${project_directory}/colima.yaml.sample" "${destination}/${colima_profile}/colima.yaml"
fi

printf "${bold}Provisioning destination virtual machine…${normal}\n"

# Stop destination virtual machine when provisioning fails or is interrupted
trap 'COLIMA_HOME="${destination}" colima --profile "${colima_profile}" stop' EXIT

COLIMA_HOME="${destination}" colima --profile "${colima_profile}" start

if [[ -n "$(DOCKER_HOST="${destination_docker_host}" docker ps --filter volume="${project_name}_bitcoind" --quiet)" || -n "$(DOCKER_HOST="${destination_docker_host}" docker ps --filter volume="${project_name}_electrs" --quiet)" ]]; then
  echo "${bold}${red}Error: please stop Bitcoin node on destination${normal}" >&2
  exit 1
fi

for name in bitcoind electrs; do
  DOCKER_HOST="${destination_docker_host}" docker volume create \
    --label "com.docker.compose.project=${project_name}" \
    --label "com.docker.compose.volume=${name}" \
    "${project_name}_${name}" > /dev/null
done

COLIMA_HOME="${destination}" colima --profile "${colima_profile}" stop

trap - EXIT

if [[ ! -f "${destination_datadisk}" ]]; then
  echo "${bold}${red}Error: cannot find ${destination_datadisk}${normal}" >&2
  exit 1
fi

datadisk_uuid() {
  offset=0
  if [[ "$(xxd -plain -s 512 -l 8 "${1}")" == "4546492050415254" ]]; then
    start_sector_hex=$(xxd -plain -s 1056 -l 8 "${1}" | fold -w 2 | tail -r | tr -d "\n")
    offset=$((16#${start_sector_hex} * 512))
  fi
  if [[ "$(xxd -plain -s $((offset + 1080)) -l 2 "${1}")" != "53ef" ]]; then
    return 1
  fi
  xxd -plain -s $((offset + 1128)) -l 16 "${1}" | sed 's/^\(.\{8\}\)\(.\{4\}\)\(.\{4\}\)\(.\{4\}\)\(.\{12\}\)$/\1-\2-\3-\4-\5/'
}

if ! source_uuid=$(datadisk_uuid "${source_datadisk}"); then
  echo "${bold}${red}Error: cannot find ext4 filesystem on ${source_datadisk}${normal}" >&2
  exit 1
fi

if ! destination_uuid=$(datadisk_uuid "${destination_datadisk}"); then
  echo "${bold}${red}Error: cannot find ext4 filesystem on ${destination_datadisk}${normal}" >&2
  exit 1
fi

if [[ -z "${source_uuid}" || -z "${destination_uuid}" || "${source_uuid}" == "${destination_uuid}" ]]; then
  echo "${bold}${red}Error: cannot tell source and destination data disks apart using filesystem UUIDs${normal}" >&2
  exit 1
fi

# Temporary worker virtual machine and clone directory may not exist (clean_up also runs before they are created)
clean_up() {
  COLIMA_HOME="${destination}" colima --profile "${colima_worker_profile}" stop > /dev/null 2>&1 || true
  COLIMA_HOME="${destination}" colima --profile "${colima_worker_profile}" delete --force > /dev/null 2>&1 || true
  rm -f "${source_symlink}" "${destination_symlink}" "${clone_directory}/datadisk" "${clone_directory}/in_use_by"
  rmdir "${clone_directory}" 2> /dev/null || true
  if grep --no-messages --quiet "${colima_worker_profile}" "${destination}/_lima/_disks/colima-${colima_profile}/in_use_by"; then
    rm -f "${destination}/_lima/_disks/colima-${colima_profile}/in_use_by"
  fi
}

trap clean_up EXIT

printf "${bold}Creating copy-on-write clone of source data disk…${normal}\n"

clean_up

mkdir -p "${clone_directory}"

cp -c "${source_datadisk}" "${clone_directory}/datadisk"

ln -s "${clone_directory}" "${source_symlink}"

ln -s "${destination}/_lima/_disks/colima-${colima_profile}" "${destination_symlink}"

printf "${bold}Starting temporary worker virtual machine…${normal}\n"

COLIMA_HOME="${destination}" colima --profile "${colima_worker_profile}" start \
  --activate=false \
  --cpu 2 \
  --disk 10 \
  --memory 2 \
  --mount none \
  --vm-type vz

COLIMA_HOME="${destination}" colima --profile "${colima_worker_profile}" stop

# bitcoin-node-dataset-source is symlink to source data disk clone and bitcoin-node-dataset-destination is symlink to destination data disk (colima-bitcoin-node, name assigned by Colima)
if ! LIMA_HOME="${destination}/_lima" limactl --log-level error edit "colima-${colima_worker_profile}" --tty=false --set '.additionalDisks = [{"name": "bitcoin-node-dataset-source", "format": false}, {"name": "bitcoin-node-dataset-destination", "format": false}]'; then
  echo "${bold}${red}Error: cannot attach data disks to temporary worker virtual machine${normal}" >&2
  exit 1
fi

if ! LIMA_HOME="${destination}/_lima" limactl --log-level error start "colima-${colima_worker_profile}"; then
  echo "${bold}${red}Error: cannot start temporary worker virtual machine${normal}" >&2
  exit 1
fi

printf "${bold}Installing rsync…${normal}\n"

# rsync is installed in image beforehand so container that has access to data disks runs offline
if ! DOCKER_HOST="${worker_docker_host}" docker build --quiet --tag "${clone_image}" - > /dev/null << EOF
FROM debian:trixie-slim
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install --yes rsync
EOF
then
  echo "${bold}${red}Error: cannot install rsync${normal}" >&2
  exit 1
fi

# Temporary worker virtual machine is deleted whether cloning succeeds or not, so status is kept for later
status=0

DOCKER_HOST="${worker_docker_host}" docker run --env TERM --interactive --network none --privileged --rm \
  --volume /dev:/dev \
  "${clone_image}" \
  bash -s "${project_name}" "${force}" "${source_uuid}" "${destination_uuid}" < "${project_directory}/utilities/clone-guest.sh" || status=$?

printf "${bold}Deleting temporary worker virtual machine…${normal}\n"

COLIMA_HOME="${destination}" colima --profile "${colima_worker_profile}" stop

COLIMA_HOME="${destination}" colima --profile "${colima_worker_profile}" delete --force

if [[ "${status}" != "0" ]]; then
  echo "${bold}${red}Error: cloning failed, please run clone.sh again to resume${normal}" >&2
  exit 1
fi

printf "${bold}Cloned dataset to %s${normal}\n" "${destination}"
