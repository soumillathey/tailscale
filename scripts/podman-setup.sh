#!/usr/bin/env bash
# Install Podman on Raspberry Pi OS / Debian, configure rootless systemd timer,
# and run an initial GitHub-version-checked deployment.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

load_env_file "$REPO_ROOT/.env"

UPDATE_INTERVAL="${UPDATE_INTERVAL:-5min}"
RUN_INITIAL_UPDATE="${RUN_INITIAL_UPDATE:-1}"
SERVICE_NAME="${PODMAN_UPDATER_UNIT:-podman-updater}"

usage() {
  cat <<'EOF'
Usage: ./scripts/podman-setup.sh [options]

Installs rootless Podman on Raspberry Pi OS / Debian, enables linger and
systemd user timers, installs podman-updater.service + podman-updater.timer,
and deploys the container from this repository.

Options:
  --interval DURATION  systemd timer interval (default: 5min, e.g. 1min, 15min, 1h)
  --skip-initial-run   Install timer without building/starting the container yet
  --dry-run            Preview commands without making changes
  -h, --help           Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --interval)
        [ "$#" -ge 2 ] || die "--interval requires a value"
        UPDATE_INTERVAL="$2"
        shift 2
        ;;
      --skip-initial-run)
        RUN_INITIAL_UPDATE=0
        shift
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1 (use --help for usage)"
        ;;
    esac
  done
}

verify_linux_and_user() {
  local os_name
  os_name="$(uname -s)"
  if [ "$os_name" != "Linux" ]; then
    if [ "$DRY_RUN" = "1" ]; then
      log_warn "Not running on Linux (detected: $os_name); continuing because --dry-run is set."
    else
      die "This script must be run on your Raspberry Pi (Linux). Detected OS: $os_name"
    fi
  fi

  if [ "$(id -u)" -eq 0 ] && [ -z "${SUDO_USER:-}" ]; then
    log_warn "Running as root. Rootless Podman user timers work best when run as your normal Pi user (e.g. prototype)."
  fi
}

install_podman_packages() {
  local missing=0
  for cmd in podman curl git python3 newuidmap slirp4netns; do
    if ! has_cmd "$cmd"; then
      missing=1
      break
    fi
  done

  if [ "$missing" = "0" ]; then
    log_info "Podman and dependencies are already installed: $(podman --version 2>/dev/null || echo 'present')"
    return 0
  fi

  if has_cmd apt-get || [ "$DRY_RUN" = "1" ]; then
    log_info "Installing podman, uidmap, slirp4netns, curl, git, python3..."
    run_privileged apt-get update
    run_privileged apt-get install -y podman uidmap slirp4netns curl git python3
  else
    die "apt-get is unavailable; install podman, uidmap, slirp4netns, curl, git, and python3 manually."
  fi
}

configure_rootless_podman() {
  local target_user="${USER:-prototype}"
  if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    target_user="$SUDO_USER"
  fi

  if [ "$target_user" != "root" ]; then
    if [ -f /etc/subuid ] && ! grep -q "^${target_user}:" /etc/subuid 2>/dev/null; then
      log_info "Adding subuid/subgid ranges for rootless Podman user '$target_user'..."
      run_privileged usermod --add-subuids 100000-165535 --add-subgids 100000-165535 "$target_user"
    fi

    if has_cmd loginctl || [ "$DRY_RUN" = "1" ]; then
      log_info "Enabling systemd linger for '$target_user'..."
      run_privileged loginctl enable-linger "$target_user" || log_warn "Could not enable linger for $target_user"
    fi
  fi

  local conf_dir="$HOME/.config/containers"
  local reg_conf="$conf_dir/registries.conf"
  if [ "$DRY_RUN" = "1" ]; then
    printf '[DRY-RUN] ensure %s includes unqualified-search-registries = ["docker.io"]\n' "$reg_conf"
  elif [ ! -f "$reg_conf" ] || ! grep -q 'unqualified-search-registries' "$reg_conf"; then
    mkdir -p "$conf_dir"
    printf '\nunqualified-search-registries = ["docker.io"]\n' >> "$reg_conf"
    log_info "Configured default registry search in $reg_conf"
  fi
}

install_systemd_timer() {
  local unit_dir="$HOME/.config/systemd/user"
  local service_tpl="$REPO_ROOT/podman/systemd/podman-updater.service.template"
  local timer_tpl="$REPO_ROOT/podman/systemd/podman-updater.timer.template"
  local service_dst="$unit_dir/${SERVICE_NAME}.service"
  local timer_dst="$unit_dir/${SERVICE_NAME}.timer"

  [ -f "$service_tpl" ] || die "Missing template: $service_tpl"
  [ -f "$timer_tpl" ] || die "Missing template: $timer_tpl"

  if [ "$DRY_RUN" = "1" ]; then
    printf '[DRY-RUN] render %s -> %s\n' "$service_tpl" "$service_dst"
    printf '[DRY-RUN] render %s -> %s (interval=%s)\n' "$timer_tpl" "$timer_dst" "$UPDATE_INTERVAL"
    printf '[DRY-RUN] systemctl --user daemon-reload && systemctl --user enable --now %s.timer\n' "$SERVICE_NAME"
    return 0
  fi

  mkdir -p "$unit_dir"
  sed "s|__REPO_ROOT__|$REPO_ROOT|g" "$service_tpl" > "$service_dst"
  sed "s|__UPDATE_INTERVAL__|$UPDATE_INTERVAL|g" "$timer_tpl" > "$timer_dst"

  require_cmd systemctl
  systemctl --user daemon-reload
  if systemctl --user list-unit-files 2>/dev/null | grep -q '^podman-restart\.service'; then
    systemctl --user enable --now podman-restart.service || log_warn "Could not enable podman-restart.service"
  fi
  systemctl --user enable --now "${SERVICE_NAME}.timer"
  log_info "Enabled systemd user timer '${SERVICE_NAME}.timer' (every $UPDATE_INTERVAL)."
}

run_initial_deploy() {
  if [ "$RUN_INITIAL_UPDATE" != "1" ]; then
    log_info "Skipping initial container deploy (--skip-initial-run)."
    return 0
  fi

  log_info "Running initial GitHub-checked Podman build and deploy..."
  if [ "$DRY_RUN" = "1" ]; then
    run_cmd "$SCRIPT_DIR/podman-update.sh" --force --dry-run
  else
    "$SCRIPT_DIR/podman-update.sh" --force
  fi
}

print_summary() {
  cat <<EOF

====================================================================
Raspberry Pi Podman auto-updater setup complete!
====================================================================
Timer unit     : ${SERVICE_NAME}.timer (every ${UPDATE_INTERVAL})
Updater script : $SCRIPT_DIR/podman-update.sh

Useful commands on the Pi:
  systemctl --user status ${SERVICE_NAME}.timer
  journalctl --user -u ${SERVICE_NAME}.service -n 50 --no-pager
  podman ps
  podman logs -f ${CONTAINER_NAME:-pi-app}
  ./scripts/podman-update.sh --check-only
====================================================================
EOF
}

main() {
  parse_args "$@"
  verify_linux_and_user
  install_podman_packages
  configure_rootless_podman
  install_systemd_timer
  run_initial_deploy
  print_summary
}

main "$@"
