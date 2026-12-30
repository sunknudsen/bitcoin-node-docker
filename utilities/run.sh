#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)

version=$(cat "${project_directory}/VERSION")

colima_profile=bitcoin-node

default_profile=bitcoin-core-over-tor
default_volume=/Volumes/Docker
profile="${default_profile}"
volume="${default_volume}"

show_help() {
  cat << EOF
Usage: run.sh [options]

Run Bitcoin node using Colima and Docker Compose.

Options:
  --profile <profile>
                Docker Compose profile to use (defaults to
                ${default_profile})
  --volume <volume>
                Volume to use for COLIMA_HOME (defaults to
                ${default_volume})
  -h, --help    Show this help message
  --version     Show version

Description:
  This script starts a Bitcoin node by:
  1. Checking if specified volume is mounted and is APFS (Encrypted)
     volume
  2. Provisioning Colima firewall rules based on specified profile
     (aborts if virtual machine type is not vz, if bind mounts are
     not disabled or if rules are missing from colima.yaml)
  3. Starting Colima using bitcoin-node profile
  4. Making sure virtual machine uses Apple Virtualization framework,
     nothing is shared with it and firewall rules are enforced
  5. Making sure inter-container communication is disabled by Docker
     on private network and containers use fixed addresses
  6. Making sure images were built using same version as repo
  7. Running Docker Compose using specified profile
  8. Stopping Colima and ejecting volume when done

  Docker Compose profiles:
  - bitcoin-core-over-mullvad: Bitcoin Core over Mullvad VPN
  - bitcoin-core-over-tor: Bitcoin Core over Tor network
  - bitcoin-core-over-tor-outbound-only: Bitcoin Core over Tor network
    (outbound-only)
EOF
}

while [[ $# -gt 0 ]]; do
  case "${1}" in
    --profile)
      if [[ -z "${2:-}" || "${2}" == -* ]]; then
        echo "${bold}${red}Error: missing profile${normal}" >&2
        exit 1
      fi
      profile="${2}"
      shift 2
      ;;
    --volume)
      if [[ -z "${2:-}" || "${2}" == -* ]]; then
        echo "${bold}${red}Error: missing volume${normal}" >&2
        exit 1
      fi
      volume="${2}"
      shift 2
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
      echo "${bold}${red}Error: unknown option: ${1}${normal}" >&2
      exit 1
      ;;
    *)
      echo "${bold}${red}Error: unexpected argument: ${1}${normal}" >&2
      exit 1
      ;;
  esac
done

export COLIMA_HOME="${volume%/}"
export DOCKER_HOST="unix://${COLIMA_HOME}/${colima_profile}/docker.sock"

# Make sure Colima is recent enough (mounts: null requires Colima 0.10.0 or later), check also fails when colima
# cannot be found
minimum_colima_version=0.10.0
colima_version=$(colima version 2> /dev/null | head -n 1 | grep --extended-regexp --only-matching '[0-9]+\.[0-9]+\.[0-9]+' || true)

if [[ "$(printf '%s\n' "${minimum_colima_version}" "${colima_version}" | sort --version-sort | head -n 1)" != "${minimum_colima_version}" ]]; then
  echo "${bold}${red}Error: Colima ${minimum_colima_version} or later is required${normal}" >&2
  exit 1
fi

# Make sure volume is mounted at that exact path (when path is taken, for example by folder Colima created while
# volume was ejected, macOS mounts volume at path that ends with number)
if ! grep --fixed-strings --quiet "on ${COLIMA_HOME} (" <<< "$(mount)"; then
  echo "${bold}${red}Error: please connect ${COLIMA_HOME}${normal}" >&2
  exit 1
fi

# Make sure volume is APFS (Encrypted) volume, so what it holds (dataset, onion service key and Tor state) is
# protected once volume is ejected
volume_info=$(diskutil info "${COLIMA_HOME}" 2> /dev/null || true)
if ! grep --extended-regexp --quiet "File System Personality:.*APFS" <<< "${volume_info}" || ! grep --extended-regexp --quiet "FileVault:[[:space:]]+Yes" <<< "${volume_info}"; then
  echo "${bold}${red}Error: ${COLIMA_HOME} has to be APFS (Encrypted) volume${normal}" >&2
  exit 1
fi

