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

  T.test("message attaches stable Bark id (<=64B) and formats localized duration", function()
    local cfg_zh = config.normalize({ locale = "zh-CN" })
    local cfg_en = config.normalize({ locale = "en" })

    local ev = {
      name = "program_status_changed",
      block_id = "block:01a2219a-db69-7a48-995e-a72e89b68a9a",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "done", msg = "Refactored API" },
    }
    local ctx = {
      session_label = "backend",
      block_label = "Claude",
      block_id = ev.block_id,
      duration_ms = 258000, -- 4m 18s
    }

    local r_zh = message.build(cfg_zh, ev, ctx)
    T.match(r_zh.payload.id, "^rex%-a72e89b68a9a%-worker_1%-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]$")
    T.eq(r_zh.bark_id, r_zh.payload.id)
    T.truthy(#r_zh.payload.id <= 64)
    T.match(r_zh.payload.body, "耗时: 4分18秒")
    T.eq(r_zh.variables.duration, "4分18秒")

    -- Distinct child record IDs that sanitize to the same prefix must NOT collide
    local id_slash = util.make_bark_id(ev.block_id, "worker/1")
    local id_under = util.make_bark_id(ev.block_id, "worker_1")
    T.truthy(id_slash ~= id_under, "worker/1 and worker_1 must produce distinct Bark IDs")
    T.eq(id_slash, util.make_bark_id(ev.block_id, "worker/1"), "same record_id must be stable")
    T.truthy(#id_slash <= 64 and #id_under <= 64)

    local r_en = message.build(cfg_en, ev, ctx)
    T.match(r_en.payload.body, "Duration: 4m 18s")
    T.eq(r_en.variables.duration, "4m 18s")

    -- Without duration_ms, no empty duration line is rendered
    local r_nodur = message.build(cfg_zh, ev, { session_label = "backend", block_label = "Claude", block_id = ev.block_id })
    T.falsy(r_nodur.payload.body:find("耗时:", 1, true))

    -- Long child record_id stays <= 64 bytes and distinct
    local long_a = util.make_bark_id(ev.block_id, string.rep("segment/", 12) .. "a")
    local long_b = util.make_bark_id(ev.block_id, string.rep("segment/", 12) .. "b")
    T.truthy(#long_a <= 64 and #long_b <= 64)
    T.truthy(long_a ~= long_b, "long record ids must hash distinctly")

    -- no_id or replace_by_record=false or notification.id=false omits id
    local r_noid = message.build(cfg_zh, ev, ctx, { no_id = true })
    T.eq(r_noid.payload.id, nil)
    local r_off = message.build(config.normalize({ replace_by_record = false }), ev, ctx)
    T.eq(r_off.payload.id, nil)
    local r_false = message.build(config.normalize({ notification = { id = false } }), ev, ctx)
    T.eq(r_false.payload.id, nil)

    -- RFC 3339 parser matches UTC epoch across timezone offsets
    local t_utc = util.parse_rfc3339_ms("2026-11-28T10:02:06.500Z")
    local t_pst = util.parse_rfc3339_ms("2026-11-28T02:02:06.500-08:00")
    local t_cst = util.parse_rfc3339_ms("2026-11-28T18:02:06.750+08:00")
    T.eq(t_utc, t_pst, "UTC and -08:00 of same instant must match")
    T.eq(t_cst - t_utc, 250, "sub-second ms diff must be exact")
  end)

  T.test("overlong custom notification.id truncates on UTF-8 boundary for Chinese and emoji", function()
    local function is_valid_utf8(s)
      local i, len = 1, #s
      while i <= len do
        local b = s:byte(i)
        local n
        if b < 128 then n = 1
        elseif b >= 194 and b <= 223 then n = 2
        elseif b >= 224 and b <= 239 then n = 3
        elseif b >= 240 and b <= 244 then n = 4
        else return false end
        if i + n - 1 > len then return false end
        for j = 1, n - 1 do
          local cb = s:byte(i + j)
          if cb < 128 or cb > 191 then return false end
        end
        i = i + n
      end
      return true
    end

    local ev, ctx = message.sample_event("done")

    -- Chinese (3 bytes/char): 24 * 3 = 72 bytes, straddles 55-byte prefix limit
    local cfg_zh1 = config.normalize({ notification = { id = string.rep("界", 24) } })
    local cfg_zh2 = config.normalize({ notification = { id = string.rep("界", 23) .. "好" } })
    local id_zh1 = message.build(cfg_zh1, ev, ctx).payload.id
    local id_zh1_again = message.build(cfg_zh1, ev, ctx).payload.id
    local id_zh2 = message.build(cfg_zh2, ev, ctx).payload.id
    T.truthy(#id_zh1 <= 64, "Chinese custom id <= 64 bytes")
    T.truthy(is_valid_utf8(id_zh1), "Chinese custom id must be valid UTF-8")
    T.eq(id_zh1, id_zh1_again, "same Chinese custom id must be deterministic")
    T.truthy(id_zh1 ~= id_zh2, "different overlong Chinese custom ids must differ via hash suffix")

    -- Emoji (4 bytes/char): straddles 55-byte prefix limit (both aligned and +1 byte offset)
    local rocket = "\240\159\154\128" -- 🚀
    local cfg_em1 = config.normalize({ notification = { id = string.rep(rocket, 20) } })
    local cfg_em2 = config.normalize({ notification = { id = "x" .. string.rep(rocket, 20) } })
    local id_em1 = message.build(cfg_em1, ev, ctx).payload.id
    local id_em2 = message.build(cfg_em2, ev, ctx).payload.id
    T.truthy(#id_em1 <= 64 and #id_em2 <= 64, "emoji custom ids <= 64 bytes")
    T.truthy(is_valid_utf8(id_em1), "emoji custom id must be valid UTF-8")
    T.truthy(is_valid_utf8(id_em2), "offset emoji custom id must be valid UTF-8")
    T.truthy(id_em1 ~= id_em2)
  end)
end
