# Claude Code Telegram Connector

Bash-based Telegram bot for controlling Claude Code CLI via Telegram chat. Single-user, file upload/download support, switchable session modes (Print/Persistent).

**(c) 2026 by Ing. F. Weijers, weijers@cyberprofis.de**

## Features

- **Claude Code CLI** integration via Telegram
- **Two modes**: Print (stateless) and Session (persistent context)
- **File upload**: Send documents to include in Claude queries
- **File download**: Retrieve files from the server via `/getfile`
- **Model switching**: Switch between opus/sonnet/haiku on the fly
- **Cancel support**: Abort running queries with `/cancel`
- **Auto-split**: Long responses automatically split into multiple messages
- **Security**: User authentication, path traversal protection, token isolation
- **systemd**: Optional auto-start as user service
- **Long-polling**: No SSL certificates or public IP required

## Requirements

- Bash 4.0+
- `curl`
- `jq`
- [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code) (`~/.local/bin/claude`)
- Telegram Bot Token (from [@BotFather](https://t.me/BotFather))

## Installation

```bash
git clone git@github.com:Pythonhaxx/Claude-Code-Telegram-Connector.git
cd Claude-Code-Telegram-Connector
./install.sh
```

The installer will:
1. Check and install dependencies (`jq`, `curl`)
2. Verify Claude CLI installation
3. Guide you through Telegram bot creation
4. Validate your Bot Token
5. Configure your User ID
6. Generate `config.env` (chmod 600)
7. Send a test message
8. Optionally create a systemd user service

## Usage

### Manual start
```bash
./claude_telegram_bot.sh
```

### systemd service
```bash
systemctl --user start claude-telegram-bot
systemctl --user status claude-telegram-bot
journalctl --user -u claude-telegram-bot -f
```

## Commands

| Command | Description |
|---------|-------------|
| `/start` | Welcome message |
| `/help` | Show available commands |
| `/session` | Start persistent session (UUID) |
| `/endsession` | End session, switch to print mode |
| `/newsession` | Reset session with new UUID |
| `/status` | Show uptime, mode, model, query count |
| `/model <name>` | Switch model (opus/sonnet/haiku) |
| `/getfile <path>` | Download file from server |
| `/cancel` | Cancel running Claude query |

## Session Modes

### Print Mode (default)
Each message is independent — no context carried between queries. Uses `claude --print`.

### Session Mode
Persistent conversation context via `--session-id`. Start with `/session`, end with `/endsession`. Use `/newsession` to start fresh while staying in session mode.

## File Handling

**Upload**: Send any document to the bot. Add a caption to provide context for the analysis. Without a caption, Claude will analyze the file automatically.

**Download**: Use `/getfile <path>` to retrieve files from the server. Paths are restricted to `$HOME` for security.

## Configuration

Copy `config.env.example` to `config.env` and adjust:

```bash
cp config.env.example config.env
chmod 600 config.env
```

Key settings:
- `BOT_TOKEN` — Telegram Bot API token
- `USER_ID` — Your Telegram user ID (only this user can interact)
- `MODEL` — Default model (opus/sonnet/haiku)
- `TIMEOUT` — Max seconds per Claude query
- `MAX_BUDGET` — Max USD budget per request

## Security

- Bot token stored in `config.env` with file permissions `600`
- `config.env` excluded from git via `.gitignore`
- Unauthorized users silently ignored
- `/getfile` restricted to `$HOME` via `realpath` validation
- Upload filenames sanitized
- Per-request budget limit via `--max-budget-usd`
- No `eval` or `exec` — all variables properly quoted

## Uninstall

```bash
./uninstall.sh
```

Stops the systemd service and optionally removes config, logs, and work directory.

## License

MIT License — see [LICENSE](LICENSE)

## Donate

If you find this project useful, consider supporting it:

**[PayPal: paypal.me/IngWeijers](https://paypal.me/IngWeijers)**
