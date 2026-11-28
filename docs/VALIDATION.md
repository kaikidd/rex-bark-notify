# Validation / 验证记录

## Environment / 验证环境

- macOS, `rex 0.1.0-preview.25` (API revision 24), system `curl 8.14.1`, `LuaJIT`, `Python 3.9.6`.
- Zero Node.js / npm runtime dependencies.

## Automated Checks / 自动化验证

### 1. Pure Lua Unit Tests (22 tests)

```sh
luajit test/run.lua
rex do test/run.lua
```

All 22 tests pass in both standalone LuaJIT and Rex's embedded Lua 5.1 runtime, covering:

- Config defaults, strict key/type/range checks, secret-safe error messages, `/push` + `device_key` validation, `BARK_URL`/`BARK_DEVICE_KEY` env overrides, `uuremote` rules, `init` no-overwrite.
- 23 built-in agents, 19 PNG avatars, OSC 7501 app aliases (`claude-code`, `gemini-cli`, etc.).
- OSC 7501 `done` / `blocked` (`permission`/`question`/`auth`) / `error` rendering in `zh-CN` and `en`, 5-layer override precedence, `false`/`""` inheritance removal, `call`/`volume` string conversion, single-pass template rendering, untrusted bidi/control char stripping, UTF-8 byte-safe truncation, 3000-byte APNs cap.
- `extract_view_context` strict `block_id` matching (never borrows focused block), deduplication, rate-limiting, child record `id` isolation, and cleanup on `program_status_removed` / `block_closed` / `session_destroyed`.
- `curl -q --config -` request construction (secrets kept out of `argv`), HTTP/Bark JSON error classification, sync & non-blocking async retries.

### 2. Isolated Real Rex + OSC 7501 End-to-End Verification

```sh
python3 scripts/verify_rex.py
```

Passed against an isolated local Rex server (`--listen unix:///tmp/... --restore=false`) and loopback-only HTTP mock server (without touching the user's running Rex server, sessions, `~/.config/rex`, or external Bark services):

1. All 22 Lua unit tests pass inside Rex's Lua 5.1 runtime (`rex do test/run.lua`).
2. `init.lua` integration passes `rex config check` with 5 registered Command Palette actions (`bark_check`, `bark_preview`, `bark_test_done`, `bark_test_blocked`, `bark_test_error`) and executes actions end-to-end.
3. CLI `cmd=init` creates a `0600` config; `cmd=check` and `cmd=preview` validate and render without network calls.
4. Real `curl` delivery retries HTTP 503 and succeeds on attempt 2, refuses HTTP 302 redirects, rejects Bark business error `{"code":400}`, rejects >64 KiB responses, and enforces request timeouts.
5. Live `rex do bark-notify.lua --all` watcher receives real OSC 7501 escape sequences emitted by a Rex terminal session:
   - `working` is ignored.
   - Duplicate `blocked` (`permission`) within `dedup_window_ms` is deduplicated.
   - Child record `id=worker/1` (`blocked` / `question`) inherits `effective_app=claude-code` and displays its `Worker 1` title.
   - Subsequent `done` and `error` (`terraform`) notifications deliver cleanly with expected localized titles, session/block labels, messages, and LobeHub PNG avatars.

## Scope & Limits / 验证边界

- No real iPhone push notification or UU Remote mobile binding round-trip was executed during automated testing.
- LaunchAgent (`scripts/install-launchd.sh`) was syntax-checked; it was not installed into the user's `~/Library/LaunchAgents` automatically.
