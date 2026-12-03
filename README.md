# Raspberry Pi Tailscale & Global Remote SSH

Set up [Tailscale](https://tailscale.com/) on your Raspberry Pi and Mac so you can deploy code and connect over **Remote SSH from anywhere in the world** without router port forwarding, dynamic DNS, or exposing port 22 to the public internet.

## Contents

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

## Step 2: Install Tailscale & enable Remote SSH on the Pi

Run the Pi setup script on your Raspberry Pi:

```bash
chmod +x scripts/*.sh
./scripts/pi-setup.sh --hostname my-pi
```

- If you do not pass `--auth-key`, Tailscale prints a login URL in the terminal. Open that URL in any browser and sign in with your Tailscale account.
- For headless/unattended setup, generate an auth key in the Tailscale Admin Console and run:
  ```bash
  TS_AUTHKEY="tskey-auth-..." ./scripts/pi-setup.sh --hostname my-pi
  ```
- When it finishes, note the printed **Tailscale IPv4** (`100.x.y.z`) or **Hostname / MagicDNS** name (`my-pi`) and your **SSH User** (e.g. `pi` or `soumil`).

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
2. On each timer tick, `scripts/podman-update.sh` checks GitHub (`VERSION` file by default, or `--source release` / `--source tag` / `--source commit`).
3. When a new version is detected on GitHub, it pulls the code, builds a new Podman image, replaces the running container (`pi-app`), verifies `HEALTHCHECK_URL`, and automatically rolls back to the previous image if the new container fails.

### Triggering an automatic update
1. Bump [`VERSION`](VERSION) (for example `1.0.0` -> `1.0.1`), edit your app under [`podman/app/`](podman/app/) (or point `CONTAINERFILE` / `TARGET_REPO_DIR` in `.env` to your own app), and push to GitHub.
2. Within the timer interval (or immediately with `./scripts/podman-update.sh`), the Pi builds and switches to the new version.
3. Verify the live version:
   ```bash
   curl http://hermes:8080/
   # or on the Pi:
   podman ps
   systemctl --user status podman-updater.timer
   journalctl --user -u podman-updater.service -n 50 --no-pager
   ```
