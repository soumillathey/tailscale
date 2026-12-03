# Raspberry Pi Tailscale + Podman Auto-Deploy & Global Remote SSH

Set up [Tailscale](https://tailscale.com/) and rootless [Podman](https://podman.io/) on your Raspberry Pi in one step so you can connect via **Remote SSH from anywhere in the world** (zero port forwarding) and **automatically rebuild & update your containerized app** whenever you push new code or bump [`VERSION`](VERSION) on GitHub.

## Contents

- [`scripts/setup.sh`](scripts/setup.sh) — **Unified Pi setup**: runs both Tailscale + Remote SSH (`pi-setup.sh`) and Podman + GitHub auto-updater (`podman-setup.sh`) in one command.
- [`scripts/pi-setup.sh`](scripts/pi-setup.sh) — Installs Tailscale on the Raspberry Pi, enables `tailscaled`, turns on **Tailscale SSH** (`--ssh`), ensures `openssh-server` is running with keepalive settings, and prints your Pi's Tailscale IP and MagicDNS name.
- [`scripts/mac-setup.sh`](scripts/mac-setup.sh) — Checks/installs Tailscale on macOS (`brew install --cask tailscale`) and writes an idempotent `Host` entry into `~/.ssh/config` for terminal SSH and VS Code / Antigravity Remote-SSH.
- [`scripts/deploy.sh`](scripts/deploy.sh) — Deploys code from your Mac to the Pi over Tailscale (`rsync` push mode) or updates the repo directly on the Pi (`git pull` pull mode), with optional post-deploy commands.
- [`scripts/podman-setup.sh`](scripts/podman-setup.sh) — Installs rootless Podman on the Raspberry Pi and sets up a `systemd` user timer that periodically checks GitHub for new versions.
- [`scripts/podman-update.sh`](scripts/podman-update.sh) — Checks the GitHub version (`VERSION` file, GitHub Release, Git tag, or commit), pulls updated code, rebuilds the Podman image, swaps the running container, and rolls back automatically if health checks fail.
- [`podman/Containerfile`](podman/Containerfile) & [`podman/app/server.py`](podman/app/server.py) — Example containerized service with `/health` check and version reporting from [`VERSION`](VERSION).
- [`.env.example`](.env.example) — Optional configuration template (copy to `.env` if you want defaults saved locally).

---

## Step 1: Pull this repo onto your Raspberry Pi

Push this folder to your Git remote (GitHub/GitLab/etc.), then on your Raspberry Pi (locally or over LAN SSH) clone or pull it:

```bash
git clone <your-repo-url> ~/tailscale
cd ~/tailscale
```

If you already cloned it earlier:

```bash
cd ~/tailscale && git pull --ff-only
```

---

## Step 2: Unified Pi Setup (Tailscale + Remote SSH + Podman)

Run the single combined setup script on your Raspberry Pi:

```bash
chmod +x scripts/*.sh
./scripts/setup.sh --hostname hermes --interval 5min
```

- For headless Tailscale setup without opening a login URL on the Pi, pass `TS_AUTHKEY`:
  ```bash
  TS_AUTHKEY="tskey-auth-..." ./scripts/setup.sh --hostname hermes --interval 5min
  ```
- You can also run each part independently (`./scripts/pi-setup.sh` or `./scripts/podman-setup.sh`), or pass `--skip-tailscale` / `--skip-podman` to `setup.sh`.
- When it finishes, note the printed **Tailscale IPv4** (`100.x.y.z`), **Hostname / MagicDNS** (`hermes`), and **Podman app URL** (`http://hermes:8080/`).

---

## Step 3: Set up Tailscale & Remote-SSH on your Mac

On your Mac, run:

```bash
chmod +x scripts/*.sh
./scripts/mac-setup.sh --pi-host my-pi --pi-user <your-pi-username>
```

- If Tailscale isn't installed on your Mac yet, the script installs `Tailscale.app` via Homebrew and opens it so you can sign in with the **same Tailscale account**.
- It safely backs up `~/.ssh/config` and adds a `Host pi-remote` entry configured with keepalive settings for stable global SSH connections.

---

## Step 4: Connect globally (from any Wi-Fi, hotspot, or network)

No port forwarding needed. From anywhere in the world:

- **Terminal SSH:**
  ```bash
  ssh pi-remote
  ```
- **VS Code / Antigravity Remote-SSH:**
  1. Open Command Palette (`Cmd+Shift+P`).
  2. Run **Remote-SSH: Connect to Host...**.
  3. Select **`pi-remote`**.

---

## Step 5: Deploy your code updates

- **From your Mac (push over Tailscale SSH):**
  ```bash
  ./scripts/deploy.sh --target pi-remote --remote-dir ~/my-app
  ```
- **On the Pi (pull from Git):**
  ```bash
  ./scripts/deploy.sh --mode pull
  ```
- Add `--post-deploy "sudo systemctl restart my-service"` (or configure `POST_DEPLOY_CMD` in `.env`) to automatically restart your app after deploying.
- Use `--dry-run` on any script to preview every command before executing it.

---

## Step 6: Automatic GitHub-versioned updates on the Pi with Podman

Run this once on your Raspberry Pi (`prototype@hermes`) inside the repo:

```bash
cd ~/tailscale-setup && git pull --ff-only
chmod +x scripts/*.sh
./scripts/podman-setup.sh --interval 5min
```

What this sets up:
1. Installs rootless `podman` and configures `systemd` user linger + `podman-updater.timer` (runs every `5min` by default).
2. On each timer tick, `scripts/podman-update.sh` checks GitHub (`VERSION` + commit SHA by default via `TRACK_COMMIT=1`, or `--source release` / `--source tag` / `--source commit`).
3. When a new version or commit is pushed to GitHub, it pulls the code, builds a new Podman image, replaces the running container (`pi-app`), verifies `HEALTHCHECK_URL`, and automatically rolls back to the previous image if the new container fails.

### Triggering an automatic update
1. Edit your app under [`podman/app/`](podman/app/) (optionally bump [`VERSION`](VERSION), though any `git push` triggers an update automatically), and push to GitHub.
2. Within the timer interval (or immediately with `./scripts/podman-update.sh`), the Pi builds and switches to the new version.
3. Verify the live version:
   ```bash
   curl http://hermes:8080/
   # or on the Pi:
   podman ps
   systemctl --user status podman-updater.timer
   journalctl --user -u podman-updater.service -n 50 --no-pager
   ```
