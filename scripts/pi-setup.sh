#!/usr/bin/env bash
# Install and configure Tailscale + Remote SSH on a Raspberry Pi (Debian / Raspberry Pi OS).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

load_env_file "$REPO_ROOT/.env"

TS_HOSTNAME="${TS_HOSTNAME:-}"
TS_AUTHKEY="${TS_AUTHKEY:-}"
TS_TAGS="${TS_TAGS:-}"
ENABLE_TS_SSH="${ENABLE_TS_SSH:-1}"
INSTALL_OPENSSH="${INSTALL_OPENSSH:-1}"
ACCEPT_ROUTES="${ACCEPT_ROUTES:-0}"
ENABLE_LINGER="${ENABLE_LINGER:-1}"

usage() {
  cat <<'EOF'
Usage: ./scripts/pi-setup.sh [options]

Installs Tailscale on Raspberry Pi OS / Debian / Ubuntu, enables Tailscale SSH
for global remote access without port forwarding, and ensures OpenSSH is ready.

Options:
  --hostname NAME      Custom Tailscale device name (e.g. my-pi)
  --auth-key KEY       Tailscale auth key for unattended login (or set TS_AUTHKEY)
  --tags TAGS          Comma-separated ACL tags (e.g. tag:pi,tag:homelab)
  --no-ts-ssh          Do not enable Tailscale SSH (use OpenSSH over Tailscale IP)
  --skip-openssh       Skip installing/configuring openssh-server
  --accept-routes      Accept subnet routes advertised by other Tailscale nodes
  --no-linger          Do not enable loginctl linger for current user
  --dry-run            Print commands without executing them
  -h, --help           Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --hostname)
        [ "$#" -ge 2 ] || die "--hostname requires a value"
        TS_HOSTNAME="$2"
        shift 2
        ;;
      --auth-key)
        [ "$#" -ge 2 ] || die "--auth-key requires a value"
        TS_AUTHKEY="$2"
        shift 2
        ;;
      --tags)
        [ "$#" -ge 2 ] || die "--tags requires a value"
        TS_TAGS="$2"
        shift 2
        ;;
      --no-ts-ssh)
        ENABLE_TS_SSH=0
        shift
        ;;
      --skip-openssh)
        INSTALL_OPENSSH=0
        shift
        ;;
      --accept-routes)
        ACCEPT_ROUTES=1
        shift
        ;;
      --no-linger)
        ENABLE_LINGER=0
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

verify_linux_platform() {
  local os_name
  os_name="$(uname -s)"
  if [ "$os_name" != "Linux" ]; then
    if [ "$DRY_RUN" = "1" ]; then
      log_warn "Not running on Linux (detected: $os_name); continuing because --dry-run is set."
    else
      die "This script must be run on your Raspberry Pi (Linux). Detected OS: $os_name"
    fi
  fi
}

ensure_openssh() {
  if [ "$INSTALL_OPENSSH" != "1" ]; then
    log_info "Skipping OpenSSH setup (--skip-openssh)."
    return 0
  fi

  if ! has_cmd sshd; then
    log_info "Installing openssh-server and curl..."
    if has_cmd apt-get; then
      run_privileged apt-get update
      run_privileged apt-get install -y openssh-server curl
    else
      die "openssh-server is missing and apt-get is unavailable; install openssh-server manually."
    fi
  elif ! has_cmd curl; then
    if has_cmd apt-get; then
      log_info "Installing curl..."
      run_privileged apt-get update
      run_privileged apt-get install -y curl
    fi
  fi

  if has_cmd systemctl; then
    if systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.service'; then
      run_privileged systemctl enable --now ssh
    elif systemctl list-unit-files 2>/dev/null | grep -q '^sshd\.service'; then
      run_privileged systemctl enable --now sshd
    elif [ "$DRY_RUN" = "1" ]; then
      run_privileged systemctl enable --now ssh
    fi
  fi

  # Keep idle Remote-SSH sessions alive across mobile/NAT networks.
  if [ -d /etc/ssh/sshd_config.d ] || [ "$DRY_RUN" = "1" ]; then
    local conf_path="/etc/ssh/sshd_config.d/99-tailscale-keepalive.conf"
    log_info "Configuring SSH keepalive in $conf_path..."
    if [ "$DRY_RUN" = "1" ]; then
      printf '[DRY-RUN] write %s (ClientAliveInterval 60, ClientAliveCountMax 5)\n' "$conf_path"
    else
      run_privileged sh -c 'printf "ClientAliveInterval 60\nClientAliveCountMax 5\n" > "$1"' _ "$conf_path"
      if has_cmd systemctl && systemctl is-active --quiet ssh 2>/dev/null; then
        run_privileged systemctl reload ssh
      elif has_cmd systemctl && systemctl is-active --quiet sshd 2>/dev/null; then
        run_privileged systemctl reload sshd
      fi
    fi
  fi
}

