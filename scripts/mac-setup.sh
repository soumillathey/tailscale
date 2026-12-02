#!/usr/bin/env bash
# Install/verify Tailscale on macOS and configure ~/.ssh/config for global Remote-SSH to the Pi.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

load_env_file "$REPO_ROOT/.env"

PI_ALIAS="${PI_ALIAS:-pi-remote}"
PI_HOST="${PI_HOST:-}"
PI_USER="${PI_USER:-pi}"
PI_PORT="${PI_PORT:-22}"
SSH_IDENTITY_FILE="${SSH_IDENTITY_FILE:-}"
INSTALL_TAILSCALE="${INSTALL_TAILSCALE:-1}"
SSH_CONFIG_PATH="${SSH_CONFIG_PATH:-$HOME/.ssh/config}"

usage() {
  cat <<'EOF'
Usage: ./scripts/mac-setup.sh [options]

Checks or installs Tailscale on macOS and writes an idempotent Host block
in ~/.ssh/config so terminal SSH and VS Code / Antigravity Remote-SSH can
connect to your Raspberry Pi globally without port forwarding.

Options:
  --pi-host HOST       Pi's Tailscale MagicDNS name or 100.x.y.z IP (or set PI_HOST)
  --pi-user USER       SSH username on the Pi (default: pi, or set PI_USER)
  --alias NAME         SSH host alias in ~/.ssh/config (default: pi-remote)
  --port PORT          SSH port (default: 22)
  --identity-file PATH Optional path to SSH private key (e.g. ~/.ssh/id_ed25519)
  --ssh-config PATH    Override target SSH config file (default: ~/.ssh/config)
  --no-install         Do not install Tailscale if missing
  --dry-run            Print actions without modifying the system
  -h, --help           Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --pi-host)
        [ "$#" -ge 2 ] || die "--pi-host requires a value"
        PI_HOST="$2"
        shift 2
        ;;
      --pi-user)
        [ "$#" -ge 2 ] || die "--pi-user requires a value"
        PI_USER="$2"
        shift 2
        ;;
      --alias)
        [ "$#" -ge 2 ] || die "--alias requires a value"
        PI_ALIAS="$2"
        shift 2
        ;;
      --port)
        [ "$#" -ge 2 ] || die "--port requires a value"
        PI_PORT="$2"
        shift 2
        ;;
      --identity-file)
        [ "$#" -ge 2 ] || die "--identity-file requires a value"
        SSH_IDENTITY_FILE="$2"
        shift 2
        ;;
      --ssh-config)
        [ "$#" -ge 2 ] || die "--ssh-config requires a value"
        SSH_CONFIG_PATH="$2"
        shift 2
        ;;
      --no-install)
        INSTALL_TAILSCALE=0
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

ensure_macos_tailscale() {
  local ts_bin=""
  if ts_bin="$(find_macos_tailscale_bin)"; then
    log_info "Tailscale found at: $ts_bin"
  elif [ "$INSTALL_TAILSCALE" = "1" ]; then
    if has_cmd brew; then
      log_info "Installing Tailscale desktop app via Homebrew..."
      run_cmd brew install --cask tailscale
      if [ -d "/Applications/Tailscale.app" ] && [ "$DRY_RUN" != "1" ]; then
        log_info "Launching Tailscale.app — please sign in via the Tailscale menu bar icon."
        run_cmd open -a Tailscale
      fi
    else
      die "Homebrew is not installed. Download Tailscale from https://tailscale.com/download/mac or install Homebrew first."
    fi
  else
    log_warn "Tailscale is not installed on this Mac (--no-install set)."
  fi

  if ts_bin="$(find_macos_tailscale_bin)" && [ "$DRY_RUN" != "1" ]; then
    if ! "$ts_bin" status >/dev/null 2>&1; then
      log_warn "Tailscale does not appear connected yet. Open Tailscale from Applications and sign in with the same account as your Pi."
    else
      log_info "Tailscale is connected. Current tailnet peers:"
      "$ts_bin" status || true
    fi
  fi
}

