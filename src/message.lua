-- OSC 7501 Program Status event parsing, bilingual copy, 5-layer overrides,
-- single-pass template rendering, and APNs-safe UTF-8 payload limits.

local util = require("src.util")
local agents = require("src.agents")

local M = {}

local NOTIFIABLE_STATES = {
  done = true,
  blocked = true,
  error = true,
}

local EMOJIS = {
  done = "\226\156\147",    -- ✓
  blocked = "\226\154\160", -- ⚠
  error = "\226\156\149",   -- ✕
}

local MESSAGES = {
  ["zh-CN"] = {
    states = {
      done = { "完成", "任务完成，等待查看。" },
      blocked = { "需要处理", "程序正在等待你的输入或确认。" },
      error = { "执行出错", "程序执行失败并已停止。" },
    },
    kinds = {
      permission = { "需要授权", "程序正在等待你的权限审批。" },
      question = { "等待回答", "程序正在等待你的输入回答。" },
      auth = { "需要认证", "程序需要你完成登录或凭据认证。" },
    },
    session = "未命名会话",
    block = "未命名终端",
    duration_prefix = "\n耗时: ",
  },
  en = {
    states = {
      done = { "Done", "Task complete. Ready for your review." },
      blocked = { "Needs attention", "The program is waiting for your input or approval." },
      error = { "Failed", "The program failed and stopped." },
    },
    kinds = {
      permission = { "Permission needed", "The program is waiting for your permission approval." },
      question = { "Input needed", "The program is waiting for your answer." },
      auth = { "Auth required", "The program requires login or credentials." },
    },
    session = "Unnamed session",
    block = "Unnamed terminal",
    duration_prefix = "\nDuration: ",
  },
}

-- Extract notifiable OSC 7501 state ("done" | "blocked" | "error") from a Rex event.
function M.event_state(ev)
  if type(ev) ~= "table" then return nil end
  if ev.name and ev.name ~= "program_status_changed" then return nil end
  if ev.creator_name and ev.creator_name ~= "com.superlogical.terminal" then return nil end
  local record = type(ev.record) == "table" and ev.record or (type(ev.payload) == "table" and ev.payload.record)
  if type(record) ~= "table" or type(record.state) ~= "string" then return nil end
  local state = record.state:lower()
  if NOTIFIABLE_STATES[state] then return state end
  return nil
end

function M.extract_record(ev)
  if type(ev) ~= "table" then return nil, "" end
  local record = type(ev.record) == "table" and ev.record or (type(ev.payload) == "table" and ev.payload.record)
  local rec_id = ev.id
  if rec_id == nil and type(ev.payload) == "table" then rec_id = ev.payload.id end
  if rec_id == nil and type(record) == "table" then rec_id = record.id end
  if type(rec_id) ~= "string" then rec_id = "" end
  return record, util.trim(rec_id)
end

function M.uuremote_url(remote)
  if not remote or not remote.enabled then return nil end
  if not remote.anonymous_device_id then
    return "uuremote://external"
  end
  local query = "anonymous_device_id=" .. util.percent_encode(remote.anonymous_device_id)
    .. "&window_type=" .. tostring(remote.window_type)
  if remote.callback ~= nil then
    query = query .. "&callback=" .. util.percent_encode(remote.callback)
  end
  return "uuremote://external/device/control?" .. query
end

local function merge_layer(target, layer)
  if type(layer) ~= "table" then return end
  for k, v in pairs(layer) do
    target[k] = v
  end
end

