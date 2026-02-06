#!/usr/bin/env bash
# =============================================================================
# Claude Code Telegram Connector — Installation Script
# (c) 2026 by Ing. F. Weijers, weijers@cyberprofis.de
# Für das Projekt spenden: https://paypal.me/IngWeijers
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/config.env"
BOT_SCRIPT="${SCRIPT_DIR}/claude_telegram_bot.sh"
SERVICE_NAME="claude-telegram-bot"

# =============================================================================
# Colors
# =============================================================================
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# =============================================================================
# Helper functions
# =============================================================================
info()    { printf '%b[*]%b %s\n' "${CYAN}" "${NC}" "$*"; }
success() { printf '%b[+]%b %s\n' "${GREEN}" "${NC}" "$*"; }
warn()    { printf '%b[!]%b %s\n' "${YELLOW}" "${NC}" "$*"; }
error()   { printf '%b[-]%b %s\n' "${RED}" "${NC}" "$*" >&2; }

# =============================================================================
# Banner
# =============================================================================
cat <<'EOF'
╔══════════════════════════════════════════╗
║  Claude Code Telegram Connector          ║
║  Installation Script                     ║
║  (c) 2026 Ing. F. Weijers               ║
╚══════════════════════════════════════════╝
EOF
echo ""

# =============================================================================
# Step 1: Check dependencies
# =============================================================================
info "Checking dependencies..."

missing_deps=()

if ! command -v curl &>/dev/null; then
    missing_deps+=("curl")
fi

if ! command -v jq &>/dev/null; then
    missing_deps+=("jq")
fi

