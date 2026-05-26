# AI Chief of Staff

A personal AI agent that responds to your WhatsApp messages using Claude. Runs on any Linux server. Sends you automated morning briefings, block check-ins, and deadline alerts on cron.

**What it does:**
- Responds to your WhatsApp messages with Claude (your full context, tools, calendar, etc.)
- Transcribes voice notes via OpenAI Whisper
- Sends a morning briefing every day at 7 AM
- Checks in after every work block to ask what you shipped
- Escalates on Wednesday nights if your weekly deliverable isn't done

---

## Prerequisites

Before you start, you need:

1. **A Linux server** — DigitalOcean Droplet, AWS EC2, any VPS. Ubuntu 22.04+ recommended.
2. **A Claude Max subscription** (or higher) — the agent runs Claude Code CLI, which requires a subscription.
3. **A dedicated WhatsApp number** — this CANNOT be your personal number. Options:
   - A second SIM / cheap prepaid
   - A virtual number (Google Voice, Twilio, etc.)
   - An old phone you can dedicate to it
4. **Node.js v18+** — install via [NodeSource](https://github.com/nodesource/distributions)
5. **Claude Code CLI** — install from [claude.ai/code](https://claude.ai/code), then run `claude login`
6. **ffmpeg** (optional) — for voice note transcription: `apt install ffmpeg`

---

## Install

```bash
git clone https://github.com/ana-francoo/ai-chief-of-staff.git
cd ai-chief-of-staff
chmod +x install.sh
./install.sh
```

The installer walks you through everything interactively:

```
[1/7] Checking prerequisites
[2/7] Configuration
  → Agent's WhatsApp number (digits only, with country code): 12226667777
  → YOUR WhatsApp number (digits only, with country code): 15551234567
  → Anthropic API key (press Enter to use claude CLI auth):
  → Enable voice note transcription? [y/N]: y
  → OpenAI API key: sk-proj-...
  → Your timezone: America/Toronto
[3/7] Personalizing your agent (CLAUDE.md)
  → Your name: Alex
  → Your #1 goal right now: launch my startup
  → Your city (for weather): San Francisco
[4/7] Installing agent
[5/7] Setting up agent service
  → Set up systemd service? [Y/n]: y
[6/7] Scheduling automated check-ins
  → Set up cron jobs for automated messages? [Y/n]: y
[7/7] WhatsApp pairing
  → Start the agent now and show the QR code? [Y/n]: y
```

---

## Customizing Your Agent

The core of the agent is `CLAUDE.md` — a plain text file that acts as the system prompt. It defines who you are, what you're building, and how the agent should behave.

```bash
nano ~/.ai-chief-of-staff/CLAUDE.md
```

Edit it to add:
- Your current projects and their goals
- Your weekly schedule and priorities
- Rules for how the agent should communicate with you
- Context about yourself that helps the agent give better advice

The starter template from install is just a starting point. The more context you add, the better the agent gets.

---

## How It Works

```
Your WhatsApp ──→ Baileys (WA Web) ──→ agent.mjs ──→ claude CLI ──→ response back
                                           ↑
                              cron scripts (morning, check-in, etc.)
                              fire HTTP POST to :3001/trigger
```

- **`agent/agent.mjs`** — the WhatsApp bridge. Connects via Baileys (WhatsApp Web protocol), routes messages to Claude, returns responses.
- **`scripts/`** — shell scripts triggered by cron that POST prompts to the agent's internal HTTP server.
- **`CLAUDE.md`** — your system prompt. Claude reads this on every message.
- **`.env`** — your config: phone numbers, API keys, working directory.

---

## Managing the Agent

**View logs:**
```bash
journalctl --user -u ai-chief-of-staff -f
```

**Restart:**
```bash
systemctl --user restart ai-chief-of-staff
```

**Re-pair WhatsApp (after logout):**
```bash
rm -rf ~/.ai-chief-of-staff/.agent-auth
systemctl --user restart ai-chief-of-staff
journalctl --user -u ai-chief-of-staff -f  # watch for QR link
```

**Clear conversation history:**
Send `clear history` or `new task` to the agent via WhatsApp.

---

## Automated Messages

The installer sets up three cron jobs:

| Job | When | What it does |
|-----|------|------|
| `morning_ignition` | 7:00 AM daily | Morning briefing: priorities, deadlines, weather, motivation |
| `block_checkin` | Every 2 hours, 9AM–11PM | Asks what you shipped in the last block |
| `wednesday_check` | Wed 6:00 PM | Checks if your weekly deliverable is on track |

All timings use your local timezone (set during install).

To customize the content of these messages, edit the `SYSTEM: morning_ignition`, `SYSTEM: block_checkin`, and `SYSTEM: wednesday_check` sections in your `CLAUDE.md`.

---

## Security

- The WhatsApp bridge only listens on `127.0.0.1` — not reachable from the internet.
- Only `ALLOWED_NUMBER` can trigger the agent — all other senders are silently ignored.
- Your `.env` file is chmod 600 (owner-only).

**Recommended server hardening:**
```bash
# Disable root SSH login
echo "PermitRootLogin no" >> /etc/ssh/sshd_config
systemctl restart sshd

# Create a non-root user
adduser ana
usermod -aG sudo ana

# Switch to key-based SSH auth (add your public key to ~/.ssh/authorized_keys first)
echo "PasswordAuthentication no" >> /etc/ssh/sshd_config
systemctl restart sshd
```

---

## Uninstall

```bash
systemctl --user stop ai-chief-of-staff
systemctl --user disable ai-chief-of-staff
rm -rf ~/.ai-chief-of-staff
crontab -e  # remove the ai-chief-of-staff lines
```

---

## License

MIT
