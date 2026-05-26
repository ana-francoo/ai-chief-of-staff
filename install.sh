#!/usr/bin/env bash
set -euo pipefail

# ─────────────────────────────────────────────
#   AI Chief of Staff — Interactive Installer
# ─────────────────────────────────────────────

RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; DIM='\033[2m'; NC='\033[0m'

INSTALL_DIR="${HOME}/.ai-chief-of-staff"
CONFIG_FILE="${INSTALL_DIR}/.env"
SERVICE_NAME="ai-chief-of-staff"

print_banner() {
  echo ""
  echo -e "${CYAN}${BOLD}"
  echo "  ┌─────────────────────────────────────┐"
  echo "  │   AI Chief of Staff  ·  Installer   │"
  echo "  │   Claude × WhatsApp personal agent  │"
  echo "  └─────────────────────────────────────┘"
  echo -e "${NC}"
}

step() { echo -e "\n${CYAN}${BOLD}[$1]${NC} $2"; }
ok()   { echo -e "  ${GREEN}✓${NC} $1"; }
warn() { echo -e "  ${YELLOW}⚠${NC}  $1"; }
die()  { echo -e "\n${RED}✗ $1${NC}\n"; exit 1; }
hr()   { echo -e "${DIM}──────────────────────────────────────────────${NC}"; }

ask() {
  # ask <varname> <prompt> [default]
  local var="$1" prompt="$2" default="${3:-}"
  local display_default=""
  [[ -n "$default" ]] && display_default=" ${DIM}[${default}]${NC}"
  printf "  ${BOLD}→${NC} ${prompt}${display_default}: "
  read -r input
  if [[ -z "$input" && -n "$default" ]]; then
    printf -v "$var" "%s" "$default"
  else
    printf -v "$var" "%s" "$input"
  fi
}

ask_secret() {
  local var="$1" prompt="$2"
  printf "  ${BOLD}→${NC} ${prompt}: "
  read -rs input; echo ""
  printf -v "$var" "%s" "$input"
}

confirm() {
  # confirm <prompt> — returns 0 for yes, 1 for no
  printf "  ${BOLD}→${NC} $1 ${DIM}[Y/n]${NC}: "
  read -r ans
  [[ -z "$ans" || "$ans" =~ ^[Yy] ]]
}

confirm_no() {
  printf "  ${BOLD}→${NC} $1 ${DIM}[y/N]${NC}: "
  read -r ans
  [[ "$ans" =~ ^[Yy] ]]
}

spinner() {
  local pid=$1 msg=$2
  local spin='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
  local i=0
  while kill -0 "$pid" 2>/dev/null; do
    printf "\r  ${CYAN}${spin:$((i % ${#spin})):1}${NC}  $msg"
    i=$((i + 1)); sleep 0.1
  done
  printf "\r"; wait "$pid"
}

# ─── 0. Banner ────────────────────────────────
print_banner
echo -e "${DIM}This installer sets up a personal AI agent that responds to your WhatsApp"
echo -e "messages using Claude. It runs on any Linux server (DigitalOcean, AWS, etc.)${NC}"
echo ""
hr

# ─── 1. Prerequisites ────────────────────────
step "1/7" "Checking prerequisites"

MISSING=()
command -v node   >/dev/null 2>&1 || MISSING+=("node (v18+)")
command -v npm    >/dev/null 2>&1 || MISSING+=("npm")
command -v claude >/dev/null 2>&1 || MISSING+=("claude (Claude Code CLI)")
command -v ffmpeg >/dev/null 2>&1 || warn "ffmpeg not found — voice note transcription will be disabled"
command -v crontab >/dev/null 2>&1 || MISSING+=("cron")

