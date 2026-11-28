-- Rex OSC 7501 live event watcher with deduplication, rate-limiting,
-- session/window/block context resolution, and memory cleanup.

local util = require("src.util")
local config = require("src.config")
local message = require("src.message")
local bark = require("src.bark")

local M = {}

local TERMINAL_CREATOR = "com.superlogical.terminal"

local function record_key(block_id, record_id)
  return tostring(block_id or "") .. "\0" .. tostring(record_id or "")
end

local function make_signature(state, record)
  local app = util.first_non_empty(record.effective_app, record.app)
  local kind = type(record.kind) == "string" and record.kind:lower() or ""
  local title = util.sanitize_untrusted(record.title or "")
  local msg = util.sanitize_untrusted(record.msg or "")
  return table.concat({ state, kind, app, title, msg }, "\31")
end

-- Extract human-readable session, window, and block labels from `rex.session.view{}`.
-- Strictly matches `block_id`; never borrows another focused block's label.
function M.extract_view_context(view, session_id, block_id)
  local ctx = {
    session_id = session_id or (view and view.session_id) or "",
    session_label = view and view.label or "",
    window_id = "",
    window_label = "",
    block_id = block_id or "",
    block_label = "",
  }
  if type(view) ~= "table" or type(view.windows) ~= "table" or not block_id or block_id == "" then
    return ctx
  end
  for _, win in ipairs(view.windows) do
    if type(win.layers) == "table" then
      for _, layer in ipairs(win.layers) do
        if type(layer.blocks) == "table" then
          for _, blk in ipairs(layer.blocks) do
            if blk.block_id == block_id then
              ctx.window_id = win.window_id or ""
              ctx.window_label = win.label or ""
              ctx.block_label = blk.label or ""
              return ctx
            end
          end
        end
      end
    end
  end
  return ctx
end

-- Live Rex context resolver called inside a `rex.on` handler.
function M.resolve_rex_context(ctx)
  local session_id = ctx and ctx.session_id or ""
  local block_id = ctx and ctx.block_id or ""
  local view
  if _G.rex and _G.rex.session and _G.rex.session.view then
    view = _G.rex.session.view{}
  end
  local resolved = M.extract_view_context(view, session_id, block_id)

  -- Fetch terminal OSC 0/2 title as fallback when block has no custom label.
  if _G.rex and _G.rex.block and _G.rex.block.call and block_id ~= "" then
    local title_res = _G.rex.block.call(TERMINAL_CREATOR, "title", { block_id = block_id })
    if type(title_res) == "table" and type(title_res.title) == "string" then
      resolved.terminal_title = title_res.title
    end
  end
  return resolved
end

