# Raspberry Pi Tailscale & Global Remote SSH

Set up [Tailscale](https://tailscale.com/) on your Raspberry Pi and Mac so you can deploy code and connect over **Remote SSH from anywhere in the world** without router port forwarding, dynamic DNS, or exposing port 22 to the public internet.

## Contents

- [`scripts/pi-setup.sh`](scripts/pi-setup.sh) — Installs Tailscale on the Raspberry Pi, enables `tailscaled`, turns on **Tailscale SSH** (`--ssh`), ensures `openssh-server` is running with keepalive settings, and prints your Pi's Tailscale IP and MagicDNS name.
- [`scripts/mac-setup.sh`](scripts/mac-setup.sh) — Checks/installs Tailscale on macOS (`brew install --cask tailscale`) and writes an idempotent `Host` entry into `~/.ssh/config` for terminal SSH and VS Code / Antigravity Remote-SSH.
- [`scripts/deploy.sh`](scripts/deploy.sh) — Deploys code from your Mac to the Pi over Tailscale (`rsync` push mode) or updates the repo directly on the Pi (`git pull` pull mode), with optional post-deploy commands.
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
