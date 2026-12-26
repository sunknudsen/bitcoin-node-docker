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
     (aborts if rules are missing from colima.yaml or if bind mounts
     are not disabled in colima.yaml)
  3. Starting Colima using bitcoin-node profile
  4. Making sure firewall rules are enforced by virtual machine
  5. Making sure inter-container communication is disabled by Docker
     on private network and containers use fixed addresses
  6. Running Docker Compose using specified profile
  7. Stopping Colima and ejecting volume when done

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
        echo "Error: --volume requires a value" >&2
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
      echo "Error: unknown option: ${1}" >&2
      exit 1
      ;;
    *)
      echo "Error: unexpected argument: ${1}" >&2
      exit 1
      ;;
  esac
done

export COLIMA_HOME="${volume}"
export DOCKER_HOST="unix://${COLIMA_HOME}/bitcoin-node/docker.sock"

if ! grep --quiet "on ${COLIMA_HOME}" <<< "$(mount)"; then
  echo "Error: please connect ${COLIMA_HOME}" >&2
  exit 1
fi

minimum_colima_version=0.10.0
colima_version=$(colima version 2> /dev/null | head -n 1 | grep --extended-regexp --only-matching '[0-9]+\.[0-9]+\.[0-9]+' || true)

if [[ "$(printf '%s\n' "${minimum_colima_version}" "${colima_version}" | sort --version-sort | head -n 1)" != "${minimum_colima_version}" ]]; then
  echo "Error: Colima ${minimum_colima_version} or later is required" >&2
  exit 1
fi

colima_config="${COLIMA_HOME}/bitcoin-node/colima.yaml"
firewall_chain=BITCOIN_NODE
firewall_build_chain=BITCOIN_NODE_BUILD
firewall_counter="counter packets [0-9]+ bytes [0-9]+"
firewall_ranges="10\.0\.0\.0/8, 100\.64\.0\.0/10, 169\.254\.0\.0/16, 172\.16\.0\.0/12, 192\.168\.0\.0/16"

if [[ ! -f "${colima_config}" ]]; then
  echo "Error: cannot find ${colima_config} (see colima.yaml.sample)" >&2
  exit 1
fi

colima --profile bitcoin-node stop || true

# firewall_destination matches rule in colima.yaml and firewall_enforced_destination matches rule as listed by nft
if [[ "${profile}" == *"mullvad"* ]]; then
  sed -i '' 's/ip daddr 172\.18\.0\.2 tcp dport {9050,9051}/ip daddr 10.64.0.1 tcp dport 1080/' "${colima_config}"
  firewall_destination="ip daddr 10\.64\.0\.1 tcp dport 1080"
  firewall_enforced_destination="ip daddr 10\.64\.0\.1 tcp dport 1080"
elif [[ "${profile}" == *"tor"* ]]; then
  sed -i '' 's/ip daddr 10\.64\.0\.1 tcp dport 1080/ip daddr 172.18.0.2 tcp dport {9050,9051}/' "${colima_config}"
  firewall_destination="ip daddr 172\.18\.0\.2 tcp dport \{9050,9051\}"
  firewall_enforced_destination="ip daddr 172\.18\.0\.2 tcp dport (\{ 9050, 9051 \}|9050-9051)"
else
  echo "Error: cannot provision firewall rules for ${profile} profile" >&2
  exit 1
fi

# Traffic between containers attached to same network is bridged (not routed) by virtual machine, so firewall rules
# only apply to it when br_netfilter is loaded and bridge-nf-call-iptables and bridge-nf-call-ip6tables are enabled
firewall_config_rules=(
  "modprobe br_netfilter"
  "sysctl --write net\.bridge\.bridge-nf-call-iptables=1"
  "sysctl --write net\.bridge\.bridge-nf-call-ip6tables=1"
  "nft insert rule ip filter DOCKER-USER ip saddr 172\.18\.0\.0/24 jump ${firewall_chain}"
  "nft add rule ip filter ${firewall_chain} ip saddr 172\.18\.0\.2 ip daddr 172\.18\.0\.3 tcp dport 8333 counter accept"
  "nft add rule ip filter ${firewall_chain} ip saddr 172\.18\.0\.3 ${firewall_destination} counter accept"
  "nft add rule ip filter ${firewall_chain} ip saddr 172\.18\.0\.4 ip daddr 172\.18\.0\.3 tcp dport \{8332,8333\} counter accept"
  "nft add rule ip filter ${firewall_chain} counter drop"
  "nft insert rule ip filter DOCKER-USER ip saddr 172\.19\.0\.0/24 ip daddr \{ ${firewall_ranges} \} counter drop"
  "nft insert rule ip filter DOCKER-USER iifname docker0 jump ${firewall_build_chain}"
  "nft add rule ip filter ${firewall_build_chain} ip daddr \{ ${firewall_ranges} \} counter drop"
  "nft insert rule ip6 filter DOCKER-USER jump ${firewall_chain}"
  "nft add rule ip6 filter ${firewall_chain} counter drop"
)

for firewall_config_rule in "${firewall_config_rules[@]}"; do
  if ! grep --extended-regexp --quiet "^[[:space:]]+${firewall_config_rule}$" "${colima_config}"; then
    echo "Error: cannot find firewall rules in ${colima_config} (update Colima config using utilities/update-colima-config.sh)" >&2
    exit 1
  fi
done

# Make sure bind mounts are disabled in colima.yaml (null disables bind mounts while [] mounts home directory as
# writable) so nothing is shared with virtual machine
if ! grep --extended-regexp --quiet "^mounts: null$" "${colima_config}"; then
  echo "Error: cannot find mounts: null in ${colima_config} (update Colima config using utilities/update-colima-config.sh)" >&2
  exit 1
