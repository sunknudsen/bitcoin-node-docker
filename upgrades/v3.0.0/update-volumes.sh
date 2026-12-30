#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

colima_profile=bitcoin-node
container_user_id=1001
container_group_id=1001

default_volume=/Volumes/Docker
volume="${default_volume}"

show_help() {
  cat << EOF
Usage: update-volumes.sh [options]

Update Docker volumes for v3.0.0 (owner of files and files that are no
longer used).

Options:
  --volume <volume>
                Volume to use for COLIMA_HOME (defaults to
                ${default_volume})
  -h, --help    Show this help message

Description:
  This script updates Docker volumes by:
  1. Checking if specified volume is mounted
  2. Starting Colima using bitcoin-node profile
  3. Stopping containers (which Docker starts when virtual machine was
     not stopped gracefully)
  4. Changing owner of Docker volumes (blockchain dataset, Electrs
     index and Tor state) to user and group containers run as
     (${container_user_id}, containers ran as 1000 before v3.0.0)
  5. Removing files that are no longer used (previous onion service
     key, control cookie of Tor and log files of Electrs database)
  6. Stopping Colima when done

  Nothing else is changed, so running script again is harmless.
EOF
}

while [[ $# -gt 0 ]]; do
  case "${1}" in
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

# Make sure volume is mounted at that exact path (when path is taken, for example by folder Colima created while
# volume was ejected, macOS mounts volume at path that ends with number)
if ! grep --fixed-strings --quiet "on ${COLIMA_HOME} (" <<< "$(mount)"; then
  echo "${bold}${red}Error: please connect ${COLIMA_HOME}${normal}" >&2
  exit 1
fi

if colima --profile "${colima_profile}" status > /dev/null 2>&1; then
  echo "${bold}${red}Error: please stop Bitcoin node${normal}" >&2
  exit 1
fi

cleanup() {
  if ! colima --profile "${colima_profile}" stop; then
    echo "${bold}${red}Error: cannot stop Colima${normal}" >&2
    exit 1
  fi
}
trap cleanup EXIT

colima --profile "${colima_profile}" start

# Containers created using v2.2.0 are started by Docker when virtual machine was not stopped gracefully, so they are
# stopped before files they use are changed (docker stop waits for stop grace period of each container)
running_containers=$(docker ps --quiet)

if [[ -n "${running_containers}" ]]; then
  printf "${bold}Stopping containers…${normal}\n"
  docker stop ${running_containers} > /dev/null
fi

printf "${bold}Updating Docker volumes…${normal}\n"

docker_root=$(docker info --format '{{.DockerRootDir}}')

# Make sure Docker volumes belong to one Docker Compose project (virtual machine is dedicated to Bitcoin node, so
# volumes of another project are not expected and would otherwise be changed as well)
compose_projects=$(docker volume ls --filter label=com.docker.compose.project --format '{{.Label "com.docker.compose.project"}}' | sort --unique)

if [[ "$(wc -l <<< "${compose_projects}")" -gt 1 ]]; then
  echo "${bold}${red}Error: Docker volumes of more than one Docker Compose project found${normal}" >&2
  exit 1
fi

for docker_volume in $(docker volume ls --filter label=com.docker.compose.project --quiet); do
  mountpoint=$(docker volume inspect "${docker_volume}" --format '{{.Mountpoint}}')
  # Make sure path is where Docker stores volume before changing owner recursively and removing files as root
  if [[ -z "${docker_root}" || "${mountpoint}" != "${docker_root}/volumes/${docker_volume}/_data" ]]; then
    echo "${bold}${red}Error: unexpected path for ${docker_volume} volume: ${mountpoint}${normal}" >&2
    exit 1
  fi
  colima --profile "${colima_profile}" ssh -- sudo chown --recursive "${container_user_id}:${container_group_id}" "${mountpoint}"
  # Remove files that are no longer used (files that are missing are skipped), volume is told apart using name
  # Docker Compose gave it
  case "$(docker volume inspect "${docker_volume}" --format '{{index .Labels "com.docker.compose.volume"}}')" in
    bitcoind)
      # Onion service key created by Bitcoin Core (onion service is hosted by Tor since v3.0.0)
      colima --profile "${colima_profile}" ssh -- sudo rm --force "${mountpoint}/onion_v3_private_key"
      ;;
    electrs)
      # Log files of Electrs database (written to memory since v3.0.0), pattern is expanded in virtual machine
      colima --profile "${colima_profile}" ssh -- sudo sh -c "rm --force '${mountpoint}/bitcoin/LOG' '${mountpoint}/bitcoin/'LOG.old.*"
      ;;
    tor)
      # Control cookie of Tor (control port of Tor is disabled since v3.0.0)
      colima --profile "${colima_profile}" ssh -- sudo rm --force "${mountpoint}/control_auth_cookie"
      ;;
  esac
  printf "%s\n" "${docker_volume}"
done

printf "${bold}Updated Docker volumes of %s${normal}\n" "${COLIMA_HOME}"
