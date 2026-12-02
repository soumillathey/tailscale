#!/usr/bin/env bash
# Shared shell helpers (Bash 3.2+ compatible for both macOS and Raspberry Pi OS).

set -euo pipefail

DRY_RUN="${DRY_RUN:-0}"

log_info() {
  printf '[INFO] %s\n' "$*"
}

log_warn() {
  printf '[WARN] %s\n' "$*" >&2
}

log_error() {
  printf '[ERROR] %s\n' "$*" >&2
}

die() {
  log_error "$*"
  exit 1
}

has_cmd() {
  command -v "$1" >/dev/null 2>&1
}

require_cmd() {
  has_cmd "$1" || die "Required command not found: $1"
}

run_cmd() {
  if [ "$DRY_RUN" = "1" ]; then
    printf '[DRY-RUN]'
    printf ' %q' "$@"
    printf '\n'
    return 0
  fi
  "$@"
}

run_shell_cmd() {
  local cmd_str="$1"
  if [ "$DRY_RUN" = "1" ]; then
    printf '[DRY-RUN] %s\n' "$cmd_str"
    return 0
  fi
  bash -c "$cmd_str"
}

run_privileged() {
  if [ "$(id -u)" -eq 0 ]; then
    run_cmd "$@"
  elif has_cmd sudo; then
    run_cmd sudo "$@"
  else
    die "Root privileges or sudo are required to run: $*"
  fi
}

load_env_file() {
  local env_file="$1"
  if [ -f "$env_file" ]; then
    # shellcheck disable=SC1090
    set -a
    . "$env_file"
    set +a
  fi
}

find_macos_tailscale_bin() {
  if has_cmd tailscale; then
    command -v tailscale
    return 0
  fi
  local app_bin="/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  if [ -x "$app_bin" ]; then
    printf '%s\n' "$app_bin"
    return 0
  fi
  return 1
}