install_tailscale() {
  if has_cmd tailscale; then
    log_info "Tailscale is already installed: $(tailscale version 2>/dev/null | head -n 1 || echo 'present')"
  else
    require_cmd curl
    log_info "Installing Tailscale using the official Tailscale install script..."
    if [ "$DRY_RUN" = "1" ]; then
      printf '[DRY-RUN] curl -fsSL https://tailscale.com/install.sh | sh\n'
    else
      curl -fsSL https://tailscale.com/install.sh | sh
    fi
  fi

  if has_cmd systemctl || [ "$DRY_RUN" = "1" ]; then
    log_info "Ensuring tailscaled service is enabled and running..."
    run_privileged systemctl enable --now tailscaled
  fi
}

bring_up_tailscale() {
  local up_args=()

  if [ "$ENABLE_TS_SSH" = "1" ]; then
    up_args+=(--ssh)
  fi
  if [ -n "$TS_HOSTNAME" ]; then
    up_args+=(--hostname "$TS_HOSTNAME")
  fi
  if [ -n "$TS_AUTHKEY" ]; then
    up_args+=(--auth-key "$TS_AUTHKEY")
  fi
  if [ -n "$TS_TAGS" ]; then
    up_args+=(--advertise-tags "$TS_TAGS")
  fi
  if [ "$ACCEPT_ROUTES" = "1" ]; then
    up_args+=(--accept-routes)
  fi

  log_info "Connecting Pi to Tailscale..."
  if [ -z "$TS_AUTHKEY" ]; then
    log_info "If prompted, open the login URL shown below in any browser to authorize this Pi."
  fi
  run_privileged tailscale up "${up_args[@]}"
}

configure_linger() {
  if [ "$ENABLE_LINGER" != "1" ]; then
    return 0
  fi
  local target_user="${SUDO_USER:-${USER:-}}"
  if [ -n "$target_user" ] && [ "$target_user" != "root" ] && has_cmd loginctl; then
    log_info "Enabling systemd user linger for $target_user so user services survive logout..."
    run_privileged loginctl enable-linger "$target_user" || log_warn "Could not enable linger for $target_user"
  fi
}

print_summary() {
  local target_user="${SUDO_USER:-${USER:-pi}}"
  local ts_ip="<pi-tailscale-ip>"
  local ts_dns="<pi-magicdns-name>"

  if [ "$DRY_RUN" != "1" ] && has_cmd tailscale; then
    ts_ip="$(tailscale ip -4 2>/dev/null | head -n 1 || echo '<pi-tailscale-ip>')"
    ts_dns="$(tailscale status --self --peers=false 2>/dev/null | awk 'NR==1 {print $2}' || true)"
    [ -n "$ts_dns" ] || ts_dns="$(hostname)"
  fi

  cat <<EOF

====================================================================
Raspberry Pi Tailscale setup complete!
====================================================================
Tailscale IPv4 : $ts_ip
Hostname / DNS : $ts_dns
SSH User       : $target_user
Tailscale SSH  : $([ "$ENABLE_TS_SSH" = "1" ] && echo "Enabled (--ssh)" || echo "Disabled (using OpenSSH over Tailscale)")

Next steps on your Mac:
1. Run: ./scripts/mac-setup.sh --pi-host $ts_dns --pi-user $target_user
2. Connect globally from anywhere (no router port forwarding needed):
   ssh pi-remote
   (or ssh $target_user@$ts_ip)
3. In VS Code / Antigravity:
   Open Command Palette -> "Remote-SSH: Connect to Host..." -> pi-remote
====================================================================
EOF
}

main() {
  parse_args "$@"
  verify_linux_platform
  ensure_openssh
  install_tailscale
  bring_up_tailscale
  configure_linger
  print_summary
}

main "$@"
