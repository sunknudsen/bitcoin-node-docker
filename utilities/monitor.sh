#!/bin/bash

set -o errexit
set -o pipefail

bold=$(tput bold)
red=$(tput setaf 1)
green=$(tput setaf 2)
yellow=$(tput setaf 3)
grey=$(tput setaf 8)
normal=$(tput sgr0)
el=$(tput el)

label1="Memory pressure: "
label2="Thermal pressure: "
label3="Disk usage: "

default_volume=/Volumes/Docker
default_interval=10
watch_mode=false

volume="${default_volume}"
interval="${default_interval}"

show_help() {
  cat << EOF
Usage: monitor.sh [options]

Monitor memory and thermal pressure and disk usage on macOS.

Options:
  --volume <volume>
                Volume to monitor for disk usage (defaults to
                ${default_volume})
  --watch [<interval>]
                Enable watch mode with updates every <interval>
                seconds (defaults to ${default_interval})
  -h, --help    Show this help message

Description:
  This script monitors critical system health metrics on macOS:
  1. Memory pressure (system memory stress level)
  2. Thermal pressure (system thermal stress level)
  3. Disk usage (disk usage percentage)

  Status indicators use color coding:
  - Green: normal levels
  - Yellow: warning levels
  - Red: critical levels

  Watch mode updates metrics using interval until interrupted using
  Ctrl+C.
EOF
}

mem_status() {
  pressure_level=$(sysctl -n kern.memorystatus_vm_pressure_level 2> /dev/null || true)
  case "${pressure_level}" in
    1) printf "${bold}${green}Normal${normal}" ;;
    2) printf "${bold}${yellow}Warning${normal}" ;;
    4) printf "${bold}${red}Critical${normal}" ;;
    *) printf "Unknown (%s)" "${pressure_level}" ;;
  esac
}

thermal_status() {
  pressure_level=$(sudo powermetrics -i 500 -n 1 -s thermal 2> /dev/null | awk -F ': *' '/Current pressure level/ { print $2; exit }' || true)
  case "${pressure_level}" in
    Nominal) printf "${bold}${green}Nominal${normal}" ;;
    Moderate) printf "${bold}${yellow}Moderate${normal}" ;;
    Heavy) printf "${bold}${red}Heavy${normal}" ;;
    Trapping) printf "${bold}${red}Trapping${normal}" ;;
    Sleeping) printf "${bold}${red}Sleeping${normal}" ;;
    *) printf "%s" "${pressure_level}" ;;
  esac
}

disk_usage() {
  local df_output=$(df "${volume}" 2> /dev/null | awk 'NR == 2 { print $2, $3, $4 }' || true)
  read -r total_blocks used_blocks available_blocks <<< "${df_output}"

  if [[ -z "${total_blocks}" ]]; then
    printf "${bold}${red}Unable to read disk usage${normal}"
    return
  fi

  local usage_percentage=$(( (used_blocks * 100) / total_blocks ))

  local color="${green}"
  if [[ "${usage_percentage}" -ge 90 ]]; then
    color="${red}"
  elif [[ "${usage_percentage}" -ge 75 ]]; then
    color="${yellow}"
  fi

  printf "${bold}${color}%s%%${normal}" "${usage_percentage}"
}

print_status() {
  local mem_val=$(mem_status)
  local therm_val=$(thermal_status)
  local disk_val=$(disk_usage)
  printf "%s%s${el}\n%s%s${el}\n%s%s${el}\n" "${label1}" "${mem_val}" "${label2}" "${therm_val}" "${label3}" "${disk_val}"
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
    --watch)
      watch_mode=true
      if [[ "${2:-}" =~ ^[0-9]+$ ]]; then
        interval="${2}"
        shift
      fi
      shift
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

if [[ ! -d "${volume}" ]]; then
  echo "${bold}${red}Error: ${volume} does not exist${normal}" >&2
  exit 1
fi

if [[ "${watch_mode}" == true ]]; then
  printf "${grey}Updating every %s seconds (Ctrl+C to exit):${normal}\n\n" "${interval}"
  print_status

  tput civis
  trap 'tput cnorm; printf "\n"; exit' INT TERM

  while :; do
    tput cuu 3
    print_status
    sleep "${interval}"
  done
else
  print_status
fi
