#!/usr/bin/env bash
# Check the latest version on GitHub, pull updated code, rebuild Podman image, and restart with rollback safety.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
. "$SCRIPT_DIR/lib/common.sh"

load_env_file "$REPO_ROOT/.env"

TARGET_REPO_DIR="${TARGET_REPO_DIR:-$REPO_ROOT}"
GITHUB_REPO="${GITHUB_REPO:-}"
GITHUB_TOKEN="${GITHUB_TOKEN:-}"
GIT_BRANCH="${GIT_BRANCH:-main}"
VERSION_SOURCE="${VERSION_SOURCE:-version-file}"
VERSION_FILE="${VERSION_FILE:-VERSION}"
TRACK_COMMIT="${TRACK_COMMIT:-1}"

CONTAINER_NAME="${CONTAINER_NAME:-pi-app}"
IMAGE_NAME="${IMAGE_NAME:-localhost/pi-app}"
CONTAINERFILE="${CONTAINERFILE:-podman/Containerfile}"
APP_PORT="${APP_PORT:-8080:8080}"
CONTAINER_ENV_FILE="${CONTAINER_ENV_FILE:-}"
CONTAINER_VOLUME="${CONTAINER_VOLUME:-}"
HEALTHCHECK_URL="${HEALTHCHECK_URL:-http://127.0.0.1:8080/health}"
STATE_DIR="${STATE_DIR:-$HOME/.local/state/podman-updater}"

CHECK_ONLY=0
FORCE_UPDATE=0
LOCK_DIR=""

usage() {
  cat <<'EOF'
Usage: ./scripts/podman-update.sh [options]

Checks GitHub for a new version of the codebase, pulls updates, rebuilds the
Podman container image, swaps the running container, and rolls back if health
checks fail.

Options:
  --repo-dir PATH      Local git repository path (default: this repo)
  --github-repo SLUG   GitHub owner/repo (auto-detected from git remote origin)
  --branch NAME        Git branch to track (default: main)
  --source MODE        version-file | release | tag | commit (default: version-file)
  --version-file PATH  Path to version file inside repo (default: VERSION)
  --track-commit       Include short commit SHA in version-file checks
  --container NAME     Podman container name (default: pi-app)
  --image NAME         Podman image name (default: localhost/pi-app)
  --containerfile PATH Containerfile path relative to repo (default: podman/Containerfile)
  --port MAPPING       Host:container port mapping (default: 8080:8080, "" to disable)
  --health-url URL     HTTP URL to verify after restart ("" to disable)
  --check-only         Check GitHub vs current version and exit without updating
  --force              Rebuild and restart even if version matches
  --dry-run            Preview actions without executing builds or restarts
  -h, --help           Show this help message
EOF
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --repo-dir)
        [ "$#" -ge 2 ] || die "--repo-dir requires a value"
        TARGET_REPO_DIR="$2"
        shift 2
        ;;
      --github-repo)
        [ "$#" -ge 2 ] || die "--github-repo requires a value"
        GITHUB_REPO="$2"
        shift 2
        ;;
      --branch)
        [ "$#" -ge 2 ] || die "--branch requires a value"
        GIT_BRANCH="$2"
        shift 2
        ;;
      --source)
        [ "$#" -ge 2 ] || die "--source requires a value"
        VERSION_SOURCE="$2"
        shift 2
        ;;
      --version-file)
        [ "$#" -ge 2 ] || die "--version-file requires a value"
        VERSION_FILE="$2"
        shift 2
        ;;
      --track-commit)
        TRACK_COMMIT=1
        shift
        ;;
      --container)
        [ "$#" -ge 2 ] || die "--container requires a value"
        CONTAINER_NAME="$2"
        shift 2
        ;;
      --image)
        [ "$#" -ge 2 ] || die "--image requires a value"
        IMAGE_NAME="$2"
        shift 2
        ;;
      --containerfile)
        [ "$#" -ge 2 ] || die "--containerfile requires a value"
        CONTAINERFILE="$2"
        shift 2
        ;;
      --port)
        [ "$#" -ge 2 ] || die "--port requires a value"
        APP_PORT="$2"
        shift 2
        ;;
      --health-url)
        [ "$#" -ge 2 ] || die "--health-url requires a value"
        HEALTHCHECK_URL="$2"
        shift 2
        ;;
      --check-only)
        CHECK_ONLY=1
        shift
        ;;
      --force)
        FORCE_UPDATE=1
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

cleanup_lock() {
  if [ -n "$LOCK_DIR" ] && [ -d "$LOCK_DIR" ]; then
    rm -rf "$LOCK_DIR"
  fi
}

