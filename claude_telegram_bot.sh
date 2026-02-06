#!/usr/bin/env bash
# =============================================================================
# Claude Code Telegram Connector — Telegram Bot for Claude Code CLI
# (c) 2026 by Ing. F. Weijers, weijers@cyberprofis.de
# Für das Projekt spenden: https://paypal.me/IngWeijers
# =============================================================================

# Bash 4.0+ required for associative arrays
if (( BASH_VERSINFO[0] < 4 )); then
    echo "ERROR: This script requires bash 4.0+." >&2
    echo "Current version: ${BASH_VERSION}" >&2
    exit 1
fi

set -euo pipefail

# =============================================================================
# Configuration
# =============================================================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/config.env"

if [[ ! -f "${CONFIG_FILE}" ]]; then
    echo "[-] Config file not found: ${CONFIG_FILE}" >&2
    echo "[*] Run install.sh first or copy config.env.example to config.env" >&2
    exit 1
fi

# shellcheck source=/dev/null
source "${CONFIG_FILE}"

# Validate required fields
missing=()
[[ -z "${BOT_TOKEN:-}" ]] && missing+=("BOT_TOKEN")
[[ -z "${USER_ID:-}" ]] && missing+=("USER_ID")
if (( ${#missing[@]} > 0 )); then
    echo "[-] Missing required config variables: ${missing[*]}" >&2
    exit 1
fi

# =============================================================================
# Defaults for optional settings
# =============================================================================
CLAUDE_CLI="${CLAUDE_CLI:-${HOME}/.local/bin/claude}"
MODEL="${MODEL:-sonnet}"
TIMEOUT="${TIMEOUT:-120}"
MAX_BUDGET="${MAX_BUDGET:-1.00}"
POLLING_TIMEOUT="${POLLING_TIMEOUT:-30}"
POLLING_ACTIVE="${POLLING_ACTIVE:-2}"
WORK_DIR="${WORK_DIR:-${HOME}/telegram_workdir}"
MAX_UPLOAD_SIZE="${MAX_UPLOAD_SIZE:-20971520}"
LOG_FILE="${LOG_FILE:-${SCRIPT_DIR}/bot.log}"
RETRY_MAX="${RETRY_MAX:-3}"
RETRY_DELAY="${RETRY_DELAY:-2}"

# =============================================================================
# Constants and State
# =============================================================================
API_URL="https://api.telegram.org/bot${BOT_TOKEN}"
OFFSET=0
SESSION_MODE="print"    # print or session
SESSION_ID=""
CLAUDE_PID=""
CLAUDE_ACTIVE=false
MSG_COUNT=0
START_TIME=""
TYPING_PID=""
BOT_NAME=""

# Ensure work directory exists
mkdir -p "${WORK_DIR}"

# =============================================================================
# Logging
# =============================================================================
log() {
    local level="$1"
    shift
    local prefix
    case "${level}" in
        success) prefix="[+]" ;;
        info)    prefix="[*]" ;;
        warn)    prefix="[!]" ;;
        error)   prefix="[-]" ;;
        *)       prefix="[*]"; set -- "${level}" "$@" ;;
    esac
    local msg
    msg="${prefix} $(date '+%Y-%m-%d %H:%M:%S') $*"
    echo "${msg}" >&2
    echo "${msg}" >> "${LOG_FILE}" 2>/dev/null || true
}

# =============================================================================
# Cleanup on exit
# =============================================================================
cleanup() {
    log info "Shutting down..."
    stop_typing
    if [[ -n "${CLAUDE_PID}" ]] && kill -0 "${CLAUDE_PID}" 2>/dev/null; then
        kill "${CLAUDE_PID}" 2>/dev/null || true
        wait "${CLAUDE_PID}" 2>/dev/null || true
    fi
    log info "Bot stopped."
}
trap cleanup EXIT INT TERM

# =============================================================================
# Telegram API Functions
# =============================================================================

