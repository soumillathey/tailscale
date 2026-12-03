#!/usr/bin/env bash
# Unified Raspberry Pi setup: installs and configures Tailscale (global Remote SSH)
# and Podman (GitHub-versioned automatic codebase updater) in one command.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

load_env_file "$REPO_ROOT/.env"

RUN_TAILSCALE=1
RUN_PODMAN=1

TS_ARGS=()
PODMAN_ARGS=()

usage() {
  cat <<'EOF'
Usage: ./scripts/setup.sh [options]

Combines Tailscale (global Remote SSH without port forwarding) and Podman
(automatic GitHub-checked codebase updates) into a single Raspberry Pi setup.

Tailscale options:
  --hostname NAME      Custom Tailscale device name (e.g. hermes)
  --auth-key KEY       Tailscale auth key for unattended login (or set TS_AUTHKEY)
  --tags TAGS          Comma-separated ACL tags (e.g. tag:pi)
  --no-ts-ssh          Disable Tailscale SSH (use OpenSSH over Tailscale IP)
  --skip-openssh       Skip installing/configuring openssh-server
  --accept-routes      Accept subnet routes from other Tailscale nodes
  --no-linger          Do not enable loginctl linger

Podman auto-updater options:
  --interval DURATION  systemd timer interval (default: 5min, e.g. 1min, 15min, 1h)
  --skip-initial-run   Install timer without building/starting the container yet

General options:
  --skip-tailscale     Only run Podman auto-updater setup
  --skip-podman        Only run Tailscale + Remote SSH setup
  --dry-run            Preview commands without executing them
  -h, --help           Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --hostname|--auth-key|--tags)
        [ "$#" -ge 2 ] || die "$1 requires a value"
        TS_ARGS+=("$1" "$2")
        shift 2
        ;;
      --no-ts-ssh|--skip-openssh|--accept-routes|--no-linger)
        TS_ARGS+=("$1")
        shift
        ;;
      --interval)
        [ "$#" -ge 2 ] || die "--interval requires a value"
        PODMAN_ARGS+=("$1" "$2")
        shift 2
        ;;
      --skip-initial-run)
        PODMAN_ARGS+=("$1")
        shift
        ;;
      --skip-tailscale)
        RUN_TAILSCALE=0
        shift
        ;;
      --skip-podman)
        RUN_PODMAN=0
        shift
        ;;
      --dry-run)
        DRY_RUN=1
        TS_ARGS+=("--dry-run")
        PODMAN_ARGS+=("--dry-run")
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

print_combined_summary() {
  local target_user="${SUDO_USER:-${USER:-pi}}"
  local ts_ip="<pi-tailscale-ip>"
  local ts_dns="<pi-magicdns-name>"
  local app_port="${APP_PORT:-8080:8080}"
  local host_port="${app_port%%:*}"
  host_port="${host_port:-8080}"

  if [ "$DRY_RUN" != "1" ] && has_cmd tailscale; then
    ts_ip="$(tailscale ip -4 2>/dev/null | head -n 1 || echo '<pi-tailscale-ip>')"
    ts_dns="$(tailscale status --self --peers=false 2>/dev/null | awk 'NR==1 {print $2}' || true)"
    [ -n "$ts_dns" ] || ts_dns="$(hostname)"
  fi

  cat <<EOF

====================================================================
Combined Tailscale + Podman Raspberry Pi setup complete!
====================================================================
Tailscale IPv4 : $ts_ip
Hostname / DNS : $ts_dns
SSH User       : $target_user
Container      : ${CONTAINER_NAME:-pi-app} (port $host_port)
Auto-updater   : podman-updater.timer (GitHub auto-rebuild on push)

From your Mac (anywhere globally, no port forwarding):
1. Configure Mac SSH (if not done yet):
   ./scripts/mac-setup.sh --pi-host $ts_dns --pi-user $target_user
2. Remote SSH:
   ssh pi-remote
3. Reach your Podman app privately over Tailscale:
   curl http://$ts_dns:$host_port/
4. Deploy updates:
   Just commit & git push to GitHub — the Pi auto-updates!
====================================================================
EOF
}

main() {
  parse_args "$@"

  if [ "$RUN_TAILSCALE" = "1" ]; then
    log_info "Step 1/2: Setting up Tailscale & Remote SSH..."
    "$SCRIPT_DIR/pi-setup.sh" ${TS_ARGS[@]+"${TS_ARGS[@]}"}
  else
    log_info "Skipping Tailscale setup (--skip-tailscale)."
  fi

  if [ "$RUN_PODMAN" = "1" ]; then
    log_info "Step 2/2: Setting up Podman & GitHub auto-updater..."
    "$SCRIPT_DIR/podman-setup.sh" ${PODMAN_ARGS[@]+"${PODMAN_ARGS[@]}"}
  else
    log_info "Skipping Podman setup (--skip-podman)."
  fi

  print_combined_summary
}

main "$@"
