#!/usr/bin/env bash
# =============================================================================
# Claude Code Telegram Connector — Uninstallation Script
# (c) 2026 by Ing. F. Weijers, weijers@cyberprofis.de
# Für das Projekt spenden: https://paypal.me/IngWeijers
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVICE_NAME="claude-telegram-bot"
SERVICE_FILE="${HOME}/.config/systemd/user/${SERVICE_NAME}.service"
CONFIG_FILE="${SCRIPT_DIR}/config.env"
LOG_FILE="${SCRIPT_DIR}/bot.log"

# =============================================================================
# Colors
# =============================================================================
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()    { printf '%b[*]%b %s\n' "${CYAN}" "${NC}" "$*"; }
success() { printf '%b[+]%b %s\n' "${GREEN}" "${NC}" "$*"; }
warn()    { printf '%b[!]%b %s\n' "${YELLOW}" "${NC}" "$*"; }

# =============================================================================
# Banner
# =============================================================================
cat <<'EOF'
╔══════════════════════════════════════════╗
║  Claude Code Telegram Connector          ║
║  Uninstallation                          ║
╚══════════════════════════════════════════╝
EOF
echo ""

# =============================================================================
# Step 1: Stop and disable systemd service
# =============================================================================
if [[ -f "${SERVICE_FILE}" ]]; then
    info "Stopping systemd service..."
    systemctl --user stop "${SERVICE_NAME}.service" 2>/dev/null || true
    systemctl --user disable "${SERVICE_NAME}.service" 2>/dev/null || true
    rm -f "${SERVICE_FILE}"
    systemctl --user daemon-reload 2>/dev/null || true
    success "systemd service removed."
else
    info "No systemd service found."
fi

# =============================================================================
# Step 2: Kill running bot processes
# =============================================================================
if pgrep -f "claude_telegram_bot.sh" >/dev/null 2>&1; then
    info "Stopping running bot process..."
    pkill -f "claude_telegram_bot.sh" 2>/dev/null || true
    success "Bot process stopped."
fi

# =============================================================================
# Step 3: Optional cleanup
# =============================================================================
echo ""

# Config file
if [[ -f "${CONFIG_FILE}" ]]; then
    read -rp "[?] Delete config.env (contains your bot token)? (y/N): " del_config
    if [[ "${del_config}" =~ ^[Yy]$ ]]; then
        rm -f "${CONFIG_FILE}"
        success "config.env deleted."
    else
        info "config.env kept."
    fi
fi

# Log file
if [[ -f "${LOG_FILE}" ]]; then
    read -rp "[?] Delete log file? (y/N): " del_log
    if [[ "${del_log}" =~ ^[Yy]$ ]]; then
        rm -f "${LOG_FILE}"
        success "Log file deleted."
    else
        info "Log file kept."
    fi
fi

# Work directory
WORK_DIR="${HOME}/telegram_workdir"
if [[ -d "${WORK_DIR}" ]]; then
    local_count=$(find "${WORK_DIR}" -type f 2>/dev/null | wc -l)
    read -rp "[?] Delete work directory ${WORK_DIR} (${local_count} files)? (y/N): " del_workdir
    if [[ "${del_workdir}" =~ ^[Yy]$ ]]; then
        rm -rf "${WORK_DIR}"
        success "Work directory deleted."
    else
        info "Work directory kept."
    fi
fi

# =============================================================================
# Done
# =============================================================================
echo ""
success "Uninstallation complete."
info "Project directory preserved: ${SCRIPT_DIR}"
info "To fully remove, delete: rm -rf ${SCRIPT_DIR}"