-- Create a stateful OSC 7501 event processor (testable offline without Rex).
function M.new(opts)
  opts = opts or {}
  local load_cfg = opts.load_config
  local resolve_ctx = opts.resolve_context or M.resolve_rex_context
  local dispatch = opts.dispatch or function(cfg, notification, done)
    bark.send_async(cfg, notification.payload, done)
  end
  local now_ms = opts.now_ms or function() return os.time() * 1000 end
  local log_fn = opts.log or function(level, msg)
    if _G.rex and _G.rex.log then
      _G.rex.log(level, msg)
    else
      io.stderr:write(string.format("[%s] %s\n", level, msg))
    end
  end

  -- Map of `block_id\0record_id` -> { signature, last_notified_ms, session_id }
  local state_map = {}

  local self = {}

  function self.handle_status_changed(ctx, ev)
    local block_id = (ctx and ctx.block_id) or (ev and ev.block_id) or ""
    local session_id = (ctx and ctx.session_id) or (ev and ev.session_id) or ""
    local record, rec_id = message.extract_record(ev)
    if not record then return false, "no_record" end

    local key = record_key(block_id, rec_id)
    local state = message.event_state(ev)
    if not state then
      -- Transitioned to non-notifiable state (e.g. working/idle): reset dedup signature
      -- so the next done/blocked/error always notifies cleanly, while keeping rate-limit timestamp.
      if state_map[key] then
        state_map[key].signature = nil
      end
      return false, "ignored_state"
    end

    local ok_cfg, cfg = pcall(load_cfg)
    if not ok_cfg then
      log_fn("error", "rex-bark-notify: " .. util.format_error(cfg))
      return false, "config_error"
    end

    if not cfg.enabled then
      return false, "disabled"
    end

    local sig = make_signature(state, record)
    local now = now_ms()
    local prev = state_map[key]

    if prev then
      if prev.signature == sig and cfg.dedup_window_ms > 0 and (now - prev.last_notified_ms) < cfg.dedup_window_ms then
        return false, "deduped"
      end
      if cfg.rate_limit_ms > 0 and (now - prev.last_notified_ms) < cfg.rate_limit_ms then
        return false, "rate_limited"
      end
    end

    local resolved_ctx = resolve_ctx(ctx, ev) or { session_id = session_id, block_id = block_id }
    local ok_build, notification = pcall(message.build, cfg, ev, resolved_ctx)
    if not ok_build then
      log_fn("error", "rex-bark-notify: " .. util.format_error(notification))
      return false, "build_error"
    end
    if not notification then
      return false, "filtered"
    end

    state_map[key] = {
      signature = sig,
      last_notified_ms = now,
      session_id = session_id,
      block_id = block_id,
    }

    dispatch(cfg, notification, function(result, err)
      if err then
        log_fn("error", "rex-bark-notify: " .. tostring(err))
      else
        local attempts = result and result.attempts or 1
        log_fn("info", string.format(
          "rex-bark-notify: sent (%s; app=%s; attempts=%d)",
          notification.variables.state,
          notification.variables.app_id,
          attempts
        ))
      end
    end)

    return true, "dispatched"
  end

  function self.handle_status_removed(ctx, ev)
    local block_id = (ctx and ctx.block_id) or (ev and ev.block_id) or ""
    if block_id == "" then return end
    local ids = (ev and ev.ids) or (ev and ev.payload and ev.payload.ids)
    if type(ids) == "table" then
      for _, id in ipairs(ids) do
        state_map[record_key(block_id, id)] = nil
      end
    else
      local prefix = block_id .. "\0"
      for k, _ in pairs(state_map) do
        if k:sub(1, #prefix) == prefix then
          state_map[k] = nil
        end
      end
    end
  end

  function self.handle_block_closed(ctx, ev)
    local block_id = (ev and ev.block_id) or (ctx and ctx.block_id) or ""
    if block_id == "" then return end
    local prefix = block_id .. "\0"
    for k, _ in pairs(state_map) do
      if k:sub(1, #prefix) == prefix then
        state_map[k] = nil
      end
    end
  end

  function self.handle_session_destroyed(ctx, ev)
    local session_id = (ev and ev.session_id) or (ctx and ctx.session_id) or ""
    if session_id == "" then return end
    for k, entry in pairs(state_map) do
      if entry.session_id == session_id then
        state_map[k] = nil
      end
    end
  end

  function self._state_count()
    local n = 0
    for _ in pairs(state_map) do n = n + 1 end
    return n
  end

  return self
end

-- Attach live OSC 7501 handlers to Rex via `rex.on`.
function M.attach(opts)
  opts = opts or {}
  local file = opts.config_file
  local env = opts.env or config.default_env()

  -- Validate configuration up front so misconfigurations fail fast on startup.
  local initial_cfg = config.load(file, env)
  config.require_endpoint(initial_cfg)

  local watcher = M.new({
    load_config = function()
      return config.load(file, env)
    end,
    resolve_context = opts.resolve_context,
    dispatch = opts.dispatch,
    log = opts.log,
  })

  rex.on("terminal.program_status_changed", function(ctx, ev)
    watcher.handle_status_changed(ctx, ev)
  end)

  rex.on("terminal.program_status_removed", function(ctx, ev)
    watcher.handle_status_removed(ctx, ev)
  end)

  rex.on("block_closed", function(ctx, ev)
    watcher.handle_block_closed(ctx, ev)
  end)

  rex.on("session_destroyed", function(ctx, ev)
    watcher.handle_session_destroyed(ctx, ev)
  end)

  rex.log("info", string.format(
    "rex-bark-notify: watching OSC 7501 (locale=%s; enabled=%s)",
    initial_cfg.locale,
    tostring(initial_cfg.enabled)
  ))
  return watcher
end

return M