update_ssh_config() {
  if [ -z "$PI_HOST" ]; then
    log_warn "No --pi-host provided (and PI_HOST not set in .env). Skipping ~/.ssh/config update."
    log_info "After setting up the Pi, re-run: ./scripts/mac-setup.sh --pi-host <pi-tailscale-name-or-ip> --pi-user <user>"
    return 0
  fi

  local begin_marker="# BEGIN tailscale-pi ($PI_ALIAS)"
  local end_marker="# END tailscale-pi ($PI_ALIAS)"
  local ssh_dir
  ssh_dir="$(dirname "$SSH_CONFIG_PATH")"

  local block
  block="$begin_marker
Host $PI_ALIAS
    HostName $PI_HOST
    User $PI_USER
    Port $PI_PORT
    ServerAliveInterval 30
    ServerAliveCountMax 5
    TCPKeepAlive yes
    StrictHostKeyChecking accept-new"

  if [ -n "$SSH_IDENTITY_FILE" ]; then
    block="$block
    IdentityFile $SSH_IDENTITY_FILE
    IdentitiesOnly yes"
  fi

  block="$block
$end_marker"

  if [ "$DRY_RUN" = "1" ]; then
    printf '[DRY-RUN] Ensure %s exists (chmod 700) and update %s with:\n%s\n' "$ssh_dir" "$SSH_CONFIG_PATH" "$block"
    return 0
  fi

  mkdir -p "$ssh_dir"
  chmod 700 "$ssh_dir"

  if [ -f "$SSH_CONFIG_PATH" ]; then
    local backup_path="${SSH_CONFIG_PATH}.bak.$(date +%Y%m%d%H%M%S)"
    cp "$SSH_CONFIG_PATH" "$backup_path"
    log_info "Backed up existing SSH config to $backup_path"
  else
    touch "$SSH_CONFIG_PATH"
  fi
  chmod 600 "$SSH_CONFIG_PATH"

  local tmp_file
  tmp_file="$(mktemp)"
  awk -v begin="$begin_marker" -v end="$end_marker" '
    $0 == begin { skip = 1; next }
    $0 == end { skip = 0; next }
    !skip { lines[++n] = $0 }
    END {
      while (n > 0 && lines[n] == "") n--
      for (i = 1; i <= n; i++) print lines[i]
    }
  ' "$SSH_CONFIG_PATH" > "$tmp_file"

  if [ -s "$tmp_file" ]; then
    printf '\n%s\n' "$block" >> "$tmp_file"
  else
    printf '%s\n' "$block" > "$tmp_file"
  fi

  mv "$tmp_file" "$SSH_CONFIG_PATH"
  chmod 600 "$SSH_CONFIG_PATH"
  log_info "Updated $SSH_CONFIG_PATH with Host '$PI_ALIAS' -> $PI_USER@$PI_HOST"
}

print_next_steps() {
  cat <<EOF

====================================================================
macOS setup complete!
====================================================================
EOF
  if [ -n "$PI_HOST" ]; then
    cat <<EOF
Test global SSH connection from anywhere:
  ssh $PI_ALIAS

Connect in VS Code / Antigravity Remote-SSH:
  1. Open Command Palette (Cmd+Shift+P)
  2. Select "Remote-SSH: Connect to Host..."
  3. Choose "$PI_ALIAS"
EOF
  else
    cat <<'EOF'
Once Tailscale is running on both your Mac and your Raspberry Pi, run:
  ./scripts/mac-setup.sh --pi-host <pi-magicdns-or-100.x.y.z> --pi-user <pi-username>
EOF
  fi
  printf '====================================================================\n'
}

main() {
  parse_args "$@"
  if [ "$(uname -s)" != "Darwin" ] && [ "$DRY_RUN" != "1" ]; then
    log_warn "This script is designed for macOS (detected: $(uname -s))."
  fi
  ensure_macos_tailscale
  update_ssh_config
  print_next_steps
}

main "$@"