colima_config="${COLIMA_HOME}/${colima_profile}/colima.yaml"
firewall_chain=BITCOIN_NODE
firewall_build_chain=BITCOIN_NODE_BUILD
firewall_counter="counter packets [0-9]+ bytes [0-9]+"
firewall_ranges="10\.0\.0\.0/8, 100\.64\.0\.0/10, 169\.254\.0\.0/16, 172\.16\.0\.0/12, 192\.168\.0\.0/16"

if [[ ! -f "${colima_config}" ]]; then
  echo "${bold}${red}Error: cannot find ${colima_config} (see colima.yaml.sample)${normal}" >&2
  exit 1
fi

# Make sure colima.yaml asks for Apple Virtualization framework, which security model relies on (type is set when
# virtual machine is created and cannot be changed afterwards)
if ! grep --extended-regexp --quiet "^vmType: vz$" "${colima_config}"; then
  echo "${bold}${red}Error: cannot find vmType: vz in ${colima_config} (update Colima config using utilities/update-colima-config.sh)${normal}" >&2
  exit 1
fi

# Make sure bind mounts are disabled in colima.yaml (null disables bind mounts while [] mounts home directory as
# writable) so nothing is shared with virtual machine
if ! grep --extended-regexp --quiet "^mounts: null$" "${colima_config}"; then
  echo "${bold}${red}Error: cannot find mounts: null in ${colima_config} (update Colima config using utilities/update-colima-config.sh)${normal}" >&2
  exit 1
fi

colima --profile "${colima_profile}" stop || true

# firewall_destination matches rule in colima.yaml and firewall_enforced_destination matches rule as listed by nft
if [[ "${profile}" == *"mullvad"* ]]; then
  sed -i '' 's/ip daddr 172\.18\.0\.2 tcp dport 9050/ip daddr 10.64.0.1 tcp dport 1080/' "${colima_config}"
  firewall_destination="ip daddr 10\.64\.0\.1 tcp dport 1080"
  firewall_enforced_destination="ip daddr 10\.64\.0\.1 tcp dport 1080"
elif [[ "${profile}" == *"tor"* ]]; then
  sed -i '' 's/ip daddr 10\.64\.0\.1 tcp dport 1080/ip daddr 172.18.0.2 tcp dport 9050/' "${colima_config}"
  firewall_destination="ip daddr 172\.18\.0\.2 tcp dport 9050"
  firewall_enforced_destination="ip daddr 172\.18\.0\.2 tcp dport 9050"
else
  echo "${bold}${red}Error: cannot provision firewall rules for ${profile} profile${normal}" >&2
  exit 1
fi

