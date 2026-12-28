#!/bin/bash

# Runs inside container that runs offline on temporary virtual machine (see clone.sh), which mounts directories
# copied from source at /mnt/source (read-only) and Docker volumes of destination at /mnt/destination

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

set -o errexit
set -o pipefail

force="${1}"

source_bitcoind=/mnt/source/bitcoind
source_electrs=/mnt/source/electrs
destination_bitcoind=/mnt/destination/bitcoind
destination_electrs=/mnt/destination/electrs

# Make sure directories are mounted (rsync would otherwise copy from or to file system of container)
for directory in "${source_bitcoind}/blocks" "${source_bitcoind}/chainstate" "${source_bitcoind}/indexes" "${source_electrs}" "${destination_bitcoind}" "${destination_electrs}"; do
  if ! grep --quiet " ${directory} " /proc/mounts; then
    echo "${bold}${red}Error: ${directory} is not mounted${normal}" >&2
    exit 1
  fi
done

source_height=$(find "${source_bitcoind}/blocks" -maxdepth 1 -name "blk*.dat" -printf "%f\n" 2> /dev/null | sort | tail --lines 1 | tr --complement --delete "0-9" || true)
destination_height=$(find "${destination_bitcoind}/blocks" -maxdepth 1 -name "blk*.dat" -printf "%f\n" 2> /dev/null | sort | tail --lines 1 | tr --complement --delete "0-9" || true)

# Statuses used when cloning is refused (clone.sh says why once temporary virtual machine is deleted)
source_blocks_missing=64
destination_ahead=65

# Datasets cannot be compared when destination has blocks while blocks of source cannot be found, so cloning is
# refused (new destination has no blocks, in which case there is nothing to protect)
if [[ "${force}" != "true" && -z "${source_height}" && -n "${destination_height}" ]]; then
  exit "${source_blocks_missing}"
fi

if [[ "${force}" != "true" && -n "${source_height}" && -n "${destination_height}" ]] && (( 10#${destination_height} > 10#${source_height} )); then
  exit "${destination_ahead}"
fi

# Print size of given directories in GB
size() {
  du --bytes --summarize --total "${@}" | awk 'END { printf "%.0f\n", $1 / 1000000000 }'
}

# Each copy shows its own progress, so each is announced along with its size
printf "${bold}Cloning Bitcoin Core dataset (about %sGB)…${normal}\n" "$(size "${source_bitcoind}/blocks" "${source_bitcoind}/chainstate" "${source_bitcoind}/indexes")"

rsync --archive --delete --info=progress2 \
  "${source_bitcoind}/blocks" \
  "${source_bitcoind}/chainstate" \
  "${source_bitcoind}/indexes" \
  "${destination_bitcoind}"

printf "${bold}Cloning Electrs index (about %sGB)…${normal}\n" "$(size "${source_electrs}")"

rsync --archive --delete --info=progress2 \
  "${source_electrs}/" \
  "${destination_electrs}"

# Docker volumes of destination are created by Docker (owned by root), so owner of source is applied to them
# (dataset is cloned as is, including owner of files)
chown --reference="${source_bitcoind}/blocks" "${destination_bitcoind}"
chown --reference="${source_electrs}" "${destination_electrs}"

printf "${bold}Cloned dataset${normal}\n"