-- Build Bark notification payload from config, OSC 7501 event, and Rex context.
-- context = { session_id, session_label, window_id, window_label, block_id, block_label, terminal_title }
function M.build(cfg, ev, context, opts)
  opts = opts or {}
  context = context or {}

  local state = M.event_state(ev)
  if not state then return nil end

  local record, record_id = M.extract_record(ev)
  if not record then return nil end

  local owner_name = type(record.owner) == "table" and record.owner.name or nil
  local app_id = util.first_non_empty(record.effective_app, record.app, owner_name, "unknown")
  local defaults = agents.defaults(app_id)

  local state_cfg = cfg.states[state] or {}
  local app_cfg = cfg.apps[app_id] or {}
  local app_state_cfg = (app_cfg.states and app_cfg.states[state]) or {}

  local enabled = cfg.enabled
  if enabled then
    if app_state_cfg.enabled ~= nil then
      enabled = app_state_cfg.enabled
    elseif state_cfg.enabled ~= nil then
      enabled = state_cfg.enabled
    end
  end
  if not opts.force and not enabled then
    return nil
  end

  local loc = MESSAGES[cfg.locale] or MESSAGES["zh-CN"]
  local kind = ""
  local kind_label = ""
  local state_label = loc.states[state][1]
  local default_msg = loc.states[state][2]

  if state == "blocked" and type(record.kind) == "string" then
    local k = record.kind:lower()
    if loc.kinds[k] then
      kind = k
      kind_label = loc.kinds[k][1]
      state_label = loc.kinds[k][1]
      default_msg = loc.kinds[k][2]
    end
  end

  local sanitized_msg = util.sanitize_untrusted(record.msg or "")
  local sanitized_title = util.sanitize_untrusted(record.title or "")
  local screen_excerpt = type(context.screen_excerpt) == "string" and util.trim(context.screen_excerpt) or ""

  local use_excerpt_in_body = screen_excerpt ~= ""
    and cfg.screen_excerpt
    and (cfg.screen_excerpt.target == "body" or cfg.screen_excerpt.target == "both")
  local use_excerpt_in_copy = screen_excerpt ~= ""
    and cfg.screen_excerpt
    and (cfg.screen_excerpt.target == "copy" or cfg.screen_excerpt.target == "both")

  local effective_message = sanitized_msg
  if effective_message == "" then
    effective_message = use_excerpt_in_body and screen_excerpt or default_msg
  elseif use_excerpt_in_body and not cfg.screen_excerpt.only_when_msg_missing then
    effective_message = effective_message .. "\n" .. screen_excerpt
  end

  local progress = ""
  if util.is_integer(record.progress) and record.progress >= 0 and record.progress <= 100 then
    progress = tostring(record.progress) .. "%"
  end

  local session_id = util.first_non_empty(context.session_id, ev.session_id)
  local block_id = util.first_non_empty(context.block_id, ev.block_id)
  local window_id = util.first_non_empty(context.window_id)
  local block_short_id = util.short_id(block_id)
  local session_short_id = util.short_id(session_id)

  local block_label = util.trim(context.block_label or "")
  local terminal_title = util.sanitize_untrusted(context.terminal_title or "")
  local custom_block_label = (block_label ~= "" and block_label ~= "shell") and block_label or ""

  -- Prefer explicit OSC 7501 record title, then custom block label, then terminal title,
  -- then default block label, then short ID.
  local block_display = util.first_non_empty(
    sanitized_title,
    custom_block_label,
    terminal_title,
    block_label,
    record_id,
    block_short_id,
    loc.block
  )

  local session_display = util.first_non_empty(context.session_label, session_short_id, loc.session)
  local window_display = util.trim(context.window_label or "")

  local app_display = util.first_non_empty(
    app_cfg.name,
    defaults and defaults.name,
    app_id ~= "unknown" and app_id or "App"
  )

  local duration = util.format_duration(context.duration_ms, cfg.locale)
  local duration_line = duration ~= "" and (loc.duration_prefix .. duration) or ""

  local variables = {
    app = app_display,
    app_id = app_id,
    state = state,
    state_label = state_label,
    emoji = EMOJIS[state] or "",
    kind = kind,
    kind_label = kind_label,
    msg = sanitized_msg,
    message = effective_message,
    title = sanitized_title,
    record_id = record_id,
    progress = progress,
    session = session_display,
    session_id = session_id,
    window = window_display,
    window_id = window_id,
    block = block_display,
    block_id = block_id,
    block_short_id = block_short_id,
    block_label = block_label,
    terminal_title = terminal_title,
    duration = duration,
    duration_line = duration_line,
    screen_excerpt = screen_excerpt,
  }

  local remote_url = M.uuremote_url(cfg.uuremote)
  local default_bark_id = nil
  if cfg.replace_by_record and not opts.no_id and block_id ~= "" then
    default_bark_id = util.make_bark_id(block_id, record_id)
  end

  -- 5-layer override precedence (+ optional escalation override layer):
  -- 1. Built-in defaults (including default avatar + uuremote URL + Bark collapse/dismiss id + optional copy)
  -- 2. Global `notification`
  -- 3. `states.<state>.notification`
  -- 4. `apps.<app_id>.notification`
  -- 5. `apps.<app_id>.states.<state>.notification`
  -- 6. Optional `opts.extra_notification` (e.g. escalation gentle/critical stage)
  local options = {
    title = "{emoji} {app} · {state_label}",
    subtitle = "{session} / {block}",
    body = "{message}{duration_line}\nApp: {app_id}\nBlock: {block_short_id}",
    group = "rex-{app_id}",
  }
  if default_bark_id and default_bark_id ~= "" then options.id = default_bark_id end
  if defaults and defaults.icon then options.icon = defaults.icon end
  if remote_url then options.url = remote_url end
  if use_excerpt_in_copy then options.copy = "{screen_excerpt}" end

  merge_layer(options, cfg.notification)
  merge_layer(options, state_cfg.notification)
  merge_layer(options, app_cfg.notification)
  merge_layer(options, app_state_cfg.notification)
  merge_layer(options, opts.extra_notification)

  local payload = {}
  for key, val in pairs(options) do
    if val ~= nil and val ~= false and val ~= "" then
      if key == "call" or key == "volume" then
        -- Bark's iOS NotificationServiceExtension reads call and volume as strings.
        payload[key] = tostring(val)
      elseif type(val) == "string" then
        -- Single-pass substitution: prevents secondary expansion of user/program text.
        local rendered = val:gsub("{([^{}]+)}", function(name)
          return variables[name] or ""
        end)
        if rendered ~= "" then
          payload[key] = rendered
        end
      else
        payload[key] = val
      end
    end
  end

  if type(payload.body) ~= "string" or util.trim(payload.body) == "" then
    util.user_error("Rendered notification body is empty / 通知正文不能为空")
  end

  -- Leave room for APNs envelope; never truncate mid UTF-8 character.
  local byte_limits = {
    id = 64,
    title = 240,
    subtitle = 240,
    group = 240,
    body = 1600,
  }
  for field, limit in pairs(byte_limits) do
    if type(payload[field]) == "string" then
      if field == "id" then
        if #payload.id > limit then
          local suffix = "-" .. util.hash32_hex(payload.id)
          payload.id = util.truncate_utf8_prefix(payload.id, limit - #suffix) .. suffix
        end
      else
        payload[field] = util.truncate_utf8(payload[field], limit)
      end
    end
  end

  local encoded, err = util.json_encode(payload)
  if not encoded then
    util.user_error("Failed to encode notification payload: " .. tostring(err))
  end
  if #encoded > 3000 then
    util.user_error("Notification payload exceeds 3000 bytes / 通知内容过长")
  end

  return { payload = payload, variables = variables, bark_id = payload.id }
end

function M.sample_event(state)
  state = state or "done"
  if state == "blocked" then
    return {
      creator_name = "com.superlogical.terminal",
      name = "program_status_changed",
      session_id = "session:01a20000-0000-7000-8000-000000000001",
      block_id = "block:01a20000-0000-7000-8000-000000a1b2c3",
      id = "",
      reason = "report",
      record = {
        app = "claude-code",
        effective_app = "claude-code",
        state = "blocked",
        kind = "permission",
        msg = "Approve running database migration?",
      },
    }, {
      session_id = "session:01a20000-0000-7000-8000-000000000001",
      session_label = "my-project",
      window_id = "window:01a20000-0000-7000-8000-000000000010",
      window_label = "Agent",
      block_id = "block:01a20000-0000-7000-8000-000000a1b2c3",
      block_label = "Implement Bark notifications",
      terminal_title = "Claude Code",
    }
  elseif state == "error" then
    return {
      creator_name = "com.superlogical.terminal",
      name = "program_status_changed",
      session_id = "session:01a20000-0000-7000-8000-000000000001",
      block_id = "block:01a20000-0000-7000-8000-000000d4e5f6",
      id = "",
      reason = "report",
      record = {
        app = "codex",
        effective_app = "codex",
        state = "error",
        msg = "Test suite failed with 2 errors",
      },
    }, {
      session_id = "session:01a20000-0000-7000-8000-000000000001",
      session_label = "my-project",
      window_id = "window:01a20000-0000-7000-8000-000000000010",
      window_label = "Tests",
      block_id = "block:01a20000-0000-7000-8000-000000d4e5f6",
      block_label = "Fix build pipeline",
      terminal_title = "Codex",
    }
  end

  return {
    creator_name = "com.superlogical.terminal",
    name = "program_status_changed",
    session_id = "session:01a20000-0000-7000-8000-000000000001",
    block_id = "block:01a20000-0000-7000-8000-000000a1b2c3",
    id = "",
    reason = "report",
    record = {
      app = "codex",
      effective_app = "codex",
      state = "done",
      msg = "Implemented OSC 7501 Bark notifications",
    },
  }, {
    session_id = "session:01a20000-0000-7000-8000-000000000001",
    session_label = "my-project",
    window_id = "window:01a20000-0000-7000-8000-000000000010",
    window_label = "Dev",
    block_id = "block:01a20000-0000-7000-8000-000000a1b2c3",
    block_label = "Implement Bark notifications",
    terminal_title = "Codex",
    duration_ms = 258000,
  }
end

return M