# Traffic between containers attached to same network is bridged (not routed) by virtual machine, so firewall rules
# only apply to it when br_netfilter is loaded and bridge-nf-call-iptables and bridge-nf-call-ip6tables are enabled
firewall_config_rules=(
  "modprobe br_netfilter"
  "sysctl --write net\.bridge\.bridge-nf-call-iptables=1"
  "sysctl --write net\.bridge\.bridge-nf-call-ip6tables=1"
  "nft insert rule ip filter DOCKER-USER ip saddr 172\.18\.0\.0/24 jump ${firewall_chain}"
  "nft add rule ip filter ${firewall_chain} ip saddr 172\.18\.0\.2 ip daddr 172\.18\.0\.3 tcp dport 8334 counter accept"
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
    echo "${bold}${red}Error: cannot find firewall rules in ${colima_config} (update Colima config using utilities/update-colima-config.sh)${normal}" >&2
    exit 1
  fi
done

# Print rules of given chain from nft list table output
chain_rules() {
  awk -v chain="${1}" '$1 == "chain" && $2 == chain { found = 1; next } found && $1 == "}" { exit } found { print }'
}

firewall_enforced() {
  local bridge ipv4 ipv4_build_chain ipv4_chain ipv4_docker_user ipv6 ipv6_chain ipv6_docker_user
  bridge=$(colima --profile "${colima_profile}" ssh -- sysctl --values net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables 2> /dev/null | tr -d "\r" || true)
  ipv4=$(colima --profile "${colima_profile}" ssh -- sudo nft list table ip filter 2> /dev/null || true)
  ipv6=$(colima --profile "${colima_profile}" ssh -- sudo nft list table ip6 filter 2> /dev/null || true)
  ipv4_build_chain=$(chain_rules "${firewall_build_chain}" <<< "${ipv4}")
  ipv4_chain=$(chain_rules "${firewall_chain}" <<< "${ipv4}")
  ipv4_docker_user=$(chain_rules DOCKER-USER <<< "${ipv4}")
  ipv6_chain=$(chain_rules "${firewall_chain}" <<< "${ipv6}")
  ipv6_docker_user=$(chain_rules DOCKER-USER <<< "${ipv6}")
  [[ "${bridge}" == $'1\n1' ]] &&
    grep --extended-regexp --quiet "^[[:space:]]*ip saddr 172\.18\.0\.0/24 jump ${firewall_chain}$" <<< "${ipv4_docker_user}" &&
    grep --extended-regexp --quiet "^[[:space:]]*ip saddr 172\.18\.0\.2 ip daddr 172\.18\.0\.3 tcp dport 8334 ${firewall_counter} accept$" <<< "${ipv4_chain}" &&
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
  # Volume is only ejected once Colima is stopped (virtual machine would otherwise still be using it), so failing to
  # stop Colima is reported instead of ending cleanup silently
  if ! colima --profile "${colima_profile}" stop; then
    echo "${bold}${red}Error: cannot stop Colima (${COLIMA_HOME} was not ejected)${normal}" >&2
    exit 1
  fi
  if [[ "${eject_volume}" == true ]]; then
    diskutil eject "${COLIMA_HOME}"
  fi
}
trap cleanup EXIT

colima --profile "${colima_profile}" start

# Make sure virtual machine uses Apple Virtualization framework (Colima keeps type of existing virtual machine when
# it differs from colima.yaml), check fails when status cannot be read
if ! grep --fixed-strings --quiet '"driver":"macOS Virtualization.Framework"' <<< "$(colima --profile "${colima_profile}" status --json 2> /dev/null)"; then
  echo "${bold}${red}Error: virtual machine does not use Apple Virtualization framework${normal}" >&2
  exit 1
fi

# Make sure nothing is shared with virtual machine (failsafe should bind mounts not be disabled by mounts: null),
# checked is printed last so check fails when virtual machine cannot be reached
shared=$(colima --profile "${colima_profile}" ssh -- sh -c "findmnt --noheadings --types 9p,fuse.sshfs,virtiofs; echo checked" 2> /dev/null | tr -d "\r" || true)
if [[ "${shared}" != checked ]]; then
  echo "${bold}${red}Error: bind mounts are not disabled in virtual machine${normal}" >&2
  exit 1
fi

if ! firewall_enforced; then
  echo "${bold}${red}Error: firewall rules are not enforced by virtual machine${normal}" >&2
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
  echo "${bold}${red}Error: inter-container communication is not disabled by Docker on private network (remove containers and networks using docker compose down)${normal}" >&2
  exit 1
fi

# Make sure container is configured to use given address on private network (firewall rules match addresses and
# container attached without its fixed address is assigned first available address, which may be address of
# another container)
check_container_address() {
  local address
  address=$(docker inspect "${1}" --format "{{with index .NetworkSettings.Networks \"${private_network}\"}}{{with .IPAMConfig}}{{.IPv4Address}}{{end}}{{end}}" 2> /dev/null || true)
  if [[ "${address}" != "${2}" ]]; then
    echo "${bold}${red}Error: ${1} container is not configured to use ${2} (remove containers and networks using docker compose down)${normal}" >&2
    exit 1
  fi
}

# Make sure image of given container was built using same version as repo (so changes made to images are not
# silently missing), version is read from container that was created but not started
check_container_version() {
  local container_version
  container_version=$(docker cp "${1}:/usr/share/bitcoin-node-docker/VERSION" - 2> /dev/null | tar --extract --file - --to-stdout 2> /dev/null || true)
  if [[ "${container_version}" != "${version}" ]]; then
    echo "${bold}${red}Error: image of ${1} container (version ${container_version:-unknown}) does not match repo version (${version}) (see upgrade section of README)${normal}" >&2
    exit 1
  fi
}

# Bitcoin Core container is named after profile (see docker-compose.yml)
if [[ "${profile}" == *"tor"* ]]; then
  check_container_address tor 172.18.0.2
  check_container_version tor
fi
check_container_address "${profile}" 172.18.0.3
check_container_version "${profile}"
check_container_address electrs 172.18.0.4
check_container_version electrs

# Wait for Compose to stop services before cleaning up (SIGINT stops services gracefully and subsequent SIGTERM kills them)
trap : INT TERM

# Compose exits with non-zero status when stopped using Ctrl+C (cleanup stops Colima and ejects volume either way)
docker compose \
  --profile "${profile}" \
  --project-directory "${project_directory}" \
  up \
  --menu=false || true
