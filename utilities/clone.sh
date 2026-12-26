#!/bin/bash

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

default_source="/Volumes/Docker"
source="${default_source}"
destination=""
force="false"

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)
project_name=$(basename "${project_directory}" | tr "[:upper:]" "[:lower:]")

show_help() {
  cat << EOF
Usage: clone.sh [options]

Clone dataset to destination volume.

Options:
  -s, --source <source>             Volume to use as source
                                    (default: $default_source)
  -d, --destination <destination>   Volume to use as destination
  -f, --force                       Clone even if destination dataset
                                    is ahead of source dataset
  -h, --help                        Show this help message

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
  6. Making sure destination dataset is not ahead of source dataset
     (protects against reversing --source and --destination)
  7. Copying blocks, chainstate and indexes from bitcoind volume and
     everything from electrs volume using rsync (interrupted cloning
     can be resumed by running clone.sh again)
  8. Deleting temporary worker virtual machine and source data disk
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
    -s|--source)
      if [[ -n "${2}" && ! "${2}" =~ ^- ]]; then
        source="${2}"
        shift
      else
        echo "Error: --source requires a value" >&2
        exit 1
      fi
      shift
      ;;
    -d|--destination)
      if [[ -n "${2}" && ! "${2}" =~ ^- ]]; then
        destination="${2}"
        shift
      else
        echo "Error: --destination requires a value" >&2
        exit 1
      fi
      shift
      ;;
    -f|--force)
      force="true"
      shift
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    -*)
      echo "Error: unknown option: ${1}" >&2
      exit 1
      ;;
    *)
      echo "Error: unexpected argument: ${1}" >&2
      exit 1
      ;;
  esac
done

if [[ -z "${destination}" ]]; then
  echo "Error: --destination requires a value" >&2
  exit 1
fi

if [[ "${destination}" == "${source}" ]]; then
  echo "Error: --source cannot match --destination" >&2
  exit 1
fi

if ! command -v limactl > /dev/null; then
  echo "Error: cannot find limactl" >&2
  exit 1
fi

minimum_colima_version=0.10.0
colima_version=$(colima version 2> /dev/null | head -n 1 | grep --extended-regexp --only-matching '[0-9]+\.[0-9]+\.[0-9]+' || true)

if [[ "$(printf '%s\n' "${minimum_colima_version}" "${colima_version}" | sort --version-sort | head -n 1)" != "${minimum_colima_version}" ]]; then
  echo "Error: Colima ${minimum_colima_version} or later is required" >&2
  exit 1
fi

export COLIMA_HOME="${source}"

if ! mount | grep "on ${COLIMA_HOME} (" | grep --quiet "apfs"; then
  echo "Error: please connect ${COLIMA_HOME} (must be APFS volume)" >&2
  exit 1
fi

if ! mount | grep --quiet "on ${destination} ("; then
  echo "Error: please connect ${destination}" >&2
  exit 1
fi

if colima list --json 2> /dev/null | grep --quiet '"status":"Running"'; then
  echo "Error: please stop Bitcoin node" >&2
  exit 1
fi

source_datadisk="${source}/_lima/_disks/colima-bitcoin-node/datadisk"
destination_datadisk="${destination}/_lima/_disks/colima-bitcoin-node/datadisk"
clone_directory="${source}/bitcoin-node-dataset-source"
source_symlink="${destination}/_lima/_disks/bitcoin-node-dataset-source"
destination_symlink="${destination}/_lima/_disks/bitcoin-node-dataset-destination"

if [[ ! -f "${source_datadisk}" ]]; then
  echo "Error: cannot find ${source_datadisk}" >&2
  exit 1
fi

destination_docker_host="unix://${destination}/bitcoin-node/docker.sock"
worker_docker_host="unix://${destination}/bitcoin-node-worker/docker.sock"

if [[ ! -f "${destination}/bitcoin-node/colima.yaml" ]]; then
  mkdir -p "${destination}/bitcoin-node"
  cp "${project_directory}/colima.yaml.sample" "${destination}/bitcoin-node/colima.yaml"
fi

printf "${bold}Provisioning destination virtual machine…${normal}\n"

COLIMA_HOME="${destination}" colima --profile bitcoin-node start

