#!/bin/bash

# Runs inside privileged container that runs offline on temporary worker virtual machine (see clone.sh)

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

set -o errexit
set -o pipefail

project_name="${1}"
force="${2}"
source_uuid="${3}"
destination_uuid="${4}"

source_device=""
destination_device=""

for device in /dev/vd[b-z] /dev/vd[b-z][0-9]*; do
  if [[ ! -b "${device}" ]]; then
    continue
  fi
  uuid=$(blkid --match-tag UUID --output value "${device}" 2> /dev/null || true)
  if [[ "${uuid}" == "${source_uuid}" ]]; then
    source_device="${device}"
  elif [[ "${uuid}" == "${destination_uuid}" ]]; then
    destination_device="${device}"
  fi
done

if [[ -z "${source_device}" || -z "${destination_device}" ]]; then
  echo "${bold}${red}Error: cannot find source and destination data disks${normal}" >&2
  exit 1
fi

mkdir -p /mnt/source /mnt/destination

mount "${source_device}" /mnt/source

mount "${destination_device}" /mnt/destination

# Docker volumes are looked up at exact path (Colima stores /var/lib/docker in docker directory of data disk)
# instead of being searched for, so directory created by container in its volume cannot be mistaken for them
source_volumes=/mnt/source/docker/volumes
destination_volumes=/mnt/destination/docker/volumes

if [[ ! -d "${source_volumes}/${project_name}_bitcoind" ]]; then
  echo "${bold}${red}Error: cannot find source Docker volumes (make sure source virtual machine was stopped gracefully)${normal}" >&2
  exit 1
fi

if [[ ! -d "${destination_volumes}/${project_name}_bitcoind" ]]; then
  echo "${bold}${red}Error: cannot find destination Docker volumes (make sure destination virtual machine was stopped gracefully)${normal}" >&2
  exit 1
fi

source_height=$(find "${source_volumes}/${project_name}_bitcoind/_data/blocks" -maxdepth 1 -name "blk*.dat" -printf "%f\n" 2> /dev/null | sort | tail --lines 1 | tr --complement --delete "0-9" || true)
destination_height=$(find "${destination_volumes}/${project_name}_bitcoind/_data/blocks" -maxdepth 1 -name "blk*.dat" -printf "%f\n" 2> /dev/null | sort | tail --lines 1 | tr --complement --delete "0-9" || true)

# Datasets cannot be compared when destination has blocks while blocks of source cannot be found, so cloning is
# refused (new destination has no blocks, in which case there is nothing to protect)
if [[ "${force}" != "true" && -z "${source_height}" && -n "${destination_height}" ]]; then
  echo "${bold}${red}Error: cannot find blocks of source dataset while destination dataset has blocks (are --source and --destination reversed? use --force to override)${normal}" >&2
  exit 1
fi

if [[ "${force}" != "true" && -n "${source_height}" && -n "${destination_height}" ]] && (( 10#${destination_height} > 10#${source_height} )); then
  echo "${bold}${red}Error: destination dataset is ahead of source dataset (are --source and --destination reversed? use --force to override)${normal}" >&2
  exit 1
fi

total=$(du --bytes --summarize \
  "${source_volumes}/${project_name}_bitcoind/_data/blocks" \
  "${source_volumes}/${project_name}_bitcoind/_data/chainstate" \
  "${source_volumes}/${project_name}_bitcoind/_data/indexes" \
  "${source_volumes}/${project_name}_electrs/_data" \
  | awk '{ sum += $1 } END { printf "%.0f\n", sum }')

printf "${bold}Cloning about %sGB of dataset…${normal}\n" "$((total / 1000000000))"

rsync --archive --delete --info=progress2 \
  "${source_volumes}/${project_name}_bitcoind/_data/blocks" \
  "${source_volumes}/${project_name}_bitcoind/_data/chainstate" \
  "${source_volumes}/${project_name}_bitcoind/_data/indexes" \
  "${destination_volumes}/${project_name}_bitcoind/_data"

rsync --archive --delete --info=progress2 \
  "${source_volumes}/${project_name}_electrs/_data/" \
  "${destination_volumes}/${project_name}_electrs/_data"

# Docker volumes of destination are created by Docker (owned by root), so owner of source is applied to them
# (dataset is cloned as is, including owner of files)
for name in bitcoind electrs; do
  chown --reference="${source_volumes}/${project_name}_${name}/_data" "${destination_volumes}/${project_name}_${name}/_data"
done

umount /mnt/source /mnt/destination

printf "${bold}Cloned dataset${normal}\n"
