#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
normal=$(tput sgr0)

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)

colima_profile=bitcoin-node

default_volume=/Volumes/Docker
volume="${default_volume}"

show_help() {
  cat << EOF
Usage: update-colima-config.sh [options]

Update colima.yaml using colima.yaml.sample.

Options:
  --volume <volume>
                Volume to use for COLIMA_HOME (defaults to
                ${default_volume})
  -h, --help    Show this help message

Description:
  This script updates colima.yaml by:
  1. Reading cpu, disk and memory from colima.yaml
  2. Backing up colima.yaml to colima.yaml.backup
  3. Replacing colima.yaml with colima.yaml.sample
  4. Restoring cpu, disk and memory

  Other changes made to colima.yaml are not kept (see
  colima.yaml.backup).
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

volume="${volume%/}"

# Make sure volume is mounted at that exact path (when path is taken, for example by folder Colima created while
# volume was ejected, macOS mounts volume at path that ends with number)
if ! grep --fixed-strings --quiet "on ${volume} (" <<< "$(mount)"; then
  echo "${bold}${red}Error: please connect ${volume}${normal}" >&2
  exit 1
fi

colima_config="${volume}/${colima_profile}/colima.yaml"
colima_config_backup="${colima_config}.backup"
colima_config_sample="${project_directory}/colima.yaml.sample"

if [[ ! -f "${colima_config}" ]]; then
  echo "${bold}${red}Error: cannot find ${colima_config}${normal}" >&2
  exit 1
fi

# Print value of given setting found in colima.yaml
setting() {
  awk -v setting="${1}:" '$1 == setting { print $2; exit }' "${colima_config}"
}

cpu=$(setting cpu)
disk=$(setting disk)
memory=$(setting memory)

# Make sure values are numbers before writing them to colima.yaml
for value in "${cpu}" "${disk}" "${memory}"; do
  if [[ ! "${value}" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    echo "${bold}${red}Error: cannot read cpu, disk and memory from ${colima_config}${normal}" >&2
    exit 1
  fi
done

cp "${colima_config}" "${colima_config_backup}"
cp "${colima_config_sample}" "${colima_config}"

sed -i '' -E \
  -e "s/^cpu: .*/cpu: ${cpu}/" \
  -e "s/^disk: .*/disk: ${disk}/" \
  -e "s/^memory: .*/memory: ${memory}/" \
  "${colima_config}"

printf "Updated %s (cpu: %s, disk: %s, memory: %s)\n" "${colima_config}" "${cpu}" "${disk}" "${memory}"
