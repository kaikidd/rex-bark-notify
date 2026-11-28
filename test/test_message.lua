local config = require("src.config")
local message = require("src.message")
local util = require("src.util")

return function(T)
  T.test("message ignores working and idle states, accepts done/blocked/error", function()
    T.eq(message.event_state({ name = "program_status_changed", record = { state = "working" } }), nil)
    T.eq(message.event_state({ name = "program_status_changed", record = { state = "idle" } }), nil)
    T.eq(message.event_state({ name = "program_status_changed", record = { state = "done" } }), "done")
    T.eq(message.event_state({ name = "program_status_changed", record = { state = "blocked" } }), "blocked")
    T.eq(message.event_state({ name = "program_status_changed", record = { state = "error" } }), "error")
    T.eq(message.event_state({ name = "bell", record = { state = "done" } }), nil)
  end)

  T.test("message renders zh-CN and en for done, blocked kinds, and error", function()
    local cfg_zh = config.normalize({ locale = "zh-CN" })
    local cfg_en = config.normalize({ locale = "en" })

    local ev_perm = {
      name = "program_status_changed",
      block_id = "block:01a2219a-db69-7a48-995e-a72e89b68a9a",
      record = {
        effective_app = "claude-code",
        state = "blocked",
        kind = "permission",
        msg = "Apply 3 to add?",
      },
    }
    local ctx = {
      session_label = "backend",
      block_label = "shell",
      terminal_title = "Claude Code",
      block_id = ev_perm.block_id,
    }

    local r_zh = message.build(cfg_zh, ev_perm, ctx)
    T.eq(r_zh.payload.title, "\226\154\160 Claude Code · 需要授权")
    T.eq(r_zh.payload.subtitle, "backend / Claude Code")
    T.match(r_zh.payload.body, "^Apply 3 to add%?")
    T.match(r_zh.payload.body, "App: claude%-code")
    T.match(r_zh.payload.icon, "/claudecode%.png$")
    T.eq(r_zh.payload.group, "rex-claude-code")

    local r_en = message.build(cfg_en, ev_perm, ctx)
    T.eq(r_en.payload.title, "\226\154\160 Claude Code · Permission needed")

    -- blocked without msg falls back to localized kind sentence
    local ev_auth = {
      name = "program_status_changed",
      record = { effective_app = "brew", state = "blocked", kind = "auth" },
    }
    local r_auth = message.build(cfg_zh, ev_auth, { session_label = "ops", block_label = "brew" })
    T.eq(r_auth.payload.title, "\226\154\160 brew · 需要认证")
    T.match(r_auth.payload.body, "登录或凭据认证")

    -- error state with child record title
    local ev_err = {
      name = "program_status_changed",
      id = "deploy/eu-west",
      record = {
        effective_app = "terraform",
        state = "error",
        title = "EU West",
        msg = "IAM denied",
      },
    }
    local r_err = message.build(cfg_zh, ev_err, { session_label = "infra", block_label = "shell" })
    T.eq(r_err.payload.title, "\226\156\149 terraform · 执行出错")
    T.eq(r_err.payload.subtitle, "infra / EU West")
    T.match(r_err.payload.body, "^IAM denied")
    T.eq(r_err.payload.icon, nil)
  end)

  T.test("message 5-layer override precedence, false/empty removal, call/volume as strings", function()
    local cfg = config.normalize({
      uuremote = { enabled = true, anonymous_device_id = "a+b/c=&", window_type = 0, callback = "" },
      notification = {
        sound = "minuet",
        level = "critical",
        call = "1",
        volume = 5.5,
      },
      states = {
        blocked = { notification = { sound = "alarm", call = 0, volume = 0 } },
      },
      apps = {
        codex = {
          name = "My Codex",
          notification = { icon = false, url = "" },
          states = {
            blocked = { notification = { sound = "bell", call = false, volume = false } },
          },
        },
      },
    })

    local ev_done = {
      name = "program_status_changed",
      record = { effective_app = "claude-code", state = "done" },
    }
    local r1 = message.build(cfg, ev_done, { session_label = "s1", block_label = "b1" })
    T.eq(r1.payload.sound, "minuet")
    T.eq(r1.payload.level, "critical")
    T.eq(r1.payload.call, "1")
    T.eq(r1.payload.volume, "5.5")
    T.eq(r1.payload.url, "uuremote://external/device/control?anonymous_device_id=a%2Bb%2Fc%3D%26&window_type=0&callback=")

    local ev_codex_blocked = {
      name = "program_status_changed",
      record = { effective_app = "codex", state = "blocked" },
    }
    local r2 = message.build(cfg, ev_codex_blocked, { session_label = "s1", block_label = "b1" })
    T.eq(r2.payload.title, "\226\154\160 My Codex · 需要处理")
    T.eq(r2.payload.sound, "bell")
    T.eq(r2.payload.icon, nil, "false removes default avatar")
    T.eq(r2.payload.url, nil, "empty string removes uuremote url")
    T.eq(r2.payload.call, nil, "false removes inherited call")
    T.eq(r2.payload.volume, nil, "false removes inherited volume")

    -- Zero values stay strings "0"
    local ev_claude_blocked = {
      name = "program_status_changed",
      record = { effective_app = "claude-code", state = "blocked" },
    }
    local r3 = message.build(cfg, ev_claude_blocked, { session_label = "s1", block_label = "b1" })
    T.eq(r3.payload.call, "0")
    T.eq(r3.payload.volume, "0")
  end)

  T.test("message single-pass substitution and untrusted bidi/control sanitization", function()
    local cfg = config.normalize({})
    local ev = {
      name = "program_status_changed",
      record = {
        effective_app = "codex",
        state = "done",
        -- Contains template-like syntax + RLO (U+202E) + control chars
        msg = "Finished {app_id}\226\128\174\007\nnext",
      },
    }
    local res = message.build(cfg, ev, { session_label = "s", block_label = "b" })
    T.match(res.payload.body, "^Finished %{app_id%} next")
    T.falsy(res.payload.body:find("\226\128\174", 1, true), "must strip bidi override")
    T.falsy(res.payload.body:find("\007", 1, true), "must strip control char")
  end)

  T.test("message truncates multibyte UTF-8 safely without splitting characters", function()
    local long_zh = string.rep("中", 100) -- 300 bytes
    local truncated = util.truncate_utf8(long_zh, 240)
    T.truthy(#truncated <= 240, "within byte limit")
    T.eq(truncated:sub(-3), "\226\128\166", "ends with ellipsis")
    -- Prefix before ellipsis must be an exact multiple of 3 bytes (every 中 is 3 bytes)
    T.eq((#truncated - 3) % 3, 0, "no split UTF-8 character")
  end)

  T.test("message rejects payload exceeding 3000 bytes", function()
    local cfg = config.normalize({
      notification = {
        copy = string.rep("x", 2900),
      },
    })
    local ev, ctx = message.sample_event("done")
    T.throws(function()
      message.build(cfg, ev, ctx)
    end, "exceeds 3000 bytes")
  end)
end