if (( ${#missing_deps[@]} > 0 )); then
    warn "Missing dependencies: ${missing_deps[*]}"
    read -rp "[?] Install missing packages? (y/N): " install_deps
    if [[ "${install_deps}" =~ ^[Yy]$ ]]; then
        info "Installing: ${missing_deps[*]}"
        sudo apt-get update -qq && sudo apt-get install -y -qq "${missing_deps[@]}"
        success "Dependencies installed."
    else
        error "Please install manually: sudo apt install ${missing_deps[*]}"
        exit 1
    fi
else
    success "All dependencies found (curl, jq)."
fi

# =============================================================================
# Step 2: Verify Claude CLI
# =============================================================================
CLAUDE_CLI="${HOME}/.local/bin/claude"
info "Checking Claude CLI..."

if [[ -x "${CLAUDE_CLI}" ]]; then
    local_version=$("${CLAUDE_CLI}" --version 2>/dev/null || echo "unknown")
    success "Claude CLI found: ${CLAUDE_CLI} (${local_version})"
else
    warn "Claude CLI not found at: ${CLAUDE_CLI}"
    read -rp "[?] Enter path to claude CLI (or press Enter to abort): " custom_path
    if [[ -n "${custom_path}" && -x "${custom_path}" ]]; then
        CLAUDE_CLI="${custom_path}"
        success "Using: ${CLAUDE_CLI}"
    else
        error "Claude CLI is required. Install: https://docs.anthropic.com/en/docs/claude-code"
        exit 1
    fi
fi

# =============================================================================
# Step 3: Get Bot Token
# =============================================================================
echo ""
cat <<'EOF'
┌──────────────────────────────────────────┐
│  Telegram Bot Setup                      │
├──────────────────────────────────────────┤
│  1. Open Telegram, search @BotFather     │
│  2. Send /newbot                         │
│  3. Choose a name for your bot           │
│  4. Choose a username (must end in bot)  │
│  5. Copy the API token                   │
└──────────────────────────────────────────┘
EOF
echo ""

BOT_TOKEN=""
while [[ -z "${BOT_TOKEN}" ]]; do
    read -rp "[?] Enter your Bot Token: " BOT_TOKEN

    # Validate token format: numbers:alphanumeric
    if [[ ! "${BOT_TOKEN}" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
        error "Invalid token format. Expected: 123456789:ABCdefGHI..."
        BOT_TOKEN=""
        continue
    fi

    # Test token with getMe
    info "Verifying token..."
    local_response=$(curl -s "https://api.telegram.org/bot${BOT_TOKEN}/getMe" 2>/dev/null) || true
    local_ok=$(echo "${local_response}" | jq -r '.ok // "false"' 2>/dev/null) || local_ok="false"

    if [[ "${local_ok}" != "true" ]]; then
        error "Token verification failed. Check your token and try again."
        BOT_TOKEN=""
    else
        local_botname=$(echo "${local_response}" | jq -r '.result.username // "unknown"' 2>/dev/null) || true
        success "Token verified! Bot: @${local_botname}"
    fi
done

# =============================================================================
# Step 4: Get User ID
# =============================================================================
echo ""
cat <<'EOF'
┌──────────────────────────────────────────┐
│  User ID Setup                           │
├──────────────────────────────────────────┤
│  To get your Telegram User ID:           │
│  1. Open Telegram, search @userinfobot   │
│  2. Start the bot, it will show your ID  │
│  3. Copy the numeric ID                  │
└──────────────────────────────────────────┘
EOF
echo ""

USER_ID=""
while [[ -z "${USER_ID}" ]]; do
    read -rp "[?] Enter your Telegram User ID: " USER_ID

    if [[ ! "${USER_ID}" =~ ^[0-9]+$ ]]; then
        error "Invalid User ID. Must be a number."
        USER_ID=""
    fi
done
success "User ID set: ${USER_ID}"

# =============================================================================
# Step 5: Generate config.env
# =============================================================================
echo ""
info "Generating config.env..."

if [[ -f "${CONFIG_FILE}" ]]; then
    warn "config.env already exists!"
    read -rp "[?] Overwrite? (y/N): " overwrite
    if [[ ! "${overwrite}" =~ ^[Yy]$ ]]; then
        info "Keeping existing config.env."
        # Still update token and user ID if they confirmed
        read -rp "[?] Update BOT_TOKEN and USER_ID in existing config? (y/N): " update_creds
        if [[ "${update_creds}" =~ ^[Yy]$ ]]; then
            sed -i "s|^BOT_TOKEN=.*|BOT_TOKEN=\"${BOT_TOKEN}\"|" "${CONFIG_FILE}"
            sed -i "s|^USER_ID=.*|USER_ID=\"${USER_ID}\"|" "${CONFIG_FILE}"
            success "Credentials updated in config.env."
        fi
        # Skip generation, continue with test
        SKIP_GEN=true
    fi
fi

if [[ "${SKIP_GEN:-false}" != "true" ]]; then
    cat > "${CONFIG_FILE}" <<CONFIGEOF
# =============================================================================
# Claude Code Telegram Connector — Configuration
# (c) 2026 by Ing. F. Weijers, weijers@cyberprofis.de
# Generated by install.sh on $(date '+%Y-%m-%d %H:%M:%S')
# =============================================================================

# --- Telegram Settings ---
BOT_TOKEN="${BOT_TOKEN}"
USER_ID="${USER_ID}"

# --- Claude CLI Settings ---
CLAUDE_CLI="${CLAUDE_CLI}"
MODEL="sonnet"
TIMEOUT=120
MAX_BUDGET="1.00"

# --- Polling Settings ---
POLLING_TIMEOUT=30
POLLING_ACTIVE=2

# --- File Settings ---
WORK_DIR="\${HOME}/telegram_workdir"
MAX_UPLOAD_SIZE=20971520

# --- Logging ---
LOG_FILE="${SCRIPT_DIR}/bot.log"

# --- Retry Settings ---
RETRY_MAX=3
RETRY_DELAY=2
CONFIGEOF

    chmod 600 "${CONFIG_FILE}"
    success "config.env created (permissions: 600)."
fi

# =============================================================================
# Step 6: Send test message
# =============================================================================
echo ""
read -rp "[?] Send a test message to verify? (Y/n): " send_test
if [[ ! "${send_test}" =~ ^[Nn]$ ]]; then
    info "Sending test message..."
    test_msg="[+] Claude Code Telegram Connector installed successfully!%0A[*] Use /start to begin."
    test_response=$(curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage?chat_id=${USER_ID}&text=${test_msg}" 2>/dev/null) || true
    test_ok=$(echo "${test_response}" | jq -r '.ok // "false"' 2>/dev/null) || test_ok="false"

    if [[ "${test_ok}" == "true" ]]; then
        success "Test message sent! Check your Telegram."
    else
        warn "Test message failed. Make sure you've started the bot first (/start in Telegram)."
        warn "You may need to send /start to the bot before it can message you."
    fi
fi

# =============================================================================
# Step 7: systemd user service (optional)
# =============================================================================
echo ""
read -rp "[?] Create systemd user service for auto-start? (y/N): " create_service
if [[ "${create_service}" =~ ^[Yy]$ ]]; then
    SERVICE_DIR="${HOME}/.config/systemd/user"
    mkdir -p "${SERVICE_DIR}"

    cat > "${SERVICE_DIR}/${SERVICE_NAME}.service" <<SERVICEEOF
[Unit]
Description=Claude Code Telegram Connector
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/env bash ${BOT_SCRIPT}
WorkingDirectory=${SCRIPT_DIR}
Restart=on-failure
RestartSec=10
StandardOutput=journal
StandardError=journal
Environment=HOME=${HOME}
Environment=PATH=${HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin

[Install]
WantedBy=default.target
SERVICEEOF

    systemctl --user daemon-reload
    systemctl --user enable "${SERVICE_NAME}.service"
    success "systemd user service created and enabled."
    info "Start with: systemctl --user start ${SERVICE_NAME}"
    info "Status:     systemctl --user status ${SERVICE_NAME}"
    info "Logs:       journalctl --user -u ${SERVICE_NAME} -f"

    read -rp "[?] Start the bot now? (Y/n): " start_now
    if [[ ! "${start_now}" =~ ^[Nn]$ ]]; then
        systemctl --user start "${SERVICE_NAME}.service"
        sleep 2
        if systemctl --user is-active --quiet "${SERVICE_NAME}.service"; then
            success "Bot is running!"
        else
            warn "Bot may have failed to start. Check: journalctl --user -u ${SERVICE_NAME} -f"
        fi
    fi
else
    info "Skipping systemd setup."
    info "Start manually: ./claude_telegram_bot.sh"
fi

# =============================================================================
# Done
# =============================================================================
echo ""
cat <<'EOF'
╔══════════════════════════════════════════╗
║  Installation Complete!                  ║
╠══════════════════════════════════════════╣
║                                          ║
║  Start bot:                              ║
║    ./claude_telegram_bot.sh              ║
║                                          ║
║  Or with systemd:                        ║
║    systemctl --user start                ║
║      claude-telegram-bot                 ║
║                                          ║
╚══════════════════════════════════════════╝
EOF