# Generic API call with retry and 429 handling
# Usage: tg_api_call <method> [curl_args...]
tg_api_call() {
    local method="$1"
    shift
    local url="${API_URL}/${method}"
    local attempt=0
    local response=""

    while (( attempt < RETRY_MAX )); do
        response=$(curl -s -m 60 "$@" "${url}" 2>/dev/null) || true

        # Check for rate limit (429)
        local ok
        ok=$(echo "${response}" | jq -r '.ok // empty' 2>/dev/null) || true
        local error_code
        error_code=$(echo "${response}" | jq -r '.error_code // empty' 2>/dev/null) || true

        if [[ "${ok}" == "true" ]]; then
            echo "${response}"
            return 0
        elif [[ "${error_code}" == "429" ]]; then
            local retry_after
            retry_after=$(echo "${response}" | jq -r '.parameters.retry_after // 5' 2>/dev/null) || true
            log warn "Rate limited, waiting ${retry_after}s..."
            sleep "${retry_after}"
        elif [[ -z "${response}" ]]; then
            log warn "Empty response from ${method}, retry $((attempt + 1))/${RETRY_MAX}"
            sleep "${RETRY_DELAY}"
        else
            # Other error — log and retry
            local desc
            desc=$(echo "${response}" | jq -r '.description // "unknown error"' 2>/dev/null) || true
            log error "API ${method}: ${desc}"
            sleep "${RETRY_DELAY}"
        fi

        (( attempt++ )) || true
    done

    log error "API ${method} failed after ${RETRY_MAX} retries"
    echo "${response}"
    return 1
}