if [[ -n "$(DOCKER_HOST="${destination_docker_host}" docker ps --filter volume="${project_name}_bitcoind" --quiet)" || -n "$(DOCKER_HOST="${destination_docker_host}" docker ps --filter volume="${project_name}_electrs" --quiet)" ]]; then
  echo "Error: please stop Bitcoin node on destination" >&2
  exit 1
fi

for name in bitcoind electrs; do
  DOCKER_HOST="${destination_docker_host}" docker volume create \
    --label "com.docker.compose.project=${project_name}" \
    --label "com.docker.compose.volume=${name}" \
    "${project_name}_${name}" > /dev/null
done

COLIMA_HOME="${destination}" colima --profile bitcoin-node stop

if [[ ! -f "${destination_datadisk}" ]]; then
  echo "Error: cannot find ${destination_datadisk}" >&2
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
  echo "Error: cannot find ext4 filesystem on ${source_datadisk}" >&2
  exit 1
fi

if ! destination_uuid=$(datadisk_uuid "${destination_datadisk}"); then
  echo "Error: cannot find ext4 filesystem on ${destination_datadisk}" >&2
  exit 1
fi

if [[ -z "${source_uuid}" || -z "${destination_uuid}" || "${source_uuid}" == "${destination_uuid}" ]]; then
  echo "Error: cannot tell source and destination data disks apart using filesystem UUIDs" >&2
  exit 1
fi

clean_up() {
  COLIMA_HOME="${destination}" colima --profile bitcoin-node-worker stop > /dev/null 2>&1
  COLIMA_HOME="${destination}" colima --profile bitcoin-node-worker delete --force > /dev/null 2>&1
  rm -f "${source_symlink}" "${destination_symlink}" "${clone_directory}/datadisk" "${clone_directory}/in_use_by"
  rmdir "${clone_directory}" 2> /dev/null
  if grep --no-messages --quiet "bitcoin-node-worker" "${destination}/_lima/_disks/colima-bitcoin-node/in_use_by"; then
    rm -f "${destination}/_lima/_disks/colima-bitcoin-node/in_use_by"
  fi
}

trap clean_up EXIT

printf "${bold}Creating copy-on-write clone of source data disk…${normal}\n"

clean_up

mkdir -p "${clone_directory}"

cp -c "${source_datadisk}" "${clone_directory}/datadisk"

ln -s "${clone_directory}" "${source_symlink}"

ln -s "${destination}/_lima/_disks/colima-bitcoin-node" "${destination_symlink}"

printf "${bold}Starting temporary worker virtual machine…${normal}\n"

COLIMA_HOME="${destination}" colima --profile bitcoin-node-worker start \
  --cpu 2 \
  --disk 10 \
  --memory 2 \
  --mount none \
  --vm-type vz

COLIMA_HOME="${destination}" colima --profile bitcoin-node-worker stop

# bitcoin-node-dataset-source is symlink to source data disk clone and bitcoin-node-dataset-destination is symlink to destination data disk (colima-bitcoin-node, name assigned by Colima)
if ! LIMA_HOME="${destination}/_lima" limactl --log-level error edit colima-bitcoin-node-worker --tty=false --set '.additionalDisks = [{"name": "bitcoin-node-dataset-source", "format": false}, {"name": "bitcoin-node-dataset-destination", "format": false}]'; then
  echo "Error: cannot attach data disks to temporary worker virtual machine" >&2
  exit 1
fi

if ! LIMA_HOME="${destination}/_lima" limactl --log-level error start colima-bitcoin-node-worker; then
  echo "Error: cannot start temporary worker virtual machine" >&2
  exit 1
fi

DOCKER_HOST="${worker_docker_host}" docker image pull debian:bookworm-slim > /dev/null

DOCKER_HOST="${worker_docker_host}" docker run --env TERM --interactive --privileged --rm \
  --volume /dev:/dev \
  debian:bookworm-slim \
  bash -s "${project_name}" "${force}" "${source_uuid}" "${destination_uuid}" < "${project_directory}/utilities/clone-guest.sh"

status=$?

printf "${bold}Deleting temporary worker virtual machine…${normal}\n"

COLIMA_HOME="${destination}" colima --profile bitcoin-node-worker stop

COLIMA_HOME="${destination}" colima --profile bitcoin-node-worker delete --force

if [[ "${status}" != "0" ]]; then
  echo "Error: cloning failed, please run clone.sh again to resume" >&2
  exit 1
fi

printf "${bold}Cloned dataset to %s${normal}\n" "${destination}"
