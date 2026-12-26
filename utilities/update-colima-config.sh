#!/bin/bash

set -o errexit
set -o pipefail

default_volume="/Volumes/Docker"
volume="$default_volume"

project_directory=$(cd "$(dirname "${0}")" && cd ../ && pwd)

show_help() {
  cat << EOF
Usage: update-colima-config.sh [options]

Update colima.yaml using colima.yaml.sample.

Options:
  -v, --volume <volume>     Volume to use for COLIMA_HOME
                            (default: $default_volume)
  -h, --help                Show this help message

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

colima_config="${volume}/bitcoin-node/colima.yaml"
colima_config_backup="${colima_config}.backup"
colima_config_sample="${project_directory}/colima.yaml.sample"

if [[ ! -f "${colima_config}" ]]; then
  echo "Error: cannot find ${colima_config}" >&2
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
    echo "Error: cannot read cpu, disk and memory from ${colima_config}" >&2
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