acquire_lock() {
  local base_tmp="${XDG_RUNTIME_DIR:-/tmp}"
  LOCK_DIR="${base_tmp}/podman-updater-${CONTAINER_NAME}.lock"
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    printf '%s\n' "$$" > "$LOCK_DIR/pid"
    trap cleanup_lock EXIT INT TERM
    return 0
  fi

  if [ -f "$LOCK_DIR/pid" ]; then
    local old_pid
    old_pid="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
    if [ -n "$old_pid" ] && ! kill -0 "$old_pid" 2>/dev/null; then
      log_warn "Removing stale lock from PID $old_pid"
      rm -rf "$LOCK_DIR"
      mkdir "$LOCK_DIR"
      printf '%s\n' "$$" > "$LOCK_DIR/pid"
      trap cleanup_lock EXIT INT TERM
      return 0
    fi
  fi
  die "Another podman-update instance is already running for '$CONTAINER_NAME' ($LOCK_DIR)."
}

detect_github_repo() {
  if [ -n "$GITHUB_REPO" ]; then
    return 0
  fi
  local origin_url
  origin_url="$(git -C "$TARGET_REPO_DIR" remote get-url origin 2>/dev/null || true)"
  [ -n "$origin_url" ] || die "Could not detect GitHub repo from git remote origin; set GITHUB_REPO=owner/repo."

  GITHUB_REPO="$(printf '%s' "$origin_url" | sed -E 's#^https?://github\.com/##; s#^git@github\.com:##; s#\.git$##; s#/*$##')"
  [ -n "$GITHUB_REPO" ] || die "Could not parse GitHub owner/repo from remote URL: $origin_url"
}

github_api_get() {
  local endpoint="$1"
  local url="https://api.github.com/repos/${GITHUB_REPO}/${endpoint}"
  local curl_args=(-fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: pi-podman-updater")
  if [ -n "$GITHUB_TOKEN" ]; then
    curl_args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
  fi
  curl "${curl_args[@]}" "$url"
}

parse_json_field() {
  local field_expr="$1"
  require_cmd python3
  python3 -c "import json, sys; data = json.load(sys.stdin); print($field_expr)"
}

get_remote_version() {
  case "$VERSION_SOURCE" in
    release)
      require_cmd curl
      github_api_get "releases/latest" | parse_json_field "data['tag_name']"
      ;;
    tag)
      require_cmd curl
      github_api_get "tags?per_page=1" | parse_json_field "data[0]['name'] if data else ''"
      ;;
    commit)
      require_cmd git
      git -C "$TARGET_REPO_DIR" fetch --quiet origin "$GIT_BRANCH"
      git -C "$TARGET_REPO_DIR" rev-parse --short "origin/$GIT_BRANCH"
      ;;
    version-file)
      require_cmd git
      git -C "$TARGET_REPO_DIR" fetch --quiet origin "$GIT_BRANCH"
      local ver
      ver="$(git -C "$TARGET_REPO_DIR" show "origin/${GIT_BRANCH}:${VERSION_FILE}" 2>/dev/null | tr -d '[:space:]' || true)"
      [ -n "$ver" ] || die "Version file '${VERSION_FILE}' not found or empty on origin/${GIT_BRANCH}"
      if [ "$TRACK_COMMIT" = "1" ]; then
        local sha
        sha="$(git -C "$TARGET_REPO_DIR" rev-parse --short "origin/$GIT_BRANCH")"
        printf '%s+%s\n' "$ver" "$sha"
      else
        printf '%s\n' "$ver"
      fi
      ;;
    *)
      die "Invalid VERSION_SOURCE '$VERSION_SOURCE'. Use: version-file, release, tag, or commit."
      ;;
  esac
}

sanitize_tag() {
  printf '%s' "$1" | tr -c 'A-Za-z0-9_.-' '-'
}

resolve_containerfile() {
  local candidate="$TARGET_REPO_DIR/$CONTAINERFILE"
  if [ -f "$candidate" ]; then
    printf '%s\n' "$candidate"
    return 0
  fi
  for fallback in "$TARGET_REPO_DIR/Containerfile" "$TARGET_REPO_DIR/Dockerfile"; do
    if [ -f "$fallback" ]; then
      printf '%s\n' "$fallback"
      return 0
    fi
  done
  die "Containerfile not found at '$candidate' (or Containerfile / Dockerfile in $TARGET_REPO_DIR)."
}

get_current_version() {
  local version_state_file="$STATE_DIR/${CONTAINER_NAME}.version"
  if [ -f "$version_state_file" ]; then
    cat "$version_state_file"
  fi
}

is_container_running() {
  if ! has_cmd podman; then
    return 1
  fi
  podman ps --filter "name=^${CONTAINER_NAME}$" --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER_NAME"
}

pull_codebase() {
  local target_version="$1"
  require_cmd git
  case "$VERSION_SOURCE" in
    release|tag)
      log_info "Fetching tag '$target_version' from GitHub..."
      run_cmd git -C "$TARGET_REPO_DIR" fetch --tags --force origin
      run_cmd git -C "$TARGET_REPO_DIR" checkout --force "$target_version"
      ;;
    version-file|commit)
      log_info "Pulling latest '$GIT_BRANCH' from GitHub..."
      run_cmd git -C "$TARGET_REPO_DIR" fetch origin "$GIT_BRANCH"
      run_cmd git -C "$TARGET_REPO_DIR" checkout "$GIT_BRANCH"
      run_cmd git -C "$TARGET_REPO_DIR" pull --ff-only origin "$GIT_BRANCH"
      ;;
  esac
}