fi

# Print rules of given chain from nft list table output
chain_rules() {
  awk -v chain="${1}" '$1 == "chain" && $2 == chain { found = 1; next } found && $1 == "}" { exit } found { print }'
}

firewall_enforced() {
  local bridge ipv4 ipv4_build_chain ipv4_chain ipv4_docker_user ipv6 ipv6_chain ipv6_docker_user
  bridge=$(colima --profile bitcoin-node ssh -- sysctl --values net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables 2> /dev/null | tr -d "\r" || true)
  ipv4=$(colima --profile bitcoin-node ssh -- sudo nft list table ip filter 2> /dev/null || true)
  ipv6=$(colima --profile bitcoin-node ssh -- sudo nft list table ip6 filter 2> /dev/null || true)
  ipv4_build_chain=$(chain_rules "${firewall_build_chain}" <<< "${ipv4}")
  ipv4_chain=$(chain_rules "${firewall_chain}" <<< "${ipv4}")
  ipv4_docker_user=$(chain_rules DOCKER-USER <<< "${ipv4}")
  ipv6_chain=$(chain_rules "${firewall_chain}" <<< "${ipv6}")
  ipv6_docker_user=$(chain_rules DOCKER-USER <<< "${ipv6}")
  [[ "${bridge}" == $'1\n1' ]] &&
    grep --extended-regexp --quiet "^[[:space:]]*ip saddr 172\.18\.0\.0/24 jump ${firewall_chain}$" <<< "${ipv4_docker_user}" &&
    grep --extended-regexp --quiet "^[[:space:]]*ip saddr 172\.18\.0\.2 ip daddr 172\.18\.0\.3 tcp dport 8333 ${firewall_counter} accept$" <<< "${ipv4_chain}" &&
    grep --extended-regexp --quiet "^[[:space:]]*ip saddr 172\.18\.0\.3 ${firewall_enforced_destination} ${firewall_counter} accept$" <<< "${ipv4_chain}" &&
    grep --extended-regexp --quiet "^[[:space:]]*ip saddr 172\.18\.0\.4 ip daddr 172\.18\.0\.3 tcp dport (\{ 8332, 8333 \}|8332-8333) ${firewall_counter} accept$" <<< "${ipv4_chain}" &&
    grep --extended-regexp --quiet "^[[:space:]]*${firewall_counter} drop$" <<< "${ipv4_chain}" &&
    grep --extended-regexp --quiet "^[[:space:]]*ip saddr 172\.19\.0\.0/24 ip daddr \{ ${firewall_ranges} \} ${firewall_counter} drop$" <<< "${ipv4_docker_user}" &&
    grep --extended-regexp --quiet "^[[:space:]]*iifname \"?docker0\"? jump ${firewall_build_chain}$" <<< "${ipv4_docker_user}" &&
    grep --extended-regexp --quiet "^[[:space:]]*ip daddr \{ ${firewall_ranges} \} ${firewall_counter} drop$" <<< "${ipv4_build_chain}" &&
    grep --extended-regexp --quiet "^[[:space:]]*jump ${firewall_chain}$" <<< "${ipv6_docker_user}" &&
    grep --extended-regexp --quiet "^[[:space:]]*${firewall_counter} drop$" <<< "${ipv6_chain}"
}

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

if ! firewall_enforced; then
  echo "Error: firewall rules are not enforced by virtual machine" >&2
  exit 1
fi

eject_volume=true

# Create networks and containers without starting them so private network can be checked before services run
docker compose \
  --profile "${profile}" \
  --project-directory "${project_directory}" \
  up \
  --no-start

# Make sure communication between containers is disabled by Docker on private network (failsafe which drops
# traffic between containers that firewall rules do not accept, should firewall rules be missing)
private_network=$(docker network ls --filter label=com.docker.compose.network=private --format '{{.Name}}' 2> /dev/null || true)
if [[ "$(docker network inspect "${private_network:-missing}" --format '{{index .Options "com.docker.network.bridge.enable_icc"}}' 2> /dev/null || true)" != false ]]; then
  echo "Error: inter-container communication is not disabled by Docker on private network (see upgrade section of README)" >&2
  exit 1
fi

# Make sure container is configured to use given address on private network (firewall rules match addresses and
# container attached without its fixed address is assigned first available address, which may be address of
# another container)
check_container_address() {
  local address
  address=$(docker inspect "${1}" --format "{{with index .NetworkSettings.Networks \"${private_network}\"}}{{with .IPAMConfig}}{{.IPv4Address}}{{end}}{{end}}" 2> /dev/null || true)
  if [[ "${address}" != "${2}" ]]; then
    echo "Error: ${1} container is not configured to use ${2} (see upgrade section of README)" >&2
    exit 1
  fi
}

# Bitcoin Core container is named after profile (see docker-compose.yml)
if [[ "${profile}" == *"tor"* ]]; then
  check_container_address tor 172.18.0.2
fi
check_container_address "${profile}" 172.18.0.3
check_container_address electrs 172.18.0.4

# Wait for Compose to stop services before cleaning up (SIGINT stops services gracefully and subsequent SIGTERM kills them)
trap : INT TERM

# Compose exits with non-zero status when stopped using Ctrl+C (cleanup stops Colima and ejects volume either way)
docker compose \
  --profile "${profile}" \
  --project-directory "${project_directory}" \
  up \
  --menu=false || true
