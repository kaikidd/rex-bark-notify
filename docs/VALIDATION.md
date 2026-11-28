# Validation / 验证记录

## Environment / 验证环境

- macOS, `rex 0.1.0-preview.25` (API revision 24), system `curl 8.14.1`, `LuaJIT`, `Python 3.9.6`.
- Zero Node.js / npm runtime dependencies.

## Automated Checks / 自动化验证

### 1. Pure Lua Unit Tests (37 tests)

```sh
luajit test/run.lua
rex do test/run.lua
```

All 37 tests pass in both standalone LuaJIT and Rex's embedded Lua 5.1 runtime, covering:

- Config defaults, strict key/type/range checks (`grace_ms`, `states.<state>.grace_ms`, `min_working_ms`, `replace_by_record`, `auto_dismiss`, `escalation`, `screen_excerpt`, `notification.id`), secret-safe error messages, `/push` + `device_key` validation, `BARK_URL`/`BARK_DEVICE_KEY` env overrides, `uuremote` rules, `init` no-overwrite.
- 23 built-in agents, 19 PNG avatars, OSC 7501 app aliases (`claude-code`, `gemini-cli`, etc.).
- OSC 7501 `done` / `blocked` (`permission`/`question`/`auth`) / `error` rendering in `zh-CN` and `en`, stable APNs-safe Bark `id` (≤ 64B, collision-free for `worker/1` vs `worker_1`, UTF-8 safe custom ID truncation for Chinese & emoji), localized `{duration}`/`{duration_line}`, RFC 3339 cross-timezone timestamp parsing, 5-layer override precedence, `false`/`""` inheritance removal, `call`/`volume` string conversion, single-pass template rendering, untrusted bidi/control char stripping, UTF-8 byte-safe truncation, 3000-byte APNs cap.
- `extract_view_context` strict `block_id` matching, grace-period scheduling & desk-handling cancellation, auto-dismiss (`delete: "1"`), working duration preservation across `working → blocked → working → done`, `min_working_ms` short-task filter, two-stage Gentle → Critical escalation with `program_status` secondary confirmation & abort when already resolved, live mute checks, opt-in screen excerpt capture, deduplication, rate-limiting, and child record `id` isolation.
- Mute state persistence (`30m`/`1h` expiration, block/session toggle, `resume`, corrupt-file fail-open) and terminal screen tail extraction (ANSI/noise stripping, secret redaction of `sk-`, `ghp_`, `github_pat_`, `AKIA`, `AIza`, `xoxb-`, `Bearer`, JWT, URL creds, Bark URLs, password/key assignments).
- `curl -q --config -` request construction (secrets kept out of `argv`), HTTP/Bark JSON error classification, sync & non-blocking async retries, and `dismiss_async`.

### 2. Isolated Real Rex + OSC 7501 End-to-End Verification

```sh
python3 scripts/verify_rex.py
```

Passed against an isolated local Rex server (`--listen unix:///tmp/... --restore=false`) and loopback-only HTTP mock server (without touching the user's running Rex server, sessions, `~/.config/rex`, or external Bark services):

1. All 37 Lua unit tests pass inside Rex's Lua 5.1 runtime (`rex do test/run.lua`).
2. `init.lua` integration passes `rex config check` with 6 registered Command Palette actions (`bark_check`, `bark_preview`, `bark_test_done`, `bark_test_blocked`, `bark_test_error`, `bark_mute`) and executes actions end-to-end.
3. CLI `cmd=init` creates a `0600` config; `cmd=check` and `cmd=preview` validate and render without network calls.
4. Real `curl` delivery retries HTTP 503 and succeeds on attempt 2, refuses HTTP 302 redirects, rejects Bark business error `{"code":400}`, rejects >64 KiB responses, and enforces request timeouts.
5. Live `rex do bark-notify.lua --all` watcher receives real OSC 7501 escape sequences emitted by a Rex terminal session:
   - Short task (`0.2s < 0.8s min_working_ms`) is skipped.
   - `blocked → working` within `grace_ms` (`350ms`) cancels the pending timer with 0 pushes and 0 dismisses.
   - Unhandled `blocked` past `grace_ms` delivers with a stable Bark `id`; resuming `working` automatically recalls it via `{"id": ..., "delete": "1"}`.
   - Child record `id=worker/1` (`blocked` / `question`) inherits `effective_app=claude-code`, uses its own collision-free Bark `id`, and auto-dismisses when removed on child exit.
   - Long task (`>= min_working_ms`) delivers with localized `耗时:` and reuses the root Bark `id` for in-place update; `error` with `states.error.grace_ms = 0` delivers immediately.
6. Live Tier-2 verification:
   - `bark_mute choice=30m` suppresses live blocked events; `bark_mute choice=resume` immediately restores delivery.
   - Two-stage escalation sends initial `timeSensitive` + `call="0"` push, then confirms live via `com.superlogical.terminal.program_status` and escalates in-place to `critical` + `call="1"` + `alarm` with the same Bark `id`.
   - Opt-in `screen_excerpt` captures real terminal text via `com.superlogical.terminal.format` when `record.msg` is omitted, redacts `sk-proj-...` to `[REDACTED]`, and populates both `body` and Bark `copy`.

## Scope & Limits / 验证边界

- No real iPhone push notification or UU Remote mobile binding round-trip was executed during automated testing.
- LaunchAgent (`scripts/install-launchd.sh`) was syntax-checked; it was not installed into the user's `~/Library/LaunchAgents` automatically.