start_container_with_image() {
  local image_ref="$1"
  local run_args=(
    -d
    --replace
    --name "$CONTAINER_NAME"
    --restart=always
  )
  if [ -n "$APP_PORT" ]; then
    run_args+=(-p "$APP_PORT")
  fi
  if [ -n "$CONTAINER_ENV_FILE" ] && [ -f "$CONTAINER_ENV_FILE" ]; then
    run_args+=(--env-file "$CONTAINER_ENV_FILE")
  fi
  if [ -n "$CONTAINER_VOLUME" ]; then
    run_args+=(-v "$CONTAINER_VOLUME")
  fi

  run_cmd podman run "${run_args[@]}" "$image_ref"
}

verify_container_health() {
  if [ "$DRY_RUN" = "1" ]; then
    return 0
  fi

  sleep 2
  local running
  running="$(podman inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || echo 'false')"
  if [ "$running" != "true" ]; then
    log_error "Container '$CONTAINER_NAME' failed to stay running."
    podman logs --tail 30 "$CONTAINER_NAME" 2>&1 || true
    return 1
  fi

  if [ -n "$HEALTHCHECK_URL" ] && has_cmd curl; then
    local attempt=1
    while [ "$attempt" -le 8 ]; do
      if curl -fsS --max-time 3 "$HEALTHCHECK_URL" >/dev/null 2>&1; then
        log_info "Health check passed: $HEALTHCHECK_URL"
        return 0
      fi
      sleep 2
      attempt=$((attempt + 1))
    done
    log_error "Health check timed out: $HEALTHCHECK_URL"
    podman logs --tail 30 "$CONTAINER_NAME" 2>&1 || true
    return 1
  fi

  return 0
}

main() {
  parse_args "$@"
  [ -d "$TARGET_REPO_DIR" ] || die "Repository directory does not exist: $TARGET_REPO_DIR"

  detect_github_repo
  acquire_lock

  log_info "Checking GitHub ($GITHUB_REPO, source=$VERSION_SOURCE)..."
  local remote_version
  remote_version="$(get_remote_version)"
  [ -n "$remote_version" ] || die "Could not determine remote version from GitHub."

  local current_version
  current_version="$(get_current_version)"

  local running_flag="stopped"
  if is_container_running; then
    running_flag="running"
  fi

  log_info "GitHub version: $remote_version | Local deployed: ${current_version:-none} | Container '$CONTAINER_NAME': $running_flag"

  if [ "$CHECK_ONLY" = "1" ]; then
    if [ "$remote_version" = "$current_version" ]; then
      log_info "Check complete: up to date."
      exit 0
    else
      log_info "Check complete: update available (${current_version:-none} -> $remote_version)."
      exit 0
    fi
  fi

  if [ "$FORCE_UPDATE" != "1" ] && [ "$remote_version" = "$current_version" ] && [ "$running_flag" = "running" ]; then
    log_info "Already running latest version ($remote_version). Nothing to do."
    exit 0
  fi

  if [ "$DRY_RUN" != "1" ]; then
    require_cmd podman
  fi

  local containerfile_path
  containerfile_path="$(resolve_containerfile)"

  local prev_image_id=""
  if [ "$DRY_RUN" != "1" ] && has_cmd podman; then
    prev_image_id="$(podman inspect -f '{{.Image}}' "$CONTAINER_NAME" 2>/dev/null || true)"
  fi

  pull_codebase "$remote_version"

  local safe_tag
  safe_tag="$(sanitize_tag "$remote_version")"
  local versioned_image="${IMAGE_NAME}:${safe_tag}"
  local latest_image="${IMAGE_NAME}:latest"

  log_info "Building Podman image $versioned_image using $containerfile_path..."
  run_cmd podman build \
    --build-arg "APP_VERSION=${remote_version}" \
    --label "org.opencontainers.image.version=${remote_version}" \
    -t "$versioned_image" \
    -t "$latest_image" \
    -f "$containerfile_path" \
    "$TARGET_REPO_DIR"

  log_info "Starting/updating Podman container '$CONTAINER_NAME'..."
  start_container_with_image "$versioned_image"

  if ! verify_container_health; then
    if [ -n "$prev_image_id" ]; then
      log_warn "Rolling back '$CONTAINER_NAME' to previous image $prev_image_id..."
      start_container_with_image "$prev_image_id" || true
    fi
    die "Deployment of version '$remote_version' failed health verification."
  fi

  if [ "$DRY_RUN" != "1" ]; then
    mkdir -p "$STATE_DIR"
    printf '%s\n' "$remote_version" > "$STATE_DIR/${CONTAINER_NAME}.version"
    podman image prune -f >/dev/null 2>&1 || true
  fi

  log_info "Successfully updated '$CONTAINER_NAME' to version $remote_version."
}

main "$@"
