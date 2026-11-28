-- Rex OSC 7501 live event watcher with:
--   1. In-place Bark updates (`id`) + automatic lock-screen recall (`delete: "1"`)
--   2. Grace-period anti-disturbance (`grace_ms` via `rex.after`, cancelled if handled at desk)
--   3. Working duration tracking (`{duration}`) + short-task filter (`min_working_ms`)
--   4. Two-stage Gentle -> Critical escalation with `program_status` secondary confirmation
--   5. Live runtime mute / Do-Not-Disturb checks (`src/mute.lua`)
--   6. Opt-in terminal screen tail capture & secret redaction (`com.superlogical.terminal.format`)

local util = require("src.util")
local config = require("src.config")
local message = require("src.message")
local bark = require("src.bark")
local mute = require("src.mute")
local screen = require("src.screen")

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

-- Live Rex `com.superlogical.terminal.program_status` query safe to call from `rex.after` timers.
function M.query_rex_program_status(session_id, block_id)
  if not (_G.rex and _G.rex.call) or session_id == "" or block_id == "" then
    return nil
  end
  local res = _G.rex.call(TERMINAL_CREATOR .. ".program_status", {
    session_id = session_id,
    block_id = block_id,
    args = {},
  })
  if type(res) == "table" and type(res.records) == "table" then
    return res.records
  end
  return nil
end

-- Live Rex `com.superlogical.terminal.format` plain-text screen capture.
function M.capture_rex_screen(session_id, block_id)
  if not (_G.rex and _G.rex.call) or session_id == "" or block_id == "" then
    return nil
  end
  local res = _G.rex.call(TERMINAL_CREATOR .. ".format", {
    session_id = session_id,
    block_id = block_id,
    args = { format = "text", trim = true },
  })
  if type(res) == "table" and type(res.content) == "string" then
    return res.content
  end
  return nil
end

-- Check whether a list of OSC 7501 records still has `rec_id` in the exact same `state` & `sig`.
function M.record_matches_still(records, rec_id, expected_state, expected_sig)
  if type(records) ~= "table" then return false end
  for _, rec in ipairs(records) do
    if type(rec) == "table" then
      local id = util.trim(rec.id or "")
      if id == rec_id then
        local st = type(rec.state) == "string" and rec.state:lower() or ""
        if st == expected_state and make_signature(st, rec) == expected_sig then
          return true
        end
        return false
      end
    end
  end
  return false
end