if [[ ${#MISSING[@]} -gt 0 ]]; then
  echo ""
  echo -e "${RED}Missing required tools:${NC}"
  for m in "${MISSING[@]}"; do echo "    • $m"; done
  echo ""
  echo -e "${DIM}Install guide:"
  echo "  Node.js:     https://nodejs.org  (or: curl -fsSL https://deb.nodesource.com/setup_20.x | bash -)"
  echo "  Claude Code: https://claude.ai/code  (requires Claude Max subscription)"
  echo -e "  ffmpeg:      apt install ffmpeg  (optional — for voice notes)${NC}"
  die "Please install the above and re-run this script."
fi

NODE_VER=$(node -e "process.exit(parseInt(process.versions.node) < 18 ? 1 : 0)" 2>&1) || \
  die "Node.js v18+ required. Found: $(node --version)"

ok "Node.js $(node --version)"
ok "npm $(npm --version)"
ok "Claude Code $(claude --version 2>/dev/null || echo '(found)')"
command -v ffmpeg >/dev/null 2>&1 && ok "ffmpeg (voice notes enabled)"

# ─── 2. Configuration ────────────────────────
step "2/7" "Configuration"
echo -e "${DIM}  We'll ask a few questions to personalize your agent.${NC}\n"

echo -e "  ${BOLD}Phone Numbers${NC}"
echo -e "  ${DIM}You need a DEDICATED WhatsApp number for the agent."
echo -e "  This cannot be your personal number. Options:"
echo -e "    • A second SIM / cheap prepaid number"
echo -e "    • A virtual number (Google Voice, Twilio, etc.)${NC}"
echo ""
ask THROWAWAY_NUMBER "Agent's WhatsApp number (digits only, with country code, e.g. 12226667777)"
[[ -z "$THROWAWAY_NUMBER" ]] && die "Agent phone number is required."
[[ ! "$THROWAWAY_NUMBER" =~ ^[0-9]{7,15}$ ]] && die "Invalid phone number — digits only, 7-15 chars."

ask ALLOWED_NUMBER   "YOUR WhatsApp number (digits only, with country code, e.g. 15551234567)"
[[ -z "$ALLOWED_NUMBER" ]] && die "Your phone number is required."
[[ ! "$ALLOWED_NUMBER" =~ ^[0-9]{7,15}$ ]] && die "Invalid phone number."

echo ""
echo -e "  ${BOLD}API Keys${NC}"
ask_secret ANTHROPIC_API_KEY "Anthropic API key (from console.anthropic.com — or press Enter to use claude CLI auth)"

echo ""
echo -e "  ${BOLD}Optional: Voice Note Transcription${NC}"
echo -e "  ${DIM}Uses OpenAI Whisper to transcribe voice messages you send to the agent.${NC}"
OPENAI_API_KEY=""
if command -v ffmpeg >/dev/null 2>&1; then
  if confirm_no "Enable voice note transcription? (requires OpenAI API key)"; then
    ask_secret OPENAI_API_KEY "OpenAI API key"
  fi
fi

echo ""
echo -e "  ${BOLD}Timezone${NC}"
DETECTED_TZ=$(timedatectl show --property=Timezone --value 2>/dev/null || echo "UTC")
ask AGENT_TZ "Your timezone for scheduled messages" "$DETECTED_TZ"

echo ""
echo -e "  ${BOLD}Install Location${NC}"
ask INSTALL_DIR "Install directory" "$INSTALL_DIR"
mkdir -p "$INSTALL_DIR"

# ─── 3. CLAUDE.md Setup ──────────────────────
step "3/7" "Personalizing your agent (CLAUDE.md)"
echo -e "${DIM}  CLAUDE.md is the system prompt — it defines your agent's goals, schedule,"
echo -e "  personality, and rules. You can edit it anytime after install.${NC}\n"

CLAUDE_MD_PATH="${INSTALL_DIR}/CLAUDE.md"

if [[ -f "$CLAUDE_MD_PATH" ]]; then
  warn "CLAUDE.md already exists at ${INSTALL_DIR}/CLAUDE.md"
  if ! confirm "Overwrite with the starter template?"; then
    ok "Keeping existing CLAUDE.md"
    SKIP_CLAUDE_MD=1
  fi
fi

if [[ "${SKIP_CLAUDE_MD:-0}" != "1" ]]; then
  ask USER_NAME   "Your name"              "Alex"
  ask USER_GOAL   "Your #1 goal right now" "launch my startup"
  ask USER_CITY   "Your city (for weather)" "San Francisco"

  # Write starter CLAUDE.md from template
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  TEMPLATE="${SCRIPT_DIR}/templates/CLAUDE.md.template"
  if [[ -f "$TEMPLATE" ]]; then
    sed \
      -e "s/{{USER_NAME}}/${USER_NAME}/g" \
      -e "s/{{USER_GOAL}}/${USER_GOAL}/g" \
      -e "s/{{USER_CITY}}/${USER_CITY}/g" \
      "$TEMPLATE" > "$CLAUDE_MD_PATH"
    ok "CLAUDE.md written — edit it at ${CLAUDE_MD_PATH} to customize your agent"
  else
    warn "Template not found — writing minimal CLAUDE.md"
    cat > "$CLAUDE_MD_PATH" <<EOF
# Agent Context

You are ${USER_NAME}'s personal AI chief of staff, responding via WhatsApp.
Keep responses concise — I read on my phone.
My #1 goal right now: ${USER_GOAL}

## Rules
- Bold = single asterisks: *like this*
- Never use markdown tables or headers
- Keep it how a real person texts
EOF
  fi
fi

# ─── 4. Install Agent ────────────────────────
step "4/7" "Installing agent"

AGENT_DIR="${INSTALL_DIR}/agent"
mkdir -p "$AGENT_DIR"

# Copy agent files
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cp "${SCRIPT_DIR}/agent/agent.mjs"    "$AGENT_DIR/"
cp "${SCRIPT_DIR}/agent/package.json" "$AGENT_DIR/"

echo -e "  Installing npm dependencies..."
(cd "$AGENT_DIR" && npm install --silent) &
spinner $! "npm install"
ok "Dependencies installed"

# Write .env
cat > "$CONFIG_FILE" <<EOF
# AI Chief of Staff — Environment Config
# Generated by install.sh — edit freely

THROWAWAY_NUMBER=${THROWAWAY_NUMBER}
ALLOWED_NUMBER=${ALLOWED_NUMBER}
WORKING_DIR=${INSTALL_DIR}
EOF
[[ -n "$ANTHROPIC_API_KEY" ]] && echo "ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY}" >> "$CONFIG_FILE"
[[ -n "$OPENAI_API_KEY"    ]] && echo "OPENAI_API_KEY=${OPENAI_API_KEY}"       >> "$CONFIG_FILE"
chmod 600 "$CONFIG_FILE"
ok ".env written (permissions: 600)"

# Copy scripts
SCRIPTS_DIR="${INSTALL_DIR}/scripts"
mkdir -p "$SCRIPTS_DIR"
cp "${SCRIPT_DIR}/scripts/"*.sh "$SCRIPTS_DIR/"
chmod +x "$SCRIPTS_DIR/"*.sh
# Patch scripts to use install dir
for f in "$SCRIPTS_DIR"/*.sh; do
  sed -i "s|INSTALL_DIR_PLACEHOLDER|${INSTALL_DIR}|g" "$f"
done
ok "Scripts installed"

# ─── 5. Systemd Service ──────────────────────
step "5/7" "Setting up agent service"

WANTS_SYSTEMD=0
if command -v systemctl >/dev/null 2>&1; then
  if confirm "Set up systemd service? (auto-start on boot, auto-restart on crash)"; then
    WANTS_SYSTEMD=1
  fi
fi

if [[ $WANTS_SYSTEMD -eq 1 ]]; then
  SERVICE_FILE="${HOME}/.config/systemd/user/${SERVICE_NAME}.service"
  mkdir -p "${HOME}/.config/systemd/user"
  cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=AI Chief of Staff — WhatsApp Agent
After=network.target

[Service]
Type=simple
WorkingDirectory=${AGENT_DIR}
EnvironmentFile=${CONFIG_FILE}
ExecStart=$(command -v node) ${AGENT_DIR}/agent.mjs
Restart=on-failure
RestartSec=5
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=default.target
EOF
  systemctl --user daemon-reload
  systemctl --user enable "${SERVICE_NAME}" 2>/dev/null || true
  ok "Service installed: ${SERVICE_NAME}"
  ok "Start with: systemctl --user start ${SERVICE_NAME}"
  ok "Logs:       journalctl --user -u ${SERVICE_NAME} -f"
else
  # Write run script
  RUN_SCRIPT="${INSTALL_DIR}/run.sh"
  cat > "$RUN_SCRIPT" <<'RUNEOF'
#!/usr/bin/env bash
INSTALL_DIR="$(dirname "$0")"
set -a; source "${INSTALL_DIR}/.env"; set +a
exec node "${INSTALL_DIR}/agent/agent.mjs"
RUNEOF
  chmod +x "$RUN_SCRIPT"
  ok "Run manually with: ${INSTALL_DIR}/run.sh"
fi

# ─── 6. Cron Jobs ────────────────────────────
step "6/7" "Scheduling automated check-ins"
echo -e "${DIM}  The agent can send you morning briefings, block check-ins, and weekly reviews"
echo -e "  automatically via cron.${NC}\n"

WANTS_CRON=0
if confirm "Set up cron jobs for automated messages?"; then
  WANTS_CRON=1
fi

if [[ $WANTS_CRON -eq 1 ]]; then
  CRON_TMP=$(mktemp)
  crontab -l 2>/dev/null > "$CRON_TMP" || true

  # Remove old entries
  grep -v "ai-chief-of-staff" "$CRON_TMP" > "${CRON_TMP}.clean" && mv "${CRON_TMP}.clean" "$CRON_TMP" || true

  cat >> "$CRON_TMP" <<EOF

# AI Chief of Staff
SHELL=/bin/bash
TZ=${AGENT_TZ}
# Morning ignition — 7:00 AM daily
0 7 * * * ${SCRIPTS_DIR}/morning_ignition.sh
# Block check-ins — every 2 hours, 9AM–11PM
0 9,11,13,15,17,19,21,23 * * * ${SCRIPTS_DIR}/block_checkin.sh
# Wednesday video deadline check — 6:00 PM
0 18 * * 3 ${SCRIPTS_DIR}/wednesday_check.sh
EOF

  crontab "$CRON_TMP"
  rm "$CRON_TMP"
  ok "Cron jobs installed (morning ignition, block check-ins, wednesday check)"
fi

# ─── 7. WhatsApp Pairing ─────────────────────
step "7/7" "WhatsApp pairing"
echo ""
echo -e "${DIM}  To connect the agent to WhatsApp, you'll need to scan a QR code."
echo -e "  This links the agent's phone number to WhatsApp Web.${NC}"
echo ""

if confirm "Start the agent now and show the QR code?"; then
  echo ""
  echo -e "  ${YELLOW}Starting agent — scan the QR code with your agent's WhatsApp number${NC}"
  echo -e "  ${DIM}(The QR link will appear below — open it on your phone or desktop)${NC}"
  echo ""
  if [[ $WANTS_SYSTEMD -eq 1 ]]; then
    systemctl --user start "${SERVICE_NAME}" 2>/dev/null || true
    echo -e "  ${DIM}Watching logs for QR code... (Ctrl+C when done)${NC}\n"
    journalctl --user -u "${SERVICE_NAME}" -f --no-pager 2>/dev/null || \
      journalctl -u "${SERVICE_NAME}" -f --no-pager
  else
    set -a; source "$CONFIG_FILE"; set +a
    node "${AGENT_DIR}/agent.mjs" &
    AGENT_PID=$!
    trap "kill $AGENT_PID 2>/dev/null; echo ''" EXIT
    echo -e "  ${DIM}Agent running (PID $AGENT_PID) — Ctrl+C when paired${NC}\n"
    wait $AGENT_PID || true
  fi
else
  echo ""
  echo -e "  Pair later with:"
  if [[ $WANTS_SYSTEMD -eq 1 ]]; then
    echo -e "    ${BOLD}systemctl --user start ${SERVICE_NAME}${NC}"
    echo -e "    journalctl --user -u ${SERVICE_NAME} -f"
  else
    echo -e "    ${BOLD}${INSTALL_DIR}/run.sh${NC}"
  fi
fi

# ─── Done ─────────────────────────────────────
echo ""
hr
echo -e "${GREEN}${BOLD}  Agent installed successfully!${NC}"
echo ""
echo -e "  ${BOLD}Next steps:${NC}"
echo -e "    1. Edit your system prompt: ${CYAN}${INSTALL_DIR}/CLAUDE.md${NC}"
echo -e "    2. Edit your config:        ${CYAN}${INSTALL_DIR}/.env${NC}"
echo -e "    3. Message the agent's number from your WhatsApp to test"
echo ""
echo -e "  ${DIM}Docs + support: https://github.com/ana-francoo/ai-chief-of-staff${NC}"
hr
echo ""