# Send text message with auto-split for >4096 chars
tg_send_message() {
    local chat_id="$1"
    local text="$2"
    local parse_mode="${3:-}"

    # Telegram message limit is 4096 characters
    if (( ${#text} <= 4096 )); then
        local args=(-d "chat_id=${chat_id}" --data-urlencode "text=${text}")
        [[ -n "${parse_mode}" ]] && args+=(-d "parse_mode=${parse_mode}")
        tg_api_call "sendMessage" "${args[@]}" > /dev/null
    else
        # Split into chunks
        local chunk_size=4096
        local offset=0
        local total=${#text}
        while (( offset < total )); do
            local chunk="${text:offset:chunk_size}"
            local args=(-d "chat_id=${chat_id}" --data-urlencode "text=${chunk}")
            tg_api_call "sendMessage" "${args[@]}" > /dev/null
            (( offset += chunk_size )) || true
            # Small delay between chunks
            [[ $(( offset )) -lt ${total} ]] && sleep 0.5
        done
    fi
}

# Send typing indicator
tg_send_typing() {
    local chat_id="$1"
    tg_api_call "sendChatAction" -d "chat_id=${chat_id}" -d "action=typing" > /dev/null 2>&1 || true
}

# Send document
tg_send_document() {
    local chat_id="$1"
    local file_path="$2"
    local caption="${3:-}"

    if [[ ! -f "${file_path}" ]]; then
        tg_send_message "${chat_id}" "[-] File not found: ${file_path}"
        return 1
    fi

    local file_size
    file_size=$(stat -c%s "${file_path}" 2>/dev/null) || file_size=0
    if (( file_size > MAX_UPLOAD_SIZE )); then
        tg_send_message "${chat_id}" "[-] File too large: $(( file_size / 1048576 ))MB (max $(( MAX_UPLOAD_SIZE / 1048576 ))MB)"
        return 1
    fi

    local args=(-F "chat_id=${chat_id}" -F "document=@${file_path}")
    [[ -n "${caption}" ]] && args+=(-F "caption=${caption}")
    tg_api_call "sendDocument" "${args[@]}" > /dev/null
}

# Download file from Telegram
tg_download_file() {
    local file_id="$1"
    local dest_dir="$2"

    # Get file path from Telegram
    local response
    response=$(tg_api_call "getFile" -d "file_id=${file_id}") || return 1

    local file_path
    file_path=$(echo "${response}" | jq -r '.result.file_path // empty' 2>/dev/null) || true
    if [[ -z "${file_path}" ]]; then
        log error "Could not get file path for file_id=${file_id}"
        return 1
    fi

    # Sanitize filename — extract basename, remove dangerous chars
    local filename
    filename=$(basename "${file_path}")
    filename="${filename//[^a-zA-Z0-9._-]/_}"

    local dest="${dest_dir}/${filename}"
    local download_url="https://api.telegram.org/file/bot${BOT_TOKEN}/${file_path}"

    if curl -s -o "${dest}" "${download_url}" 2>/dev/null; then
        log success "Downloaded: ${dest}"
        echo "${dest}"
        return 0
    else
        log error "Download failed: ${file_path}"
        return 1
    fi
}

# =============================================================================
# UUID Generation
# =============================================================================
generate_uuid() {
    if [[ -r /proc/sys/kernel/random/uuid ]]; then
        cat /proc/sys/kernel/random/uuid
    else
        # Fallback: generate from /dev/urandom
        od -x /dev/urandom | head -1 | awk '{print $2$3"-"$4"-"$5"-"$6"-"$7$8$9}'
    fi
}

# =============================================================================
# Typing Indicator Background Loop
# =============================================================================
start_typing() {
    local chat_id="$1"
    stop_typing
    (
        while true; do
            tg_send_typing "${chat_id}" 2>/dev/null || true
            sleep 4
        done
    ) &
    TYPING_PID=$!
}

stop_typing() {
    if [[ -n "${TYPING_PID}" ]] && kill -0 "${TYPING_PID}" 2>/dev/null; then
        kill "${TYPING_PID}" 2>/dev/null || true
        wait "${TYPING_PID}" 2>/dev/null || true
    fi
    TYPING_PID=""
}

# =============================================================================
# Claude Code Integration
# =============================================================================
claude_query() {
    local chat_id="$1"
    local prompt="$2"
    local uploaded_file="${3:-}"

    # Prepend file reference if upload was provided
    if [[ -n "${uploaded_file}" ]]; then
        local fname
        fname=$(basename "${uploaded_file}")
        prompt="[Uploaded file: ${fname} at ${uploaded_file}]"$'\n'"${prompt}"
    fi

    # Build claude command
    local claude_args=("${CLAUDE_CLI}" "--print" "--model" "${MODEL}" "--max-turns" "1" "--max-budget-usd" "${MAX_BUDGET}")

    # Session mode
    if [[ "${SESSION_MODE}" == "session" && -n "${SESSION_ID}" ]]; then
        claude_args=("${CLAUDE_CLI}" "--model" "${MODEL}" "--max-turns" "1" "--max-budget-usd" "${MAX_BUDGET}" "--session-id" "${SESSION_ID}")
    fi

    log info "Claude query (mode=${SESSION_MODE}, model=${MODEL}): ${prompt:0:80}..."

    # Start typing indicator
    start_typing "${chat_id}"

    # Run claude in background for /cancel support
    local tmp_out
    tmp_out=$(mktemp /tmp/claude_out.XXXXXX)
    local tmp_err
    tmp_err=$(mktemp /tmp/claude_err.XXXXXX)

    CLAUDE_ACTIVE=true
    # Execute claude with timeout
    timeout "${TIMEOUT}" "${claude_args[@]}" -- "${prompt}" > "${tmp_out}" 2> "${tmp_err}" &
    CLAUDE_PID=$!

    # Wait for completion
    local exit_code=0
    wait "${CLAUDE_PID}" || exit_code=$?

    CLAUDE_PID=""
    CLAUDE_ACTIVE=false
    stop_typing

    # Process result
    local result=""
    if [[ -f "${tmp_out}" ]]; then
        result=$(cat "${tmp_out}")
    fi
    local errors=""
    if [[ -f "${tmp_err}" ]]; then
        errors=$(cat "${tmp_err}")
    fi

    # Cleanup temp files
    rm -f "${tmp_out}" "${tmp_err}"

    if (( exit_code == 124 )); then
        tg_send_message "${chat_id}" "[!] Claude query timed out after ${TIMEOUT}s"
        return 1
    elif (( exit_code == 137 )); then
        # Killed by /cancel
        tg_send_message "${chat_id}" "[*] Query cancelled."
        return 0
    elif (( exit_code != 0 )); then
        local err_msg="[-] Claude error (exit ${exit_code})"
        [[ -n "${errors}" ]] && err_msg+=": ${errors:0:500}"
        tg_send_message "${chat_id}" "${err_msg}"
        return 1
    fi

    if [[ -z "${result}" ]]; then
        tg_send_message "${chat_id}" "[!] Claude returned empty response."
        return 0
    fi

    (( MSG_COUNT++ )) || true
    tg_send_message "${chat_id}" "${result}"
}

# =============================================================================
# Command Handlers
# =============================================================================

cmd_start() {
    local chat_id="$1"
    local msg
    msg=$(cat <<'EOF'
┌──────────────────────────────────────────┐
│  Claude Code Telegram Connector          │
│  (c) 2026 Ing. F. Weijers               │
├──────────────────────────────────────────┤
│  Send any message to query Claude Code.  │
│  Use /help for available commands.       │
└──────────────────────────────────────────┘
EOF
    )
    tg_send_message "${chat_id}" "${msg}"
}

cmd_help() {
    local chat_id="$1"
    local msg
    msg=$(cat <<'EOF'
┌──(haxx㉿claude)-[~/help]
├ Bot Commands:
│
├ /start         — Welcome message
├ /help          — Show this help
├ /session       — Start persistent session
├ /endsession    — End session → print mode
├ /newsession    — Reset session (new UUID)
├ /status        — Show bot status
├ /model <name>  — Switch model (opus/sonnet/haiku)
├ /getfile <path> — Download file from server
├ /cancel        — Cancel running query
│
├ Modes:
│  Print     — Stateless, each message independent
│  Session   — Persistent context via session ID
│
├ File Upload:
│  Send any document to include in query.
│  Add a caption for context.
│
└ Tip: Just type your question to ask Claude!
EOF
    )
    tg_send_message "${chat_id}" "${msg}"
}

cmd_session() {
    local chat_id="$1"
    if [[ "${SESSION_MODE}" == "session" ]]; then
        tg_send_message "${chat_id}" "[*] Session already active: ${SESSION_ID}"
        return
    fi
    SESSION_MODE="session"
    SESSION_ID=$(generate_uuid)
    log success "Session started: ${SESSION_ID}"
    local msg
    msg=$(cat <<EOF
┌──(haxx㉿claude)-[~/session]
├ [+] Persistent session started
├ Session ID: ${SESSION_ID}
├ Model: ${MODEL}
└ Use /endsession to switch back to print mode
EOF
    )
    tg_send_message "${chat_id}" "${msg}"
}

cmd_endsession() {
    local chat_id="$1"
    if [[ "${SESSION_MODE}" == "print" ]]; then
        tg_send_message "${chat_id}" "[*] Already in print mode."
        return
    fi
    local old_id="${SESSION_ID}"
    SESSION_MODE="print"
    SESSION_ID=""
    log info "Session ended: ${old_id}"
    tg_send_message "${chat_id}" "[+] Session ended. Back to print mode."
}

cmd_newsession() {
    local chat_id="$1"
    SESSION_MODE="session"
    SESSION_ID=$(generate_uuid)
    log info "New session: ${SESSION_ID}"
    local msg
    msg=$(cat <<EOF
┌──(haxx㉿claude)-[~/session]
├ [+] New session started
├ Session ID: ${SESSION_ID}
└ Model: ${MODEL}
EOF
    )
    tg_send_message "${chat_id}" "${msg}"
}

cmd_status() {
    local chat_id="$1"
    local uptime_str="N/A"
    if [[ -n "${START_TIME}" ]]; then
        local elapsed=$(( $(date +%s) - START_TIME ))
        local hours=$(( elapsed / 3600 ))
        local mins=$(( (elapsed % 3600) / 60 ))
        local secs=$(( elapsed % 60 ))
        uptime_str="${hours}h ${mins}m ${secs}s"
    fi
    local claude_status="idle"
    ${CLAUDE_ACTIVE} && claude_status="running (PID: ${CLAUDE_PID})"

    local msg
    msg=$(cat <<EOF
┌──(haxx㉿claude)-[~/status]
├ Uptime:    ${uptime_str}
├ Mode:      ${SESSION_MODE}
├ Model:     ${MODEL}
├ Session:   ${SESSION_ID:-none}
├ Queries:   ${MSG_COUNT}
├ Claude:    ${claude_status}
└ Work Dir:  ${WORK_DIR}
EOF
    )
    tg_send_message "${chat_id}" "${msg}"
}

cmd_model() {
    local chat_id="$1"
    local new_model="$2"

    if [[ -z "${new_model}" ]]; then
        tg_send_message "${chat_id}" "[*] Current model: ${MODEL}\n[*] Usage: /model <opus|sonnet|haiku>"
        return
    fi

    case "${new_model}" in
        opus|sonnet|haiku)
            MODEL="${new_model}"
            log info "Model switched to: ${MODEL}"
            tg_send_message "${chat_id}" "[+] Model switched to: ${MODEL}"
            ;;
        *)
            tg_send_message "${chat_id}" "[-] Invalid model: ${new_model}\n[*] Available: opus, sonnet, haiku"
            ;;
    esac
}

cmd_getfile() {
    local chat_id="$1"
    local file_path="$2"

    if [[ -z "${file_path}" ]]; then
        tg_send_message "${chat_id}" "[*] Usage: /getfile <path>"
        return
    fi

    # Security: resolve real path, restrict to $HOME
    local resolved
    resolved=$(realpath -m "${file_path}" 2>/dev/null) || true

    if [[ -z "${resolved}" ]]; then
        tg_send_message "${chat_id}" "[-] Invalid path."
        return
    fi

    # Path traversal protection — must be under $HOME
    if [[ "${resolved}" != "${HOME}"/* && "${resolved}" != "${HOME}" ]]; then
        log warn "Path traversal attempt blocked: ${file_path} -> ${resolved}"
        tg_send_message "${chat_id}" "[-] Access denied. Files must be under \$HOME."
        return
    fi

    if [[ ! -f "${resolved}" ]]; then
        tg_send_message "${chat_id}" "[-] File not found: ${resolved}"
        return
    fi

    if [[ ! -r "${resolved}" ]]; then
        tg_send_message "${chat_id}" "[-] Permission denied: ${resolved}"
        return
    fi

    log info "Sending file: ${resolved}"
    tg_send_document "${chat_id}" "${resolved}" "$(basename "${resolved}")"
}

cmd_cancel() {
    local chat_id="$1"
    if ! ${CLAUDE_ACTIVE} || [[ -z "${CLAUDE_PID}" ]]; then
        tg_send_message "${chat_id}" "[*] No query running."
        return
    fi
    log info "Cancelling claude query (PID: ${CLAUDE_PID})"
    kill "${CLAUDE_PID}" 2>/dev/null || true
    tg_send_message "${chat_id}" "[+] Cancel signal sent."
}

# =============================================================================
# Message Router
# =============================================================================
process_message() {
    local update="$1"

    # Extract message data
    local msg
    msg=$(echo "${update}" | jq -r '.message // .edited_message // empty' 2>/dev/null) || true
    [[ -z "${msg}" ]] && return

    local chat_id
    chat_id=$(echo "${msg}" | jq -r '.chat.id // empty' 2>/dev/null) || true
    local from_id
    from_id=$(echo "${msg}" | jq -r '.from.id // empty' 2>/dev/null) || true

    # Auth check — silently ignore unauthorized users
    if [[ "${from_id}" != "${USER_ID}" ]]; then
        log warn "Unauthorized access from user_id=${from_id}"
        return
    fi

    local text
    text=$(echo "${msg}" | jq -r '.text // .caption // ""' 2>/dev/null) || true

    # Handle file uploads
    local uploaded_file=""
    local file_id
    file_id=$(echo "${msg}" | jq -r '.document.file_id // empty' 2>/dev/null) || true

    if [[ -n "${file_id}" ]]; then
        log info "File upload detected, downloading..."
        uploaded_file=$(tg_download_file "${file_id}" "${WORK_DIR}") || true
        if [[ -n "${uploaded_file}" ]]; then
            log success "File saved: ${uploaded_file}"
            # If no caption/text, use default prompt
            if [[ -z "${text}" ]]; then
                text="Analyze this file: ${uploaded_file}"
            fi
        else
            tg_send_message "${chat_id}" "[-] File download failed."
            return
        fi
    fi

    # Empty message (no text, no file)
    [[ -z "${text}" ]] && return

    # Command routing
    case "${text}" in
        /start|/start@*)
            cmd_start "${chat_id}"
            ;;
        /help|/help@*)
            cmd_help "${chat_id}"
            ;;
        /session|/session@*)
            cmd_session "${chat_id}"
            ;;
        /endsession|/endsession@*)
            cmd_endsession "${chat_id}"
            ;;
        /newsession|/newsession@*)
            cmd_newsession "${chat_id}"
            ;;
        /status|/status@*)
            cmd_status "${chat_id}"
            ;;
        /model\ *)
            local arg="${text#/model }"
            cmd_model "${chat_id}" "${arg}"
            ;;
        /model)
            cmd_model "${chat_id}" ""
            ;;
        /getfile\ *)
            local arg="${text#/getfile }"
            cmd_getfile "${chat_id}" "${arg}"
            ;;
        /getfile)
            cmd_getfile "${chat_id}" ""
            ;;
        /cancel|/cancel@*)
            cmd_cancel "${chat_id}"
            ;;
        /*)
            tg_send_message "${chat_id}" "[!] Unknown command. Use /help for available commands."
            ;;
        *)
            # Regular message → send to Claude
            if ${CLAUDE_ACTIVE}; then
                tg_send_message "${chat_id}" "[!] A query is already running. Use /cancel to abort it first."
                return
            fi
            claude_query "${chat_id}" "${text}" "${uploaded_file}"
            ;;
    esac
}

# =============================================================================
# Main Loop
# =============================================================================
main() {
    START_TIME=$(date +%s)

    # Verify claude CLI exists
    if [[ ! -x "${CLAUDE_CLI}" ]]; then
        log error "Claude CLI not found or not executable: ${CLAUDE_CLI}"
        exit 1
    fi

    # Verify jq is available
    if ! command -v jq &>/dev/null; then
        log error "jq is required but not installed. Run: sudo apt install jq"
        exit 1
    fi

    # Verify curl is available
    if ! command -v curl &>/dev/null; then
        log error "curl is required but not installed. Run: sudo apt install curl"
        exit 1
    fi

    # Get bot info
    local me
    me=$(tg_api_call "getMe") || {
        log error "Failed to connect to Telegram API. Check BOT_TOKEN."
        exit 1
    }
    BOT_NAME=$(echo "${me}" | jq -r '.result.username // "unknown"' 2>/dev/null) || true

    log success "Bot started: @${BOT_NAME}"
    log info "Mode: ${SESSION_MODE} | Model: ${MODEL} | Timeout: ${TIMEOUT}s"
    log info "Polling for updates..."

    # Main polling loop
    while true; do
        # Dynamic timeout: short during active query, long when idle
        local poll_timeout="${POLLING_TIMEOUT}"
        ${CLAUDE_ACTIVE} && poll_timeout="${POLLING_ACTIVE}"

        local updates
        updates=$(curl -s -m $(( poll_timeout + 10 )) \
            "${API_URL}/getUpdates?offset=${OFFSET}&timeout=${poll_timeout}" 2>/dev/null) || true

        if [[ -z "${updates}" ]]; then
            continue
        fi

        local ok
        ok=$(echo "${updates}" | jq -r '.ok // empty' 2>/dev/null) || true
        if [[ "${ok}" != "true" ]]; then
            log error "Polling error: $(echo "${updates}" | jq -r '.description // "unknown"' 2>/dev/null)"
            sleep 5
            continue
        fi

        # Process each update
        local count
        count=$(echo "${updates}" | jq '.result | length' 2>/dev/null) || count=0

        if (( count > 0 )); then
            local i
            for (( i = 0; i < count; i++ )); do
                local update
                update=$(echo "${updates}" | jq ".result[${i}]" 2>/dev/null) || continue

                local update_id
                update_id=$(echo "${update}" | jq -r '.update_id // empty' 2>/dev/null) || continue

                # Update offset to acknowledge this update
                if [[ -n "${update_id}" ]]; then
                    OFFSET=$(( update_id + 1 ))
                fi

                process_message "${update}"
            done
        fi
    done
}

main "$@"