-- Create a stateful OSC 7501 event processor (testable offline without Rex).
function M.new(opts)
  opts = opts or {}
  local load_cfg = opts.load_config
  local resolve_ctx = opts.resolve_context or M.resolve_rex_context
  local query_status = opts.query_program_status or M.query_rex_program_status
  local capture_screen = opts.capture_screen or M.capture_rex_screen
  local mute_file = opts.mute_file
  local load_mute = opts.load_mute or function(now_sec)
    if not mute_file or mute_file == "" then return nil end
    return mute.load(mute_file, now_sec)
  end
  local dispatch = opts.dispatch or function(cfg, notification, done)
    bark.send_async(cfg, notification.payload, done)
  end
  local dismiss = opts.dismiss or function(cfg, bark_id, done)
    bark.dismiss_async(cfg, bark_id, done)
  end
  local after_fn = opts.after
  if after_fn == nil and _G.rex and _G.rex.after then
    after_fn = _G.rex.after
  end
  local now_ms = opts.now_ms or function(record)
    if type(record) == "table" and type(record.updated_at) == "string" then
      local parsed = util.parse_rfc3339_ms(record.updated_at)
      if parsed then return parsed end
    end
    return os.time() * 1000
  end
  local log_fn = opts.log or function(level, msg)
    if _G.rex and _G.rex.log then
      _G.rex.log(level, msg)
    else
      io.stderr:write(string.format("[%s] %s\n", level, msg))
    end
  end

  -- Map of `block_id\0record_id` -> {
  --   session_id, block_id, record_id,
  --   working_started_ms, signature, last_notified_ms,
  --   active_bark_id,
  --   pending = { timer, token, signature, state },
  --   escalation = { timer, token, signature, state }
  -- }
  local state_map = {}
  local runtime = { token_seq = 0 }

  local function get_or_create(key, session_id, block_id, rec_id)
    local entry = state_map[key]
    if not entry then
      entry = {
        session_id = session_id,
        block_id = block_id,
        record_id = rec_id,
      }
      state_map[key] = entry
    else
      if session_id ~= "" then entry.session_id = session_id end
    end
    return entry
  end

  local function cancel_timer_slot(entry, slot)
    if not entry or not entry[slot] then return false end
    local timer = entry[slot].timer
    entry[slot] = nil
    if timer and type(timer.cancel) == "function" then
      pcall(function() timer:cancel() end)
    end
    return true
  end

  local function cancel_all_timers(entry)
    local had_pending = cancel_timer_slot(entry, "pending")
    local had_esc = cancel_timer_slot(entry, "escalation")
    return had_pending, had_esc
  end

  local function check_muted(session_id, block_id, now_val)
    local mstate = load_mute(math.floor(now_val / 1000))
    if not mstate then return false, nil end
    return mute.is_muted(mstate, session_id, block_id, math.floor(now_val / 1000))
  end

  local function maybe_dismiss(entry, cfg_override)
    if not entry or not entry.active_bark_id then return false end
    local bark_id = entry.active_bark_id
    entry.active_bark_id = nil

    local cfg = cfg_override
    if not cfg then
      local ok_cfg, loaded = pcall(load_cfg)
      if not ok_cfg then
        log_fn("error", "rex-bark-notify: " .. util.format_error(loaded))
        return false
      end
      cfg = loaded
    end
    if not cfg.auto_dismiss then return false end

    dismiss(cfg, bark_id, function(_, err)
      if err then
        log_fn("warn", "rex-bark-notify: dismiss failed: " .. tostring(err))
      else
        log_fn("info", "rex-bark-notify: dismissed (" .. bark_id .. ")")
      end
    end)
    return true
  end

  local self = {}

  function self.handle_status_changed(ctx, ev)
    local block_id = (ctx and ctx.block_id) or (ev and ev.block_id) or ""
    local session_id = (ctx and ctx.session_id) or (ev and ev.session_id) or ""
    local record, rec_id = message.extract_record(ev)
    if not record then return false, "no_record" end

    local key = record_key(block_id, rec_id)
    local raw_state = type(record.state) == "string" and record.state:lower() or ""
    local now = now_ms(record)
    local state = message.event_state(ev)

    if not state then
      local entry = state_map[key]
      if raw_state == "working" then
        entry = get_or_create(key, session_id, block_id, rec_id)
        local had_pending = cancel_all_timers(entry)
        entry.signature = nil
        if entry.working_started_ms == nil then
          entry.working_started_ms = now
        end
        local dismissed = maybe_dismiss(entry)
        if had_pending then return false, "cancelled_pending" end
        if dismissed then return false, "dismissed" end
        return false, "working"
      elseif raw_state == "idle" then
        if entry then
          local had_pending = cancel_all_timers(entry)
          entry.signature = nil
          entry.working_started_ms = nil
          local dismissed = maybe_dismiss(entry)
          if had_pending then return false, "cancelled_pending" end
          if dismissed then return false, "dismissed" end
        end
        return false, "idle"
      end
      if entry then
        cancel_all_timers(entry)
        entry.signature = nil
      end
      return false, "ignored_state"
    end

    local ok_cfg, cfg = pcall(load_cfg)
    if not ok_cfg then
      log_fn("error", "rex-bark-notify: " .. util.format_error(cfg))
      return false, "config_error"
    end

    local entry = get_or_create(key, session_id, block_id, rec_id)
    local elapsed_ms = nil
    if entry.working_started_ms ~= nil then
      elapsed_ms = math.max(0, now - entry.working_started_ms)
    end

    -- Short-task filter applies only to `done` when we observed `working` start time.
    -- `blocked` and `error` always notify regardless of duration.
    if state == "done" and elapsed_ms ~= nil and cfg.min_working_ms > 0 and elapsed_ms < cfg.min_working_ms then
      cancel_all_timers(entry)
      entry.working_started_ms = nil
      entry.signature = nil
      maybe_dismiss(entry, cfg)
      return false, "too_short"
    end

    -- Task finished or failed: clear working start so next run starts fresh.
    -- Keep `working_started_ms` across `blocked` so total task duration is preserved.
    local saved_working_started = entry.working_started_ms
    if state == "done" or state == "error" then
      entry.working_started_ms = nil
    end

    if not cfg.enabled then
      cancel_all_timers(entry)
      return false, "disabled"
    end

    local muted, mute_reason = check_muted(session_id, block_id, now)
    if muted then
      cancel_all_timers(entry)
      return false, "muted_" .. tostring(mute_reason)
    end

    local sig = make_signature(state, record)

    if entry.signature == sig and entry.last_notified_ms ~= nil
      and cfg.dedup_window_ms > 0 and (now - entry.last_notified_ms) < cfg.dedup_window_ms
    then
      return false, "deduped"
    end

    -- Same state/message already waiting in grace period: keep existing countdown.
    if entry.pending and entry.pending.signature == sig then
      return false, "pending_same"
    end

    -- A new state/message replaces any old pending or escalation timer for this record.
    cancel_all_timers(entry)

    -- Resolve context immediately while `ctx` is scoped to the event's session.
    local resolved_ctx = resolve_ctx(ctx, ev) or { session_id = session_id, block_id = block_id }
    if elapsed_ms ~= nil then
      resolved_ctx.duration_ms = elapsed_ms
    end

    -- Opt-in terminal screen tail capture + secret redaction when msg is missing (or always).
    if cfg.screen_excerpt and cfg.screen_excerpt.enabled then
      local has_msg = util.sanitize_untrusted(record.msg or "") ~= ""
      if (not cfg.screen_excerpt.only_when_msg_missing) or (not has_msg) then
        local ok_cap, raw_screen = pcall(capture_screen, session_id, block_id)
        if ok_cap and type(raw_screen) == "string" and raw_screen ~= "" then
          local excerpt = screen.extract_tail(raw_screen, cfg.screen_excerpt.lines, cfg.screen_excerpt.max_chars)
          if excerpt ~= "" then
            resolved_ctx.screen_excerpt = excerpt
          end
        end
      end
    end

    local will_escalate = cfg.escalation and cfg.escalation.enabled and cfg.escalation.states[state] and after_fn ~= nil
    local build_opts = {}
    if will_escalate and cfg.escalation.initial_notification then
      build_opts.extra_notification = cfg.escalation.initial_notification
    end

    local ok_build, notification = pcall(message.build, cfg, ev, resolved_ctx, build_opts)
    if not ok_build then
      log_fn("error", "rex-bark-notify: " .. util.format_error(notification))
      return false, "build_error"
    end
    if not notification then
      return false, "filtered"
    end

    local state_cfg = cfg.states and cfg.states[state]
    local effective_grace_ms = (state_cfg and state_cfg.grace_ms ~= nil) and state_cfg.grace_ms or cfg.grace_ms

    local function schedule_escalation(esc_cfg)
      if not (esc_cfg.escalation and esc_cfg.escalation.enabled and esc_cfg.escalation.states[state] and after_fn) then
        return
      end
      cancel_timer_slot(entry, "escalation")
      runtime.token_seq = runtime.token_seq + 1
      local esc_token = runtime.token_seq

      local timer = after_fn(esc_cfg.escalation.after_ms / 1000, function()
        if state_map[key] ~= entry or not entry.escalation or entry.escalation.token ~= esc_token then
          return
        end
        entry.escalation = nil

        local ok_latest, latest_cfg = pcall(load_cfg)
        if not ok_latest then
          log_fn("error", "rex-bark-notify: " .. util.format_error(latest_cfg))
          return
        end
        if not latest_cfg.enabled or not (latest_cfg.escalation and latest_cfg.escalation.enabled) then
          return
        end

        local esc_now = now_ms()
        if check_muted(session_id, block_id, esc_now) then
          return
        end

        -- Secondary confirmation via Rex `program_status`: abort if already resolved or changed.
        local ok_q, records = pcall(query_status, session_id, block_id)
        if not ok_q or not M.record_matches_still(records, rec_id, state, sig) then
          return
        end

        -- Update duration to reflect full elapsed time up to escalation.
        local esc_ctx = {}
        for k, v in pairs(resolved_ctx) do esc_ctx[k] = v end
        if saved_working_started ~= nil then
          esc_ctx.duration_ms = math.max(0, esc_now - saved_working_started)
        end

        local ok_eb, esc_notif = pcall(message.build, latest_cfg, ev, esc_ctx, {
          extra_notification = latest_cfg.escalation.notification,
        })
        if not ok_eb or not esc_notif then
          if not ok_eb then
            log_fn("error", "rex-bark-notify: " .. util.format_error(esc_notif))
          end
          return
        end

        entry.last_notified_ms = esc_now
        if esc_notif.bark_id and esc_notif.bark_id ~= "" then
          entry.active_bark_id = esc_notif.bark_id
        end

        dispatch(latest_cfg, esc_notif, function(result, err)
          if err then
            log_fn("error", "rex-bark-notify: escalation failed: " .. tostring(err))
          else
            local attempts = result and result.attempts or 1
            log_fn("info", string.format(
              "rex-bark-notify: escalated (%s; app=%s; attempts=%d)",
              esc_notif.variables.state,
              esc_notif.variables.app_id,
              attempts
            ))
          end
        end)
      end)

      entry.escalation = {
        timer = timer,
        token = esc_token,
        signature = sig,
        state = state,
      }
    end

    local function do_dispatch(dispatch_cfg, dispatch_now)
      if check_muted(session_id, block_id, dispatch_now) then
        return false, "muted"
      end
      if entry.last_notified_ms ~= nil and dispatch_cfg.rate_limit_ms > 0
        and (dispatch_now - entry.last_notified_ms) < dispatch_cfg.rate_limit_ms
      then
        return false, "rate_limited"
      end

      entry.signature = sig
      entry.last_notified_ms = dispatch_now
      if notification.bark_id and notification.bark_id ~= "" then
        entry.active_bark_id = notification.bark_id
      end

      dispatch(dispatch_cfg, notification, function(result, err)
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

      schedule_escalation(dispatch_cfg)
      return true, "dispatched"
    end

    if effective_grace_ms > 0 and after_fn then
      runtime.token_seq = runtime.token_seq + 1
      local my_token = runtime.token_seq

      local timer = after_fn(effective_grace_ms / 1000, function()
        if state_map[key] ~= entry or not entry.pending or entry.pending.token ~= my_token then
          return
        end
        entry.pending = nil
        local ok_latest, latest_cfg = pcall(load_cfg)
        if not ok_latest then
          log_fn("error", "rex-bark-notify: " .. util.format_error(latest_cfg))
          return
        end
        if not latest_cfg.enabled then return end
        do_dispatch(latest_cfg, now_ms())
      end)

      entry.pending = {
        timer = timer,
        token = my_token,
        signature = sig,
        state = state,
      }
      return true, "scheduled"
    end

    return do_dispatch(cfg, now)
  end

  local function cleanup_entry(key)
    local entry = state_map[key]
    if not entry then return end
    cancel_all_timers(entry)
    maybe_dismiss(entry)
    state_map[key] = nil
  end

  function self.handle_status_removed(ctx, ev)
    local block_id = (ctx and ctx.block_id) or (ev and ev.block_id) or ""
    if block_id == "" then return end
    local ids = (ev and ev.ids) or (ev and ev.payload and ev.payload.ids)
    if type(ids) == "table" then
      for _, id in ipairs(ids) do
        cleanup_entry(record_key(block_id, id))
      end
    else
      local prefix = block_id .. "\0"
      local to_remove = {}
      for k, _ in pairs(state_map) do
        if k:sub(1, #prefix) == prefix then
          to_remove[#to_remove + 1] = k
        end
      end
      for _, k in ipairs(to_remove) do cleanup_entry(k) end
    end
  end

  function self.handle_block_closed(ctx, ev)
    local block_id = (ev and ev.block_id) or (ctx and ctx.block_id) or ""
    if block_id == "" then return end
    local prefix = block_id .. "\0"
    local to_remove = {}
    for k, _ in pairs(state_map) do
      if k:sub(1, #prefix) == prefix then
        to_remove[#to_remove + 1] = k
      end
    end
    for _, k in ipairs(to_remove) do cleanup_entry(k) end
  end

  function self.handle_session_destroyed(ctx, ev)
    local session_id = (ev and ev.session_id) or (ctx and ctx.session_id) or ""
    if session_id == "" then return end
    local to_remove = {}
    for k, entry in pairs(state_map) do
      if entry.session_id == session_id then
        to_remove[#to_remove + 1] = k
      end
    end
    for _, k in ipairs(to_remove) do cleanup_entry(k) end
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
    mute_file = opts.mute_file or mute.state_path(file, env),
    resolve_context = opts.resolve_context,
    query_program_status = opts.query_program_status,
    capture_screen = opts.capture_screen,
    dispatch = opts.dispatch,
    dismiss = opts.dismiss,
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
    "rex-bark-notify: watching OSC 7501 (locale=%s; enabled=%s; grace_ms=%d; min_working_ms=%d; auto_dismiss=%s; escalation=%s; screen_excerpt=%s)",
    initial_cfg.locale,
    tostring(initial_cfg.enabled),
    initial_cfg.grace_ms,
    initial_cfg.min_working_ms,
    tostring(initial_cfg.auto_dismiss),
    tostring(initial_cfg.escalation.enabled),
    tostring(initial_cfg.screen_excerpt.enabled)
  ))
  return watcher
end

return M
