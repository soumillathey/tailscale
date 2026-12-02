#!/usr/bin/env bash
# Deploy this repository to the Raspberry Pi over Tailscale SSH (push) or update on the Pi (pull).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

load_env_file "$REPO_ROOT/.env"

DEPLOY_MODE="${DEPLOY_MODE:-auto}"
PI_ALIAS="${PI_ALIAS:-pi-remote}"
PI_TARGET="${PI_TARGET:-}"
REMOTE_DIR="${REMOTE_DIR:-~/tailscale-app}"
GIT_BRANCH="${GIT_BRANCH:-}"
POST_DEPLOY_CMD="${POST_DEPLOY_CMD:-}"

usage() {
  cat <<'EOF'
Usage: ./scripts/deploy.sh [options]

Deploy or update code on your Raspberry Pi over Tailscale without port forwarding.

Modes:
  push   Sync this folder from your Mac to the Pi via rsync over Tailscale SSH
  pull   Run 'git pull --ff-only' locally on the Pi
  auto   Use 'pull' on Linux (Pi) and 'push' on macOS (default)

Options:
  --mode MODE          auto | push | pull (default: auto)
  --target HOST        SSH host alias or user@host (default: PI_ALIAS / pi-remote)
  --remote-dir PATH    Destination directory on the Pi (default: ~/tailscale-app)
  --branch NAME        Git branch to pull in pull mode (default: current tracking branch)
  --post-deploy CMD    Optional command to run on the Pi after syncing/pulling
  --dry-run            Preview commands without making changes
  -h, --help           Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --mode)
        [ "$#" -ge 2 ] || die "--mode requires a value"
        DEPLOY_MODE="$2"
        shift 2
        ;;
      --target)
        [ "$#" -ge 2 ] || die "--target requires a value"
        PI_TARGET="$2"
        shift 2
        ;;
      --remote-dir)
        [ "$#" -ge 2 ] || die "--remote-dir requires a value"
        REMOTE_DIR="$2"
        shift 2
        ;;
      --branch)
        [ "$#" -ge 2 ] || die "--branch requires a value"
        GIT_BRANCH="$2"
        shift 2
        ;;
      --post-deploy)
        [ "$#" -ge 2 ] || die "--post-deploy requires a value"
        POST_DEPLOY_CMD="$2"
        shift 2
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

resolve_mode() {
  if [ "$DEPLOY_MODE" = "auto" ]; then
    if [ "$(uname -s)" = "Linux" ]; then
      DEPLOY_MODE="pull"
    else
      DEPLOY_MODE="push"
    fi
  fi

  case "$DEPLOY_MODE" in
    push|pull) ;;
    *) die "Invalid --mode '$DEPLOY_MODE'. Expected: auto, push, or pull." ;;
  esac
}

deploy_push() {
  require_cmd ssh
  require_cmd rsync

  local target="${PI_TARGET:-$PI_ALIAS}"
  log_info "Deploying $REPO_ROOT -> $target:$REMOTE_DIR via Tailscale SSH..."

  if [ "$DRY_RUN" != "1" ]; then
    if ! ssh -o ConnectTimeout=8 "$target" "mkdir -p $REMOTE_DIR"; then
      die "Cannot reach '$target' over SSH. Verify Tailscale is connected on both devices and run ./scripts/mac-setup.sh."
    fi
  else
    printf '[DRY-RUN] ssh -o ConnectTimeout=8 %q %q\n' "$target" "mkdir -p $REMOTE_DIR"
  fi

  local rsync_args=(
    -avz
    --delete
    --exclude=.git/
    --exclude=.env
    --exclude=.DS_Store
    --exclude=__pycache__/
    --exclude=.venv/
    --exclude=node_modules/
  )
  if [ "$DRY_RUN" = "1" ]; then
    rsync_args+=(--dry-run)
  fi

  run_cmd rsync "${rsync_args[@]}" "$REPO_ROOT/" "$target:$REMOTE_DIR/"

  if [ -n "$POST_DEPLOY_CMD" ]; then
    log_info "Running post-deploy command on $target..."
    run_cmd ssh "$target" "cd $REMOTE_DIR && $POST_DEPLOY_CMD"
  fi

  log_info "Push deploy complete."
}

deploy_pull() {
  require_cmd git
  log_info "Pulling latest code in $REPO_ROOT..."

  if [ -n "$GIT_BRANCH" ]; then
    run_cmd git -C "$REPO_ROOT" pull --ff-only origin "$GIT_BRANCH"
  else
    run_cmd git -C "$REPO_ROOT" pull --ff-only
  fi

  if [ -n "$POST_DEPLOY_CMD" ]; then
    log_info "Running post-deploy command locally..."
    if [ "$DRY_RUN" = "1" ]; then
      printf '[DRY-RUN] (cd %q && %s)\n' "$REPO_ROOT" "$POST_DEPLOY_CMD"
    else
      (cd "$REPO_ROOT" && bash -c "$POST_DEPLOY_CMD")
    fi
  fi

  log_info "Pull deploy complete."
}

main() {
  parse_args "$@"
  resolve_mode
  if [ "$DEPLOY_MODE" = "push" ]; then
    deploy_push
  else
    deploy_pull
  fi
}

main "$@"
