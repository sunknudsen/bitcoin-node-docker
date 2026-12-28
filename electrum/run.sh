#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

show_help() {
  cat << EOF
Usage: run.sh [options]

Start Electrum without wallet persistence using RAM disk.

Options:
  -h, --help    Show this help message

Description:
  This script starts Electrum without wallet persistence by:
  1. Making sure /Volumes/tmp is not taken
  2. Creating 100MB RAM disk
  3. Partitioning RAM disk using APFS file system
  4. Making sure RAM disk is mounted at /Volumes/tmp
  5. Starting Electrum using --oneserver to only connect to local
     Bitcoin node
  6. Storing wallet on RAM disk (/Volumes/tmp/holding)
  7. Ejecting RAM disk when Electrum exits or script is interrupted
EOF
}

while [[ $# -gt 0 ]]; do
  case "${1}" in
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

ram_disk_name=tmp
ram_disk_path="/Volumes/${ram_disk_name}"

# Make sure path RAM disk is mounted at is not taken (macOS would otherwise mount RAM disk at path that ends with
# number and wallet would be stored at taken path, which may persist)
if [[ -e "${ram_disk_path}" ]]; then
  echo "${bold}${red}Error: ${ram_disk_path} already exists${normal}" >&2
  exit 1
fi

disk=$(hdiutil attach -nomount ram://204800 | awk '{ print $1 }' || true)

if [[ -z "${disk}" ]]; then
  echo "${bold}${red}Error: cannot create RAM disk${normal}" >&2
  exit 1
fi

# Eject RAM disk (which holds wallet) whenever script exits, including when Electrum fails or script is interrupted
trap 'diskutil eject "${disk}"' EXIT
trap 'exit 1' HUP INT TERM

diskutil partitionDisk "${disk}" 1 GPT APFS "${ram_disk_name}" R

# Make sure RAM disk is mounted at that exact path before storing wallet on it
if ! grep --fixed-strings --quiet "on ${ram_disk_path} (" <<< "$(mount)"; then
  echo "${bold}${red}Error: RAM disk is not mounted at ${ram_disk_path}${normal}" >&2
  exit 1
fi

/Applications/Electrum.app/Contents/MacOS/run_electrum \
  --oneserver \
  --server 127.0.0.1:50001:t \
  --wallet "${ram_disk_path}/holding"
