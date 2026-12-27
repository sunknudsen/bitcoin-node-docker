#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

show_help() {
  cat << EOF
Usage: update-dotenv.sh [options]

Update .env with latest version of Bitcoin Core, Electrs and Tor.

Options:
  -h, --help    Show this help message

Description:
  This script fetches latest version of:
  - Bitcoin Core using GitHub releases
  - Electrs using GitHub releases
  - Tor using package repository

  It asks for user confirmation before updating .env when updates are
  available.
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

github_version() {
  curl --fail --location --proto '=https' --show-error --silent "https://api.github.com/repos/${1}/releases/latest" \
    | grep '"tag_name":' | sed -E 's/.*"tag_name": *"v?([^"]+)".*/\1/'
}

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)

env_file="${project_directory}/.env"

if [[ ! -f "${env_file}" ]]; then
  echo "${bold}${red}Error: cannot find ${env_file} (see .env.sample)${normal}" >&2
  exit 1
fi

annotation() {
  current=$(grep "^${1}=" "${env_file}" | cut -d "=" -f 2 || true)
  if [[ -z "${2}" ]]; then
    printf " (could not fetch)"
  elif [[ "${2}" == "${current}" ]]; then
    printf " (up to date)"
  fi
}

update_version() {
  if [[ -n "${3}" ]]; then
    return 0
  fi
  printf "${bold}Update ${1} to %s (y or n)?${normal} " "${2}"
  read -r answer || answer=""
  if [[ "${answer}" == "y" ]]; then
    # .env may be symlink, which sed cannot edit in place, so updated content is written through it
    if ! updated=$(sed "s/^${1}=.*/${1}=${2}/" "${env_file}") || ! printf "%s\n" "${updated}" > "${env_file}"; then
      echo "${bold}${red}Error: cannot update ${1} in ${env_file}${normal}" >&2
      exit 1
    fi
  fi
}

# Versions that cannot be fetched are left empty and shown as such (awk stops reading once version is found, which
# makes curl fail)
bitcoin_core_version=$(github_version bitcoin/bitcoin || true)
electrs_version=$(github_version romanz/electrs || true)
tor_version=$(curl --fail --location --proto '=https' --show-error --silent https://deb.torproject.org/torproject.org/dists/bookworm/main/binary-arm64/Packages \
  | awk '/^Package: tor$/ { getline; if ($1 == "Version:") { sub(/-.*/, "", $2); print $2; exit } }' || true)

bitcoin_core_annotation=$(annotation BITCOIN_CORE_VERSION "${bitcoin_core_version}")
electrs_annotation=$(annotation ELECTRS_VERSION "${electrs_version}")
tor_annotation=$(annotation TOR_VERSION "${tor_version}")

printf "${bold}Latest versions${normal}:\n"
printf "BITCOIN_CORE_VERSION=%s%s\n" "${bitcoin_core_version}" "${bitcoin_core_annotation}"
printf "ELECTRS_VERSION=%s%s\n" "${electrs_version}" "${electrs_annotation}"
printf "TOR_VERSION=%s%s\n\n" "${tor_version}" "${tor_annotation}"

update_version BITCOIN_CORE_VERSION "${bitcoin_core_version}" "${bitcoin_core_annotation}"
update_version ELECTRS_VERSION "${electrs_version}" "${electrs_annotation}"
update_version TOR_VERSION "${tor_version}" "${tor_annotation}"

printf "\nDone\n"
