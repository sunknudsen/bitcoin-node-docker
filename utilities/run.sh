#!/bin/bash

set -o errexit
set -o pipefail

default_volume="/Volumes/Docker"
default_profile="bitcoin-core-over-tor"
volume="$default_volume"
profile="$default_profile"

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)

version=$(cat "${project_directory}/VERSION")

show_help() {
  cat << EOF
Usage: run.sh [options]

Run Bitcoin node using Colima and Docker Compose.

Options:
  -p, --profile <profile>   Docker Compose profile to use
                            (default: $default_profile)
  -v, --volume <volume>     Volume to use for COLIMA_HOME
                            (default: $default_volume)
  -h, --help                Show this help message
      --version             Show version

Description:
  This script starts a Bitcoin node by:
  1. Checking if specified volume is mounted
  2. Provisioning Colima firewall rules based on specified profile
     (aborts if rules are missing from colima.yaml)
  3. Starting Colima using bitcoin-node profile
  4. Making sure firewall rules are enforced by virtual machine
  5. Running Docker Compose using specified profile
  6. Stopping Colima and ejecting volume when done

  Docker Compose profiles:
  - bitcoin-core-over-mullvad: Bitcoin Core over Mullvad VPN
  - bitcoin-core-over-tor: Bitcoin Core over Tor network
  - bitcoin-core-over-tor-outbound-only: Bitcoin Core over Tor network
    (outbound-only)
EOF
}

while [[ $# -gt 0 ]]; do
  case "${1}" in
    -p|--profile)
      if [[ -n "${2}" && ! "${2}" =~ ^- ]]; then
        profile="${2}"
        shift
      else
        echo "Error: --profile requires a value" >&2
        exit 1
      fi
      shift
      ;;
    -v|--volume)
      if [[ -n "${2}" && ! "${2}" =~ ^- ]]; then
        volume="${2}"
        shift
      else
        echo "Error: --volume requires value" >&2
        exit 1
      fi
      shift
      ;;
    -h|--help)
      show_help
      exit 0
      ;;
    --version)
      echo "bitcoin-node-docker version ${version}"
      exit 0
      ;;
    -*)
      echo "Error: Unknown option: ${1}" >&2
      exit 1
      ;;
    *)
      echo "Error: Unexpected argument: ${1}" >&2
      exit 1
      ;;
  esac
done

export COLIMA_HOME="${volume}"
export DOCKER_HOST="unix://${COLIMA_HOME}/bitcoin-node/docker.sock"

if ! grep -q "on ${COLIMA_HOME}" <<< "$(mount)"; then
  echo "Error: Please connect ${COLIMA_HOME}" >&2
  exit 1
fi

minimum_colima_version=0.10.0
colima_version=$(colima version 2> /dev/null | head -n 1 | grep --extended-regexp --only-matching '[0-9]+\.[0-9]+\.[0-9]+' || true)

if [[ "$(printf '%s\n' "${minimum_colima_version}" "${colima_version}" | sort --version-sort | head -n 1)" != "${minimum_colima_version}" ]]; then
  echo "Error: Colima ${minimum_colima_version} or later is required" >&2
  exit 1
fi

colima_config="${COLIMA_HOME}/bitcoin-node/colima.yaml"
firewall_rule_prefix="^[[:space:]]+nft add rule ip filter BITCOIN_NODE ip saddr 172\.18\.0\.3"

colima --profile bitcoin-node stop || true

if [[ "${profile}" == *"mullvad"* ]]; then
  sed -i '' 's/ip daddr 172\.18\.0\.2 tcp dport {9050,9051}/ip daddr 10.64.0.1 tcp dport 1080/' "${colima_config}"
  firewall_destination="ip daddr 10\.64\.0\.1 tcp dport 1080"
elif [[ "${profile}" == *"tor"* ]]; then
  sed -i '' 's/ip daddr 10\.64\.0\.1 tcp dport 1080/ip daddr 172.18.0.2 tcp dport {9050,9051}/' "${colima_config}"
  firewall_destination="ip daddr 172\.18\.0\.2 tcp dport \{9050,9051\}"
else
  echo "Error: Cannot provision firewall rules for ${profile} profile" >&2
  exit 1
fi

if ! grep -qE "${firewall_rule_prefix} ${firewall_destination} counter accept" "${colima_config}" || ! grep -qE "${firewall_rule_prefix} counter drop" "${colima_config}"; then
  echo "Error: Cannot find firewall rules in ${colima_config} (see colima.yaml.sample)" >&2
  exit 1
fi

eject_volume=false

cleanup() {
  trap '' INT TERM
  colima --profile bitcoin-node stop
  if [[ "${eject_volume}" == true ]]; then
    diskutil eject "${COLIMA_HOME}"
  fi
}
trap cleanup EXIT

colima --profile bitcoin-node start

firewall=$(colima --profile bitcoin-node ssh -- sudo nft list table ip filter 2> /dev/null || true)

if ! grep -q "jump BITCOIN_NODE" <<< "${firewall}" || ! grep -qE "ip saddr 172\.18\.0\.3 .*drop" <<< "${firewall}"; then
  echo "Error: Firewall rules are not enforced by virtual machine" >&2
  exit 1
fi

eject_volume=true

# Wait for Compose to stop services before cleaning up (SIGINT stops services gracefully and subsequent SIGTERM kills them)
trap : INT TERM

# Compose exits with non-zero status when stopped using Ctrl+C (cleanup stops Colima and ejects volume either way)
docker compose \
  --profile "${profile}" \
  --project-directory "${project_directory}" \
  up \
  --menu=false || true
