# Rex Bark Notify (OSC 7501)

[简体中文](README.zh-CN.md) · **English**

Bark push notifications for **Rex** powered by Rex's official **Lua event script** model and the **OSC 7501 (Program Status Protocol)**. Automatically notifies your iPhone when coding agents (Claude Code, Codex, Gemini CLI, etc.) or any OSC 7501 program finishes (`done`), needs attention (`blocked`, including `permission` / `question` / `auth`), or fails (`error`).

Written in **pure Rex Lua 5.1 + system `curl`** with **zero Node.js / npm dependencies**. It reads session, window, block, and terminal title metadata over the same Rex server connection and dispatches Bark HTTP requests asynchronously via `rex.exec.start(..., { detach = true })` without blocking the event loop.

```text
✓ Claude Code · Done
backend / Implement login API
Implemented login API and unit tests
App: claude-code
Block: …b68a9a

⚠ Claude Code · Permission needed
backend / Fix database migration
Approve running database migration?
App: claude-code
Block: …b68a9b

✕ terraform · Failed
infra / EU West
Apply failed: IAM permission denied
App: terraform
Block: …b68a9c
```

## Requirements

- **Rex** (verified against `rex 0.1.0-preview.25`, API revision 24) with `rex do` and `terminal.program_status_changed` (OSC 7501).
- System **`curl`** (pre-installed on macOS, modern Linux, and Windows 10/11).
- Bark installed on iOS with notifications enabled and a valid device key.

## Quick Start

### 1. Initialize configuration

```sh
rex do bark-notify.lua cmd=init locale=en
```

Creates `~/.config/rex/bark-notify.json` (`$XDG_CONFIG_HOME/rex/bark-notify.json` or `%AppData%\rex\bark-notify.json` on Windows) with `0600` permissions on Unix, without overwriting existing files. Edit it and replace `YOUR_BARK_KEY`:

```json
{
  "bark_url": "https://api.day.app/YOUR_BARK_KEY",
  "locale": "en"
}
```

### 2. Validate, preview, and test

```sh
rex do bark-notify.lua cmd=check
rex do bark-notify.lua cmd=preview state=done
rex do bark-notify.lua cmd=preview event=fixtures/blocked.json
rex do bark-notify.lua cmd=test state=done
rex do bark-notify.lua cmd=test state=blocked
rex do bark-notify.lua cmd=test state=error
```

### 3. Run the live OSC 7501 watcher

Following Rex's official Lua Events documentation (`rex.on` runs in `rex do` scripts, not `init.lua`):

```sh
rex do bark-notify.lua --all
```

### 4. Optional: macOS background LaunchAgent

```sh
./scripts/install-launchd.sh install
./scripts/install-launchd.sh status
./scripts/install-launchd.sh uninstall
```

### 5. Optional: Rex Command Palette actions (`init.lua`)

Merge [init.lua.example](init.lua.example) into `~/.config/rex/init.lua` and run `rex config reload` to add `bark_check`, `bark_preview`, `bark_test_done`, `bark_test_blocked`, and `bark_test_error` to the Command Palette.

## Features

- **Full OSC 7501 support**: handles `done`, `blocked` (`permission` / `question` / `auth`), and `error`; ignores `working` / `idle`; supports child record `id`s and Rex's `effective_app` ancestor inheritance; cleans up state on `terminal.program_status_removed`, `block_closed`, and `session_destroyed`.
- **In-place updates & auto-dismiss (`id` + `delete: "1"`)**: assigns a deterministic APNs-safe Bark `id` (≤ 64 bytes) per `(block_id, record_id)` (`replace_by_record: true`) so `blocked → done` updates in place instead of stacking, and automatically sends `delete: "1"` (`auto_dismiss: true`) when you resume `working`/`idle` or close the pane (requires iOS Background App Refresh for Bark).
- **Grace-period anti-disturbance (`grace_ms`)**: waits `8000` ms by default (configurable globally and per state via `states.<state>.grace_ms`) using Rex's native `rex.after` timer; if handled at your desk before the grace period expires, the notification is cancelled silently.
- **Working duration & short-task filter**: tracks elapsed working duration (`{duration}` / `{duration_line}`) using Rex's microsecond `record.updated_at` timestamps and skips short `done` runs under `min_working_ms` (`15000` ms by default) while always alerting on `blocked` and `error`.
- **Two-stage Gentle → Critical escalation (`escalation`, opt-in)**: sends a gentle initial alert (`timeSensitive`, `call: "0"`) on `blocked`, then confirms via `com.superlogical.terminal.program_status` after `after_ms` (default `60000` ms) and escalates in-place to `critical` + `call: "1"` + `alarm` if still waiting.
- **Native Rex Do-Not-Disturb picker (`bark_mute`)**: opens a `rex.ui.pick` menu in the Command Palette (bindable to e.g. `cmd+shift+m`) to mute globally for 30m/1h, toggle current block/session mute, or resume immediately via an atomic runtime state file (`bark-notify-mute.json`).
- **Opt-in screen tail excerpt & secret redaction (`screen_excerpt`, opt-in)**: captures the last N meaningful lines via `com.superlogical.terminal.format` when `record.msg` is missing, strips ANSI/noise, redacts common API keys/tokens/JWTs/passwords, and fills the body and/or Bark `copy` field.
- **Anti-spam & security**: configurable per-`(block_id, record_id)` deduplication (`dedup_window_ms`) and rate-limiting (`rate_limit_ms`); strips control chars and Unicode bidi overrides from untrusted OSC text; passes URL, headers, and JSON body to `curl -q --config -` via `stdin` so secrets never appear in `ps`/argv; refuses redirects and caps response size at 64 KiB.
- **Strict secret-safe config**: rejects unknown keys, unknown template variables, and bad types without echoing credentials; supports `BARK_URL` / `BARK_DEVICE_KEY` / `REX_BARK_CONFIG` overrides and `/push` + `device_key` self-hosted Bark endpoints.
- **5-layer overrides**: built-in defaults (LobeHub 640×640 PNG avatars + optional UU Remote link) < `notification` < `states.<state>` < `apps.<app_id>` < `apps.<app_id>.states.<state>`. Use `false` to clear any inherited optional field (or `""` for optional strings).
- **Bark advanced fields**: `level` (`critical`/`timeSensitive`/`active`/`passive`), `call` (30s repeated ring), `volume` (`0`–`10`), `sound`, `badge`, `isArchive`, `copy`, `uuremote` deep links.

See [config.example.json](config.example.json), [docs/AVATARS.md](docs/AVATARS.md), and [docs/VALIDATION.md](docs/VALIDATION.md) for full details.

## Testing

```sh
luajit test/run.lua
rex do test/run.lua
python3 scripts/verify_rex.py
```

MIT License. See [LICENSE](LICENSE).
