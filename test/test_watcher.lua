local config = require("src.config")
local watcher = require("src.watcher")

return function(T)
  T.test("extract_view_context strictly matches block_id and ignores other focused blocks", function()
    local view = {
      session_id = "session:1",
      label = "prod-api",
      active_window_id = "window:1",
      windows = {
        {
          window_id = "window:1",
          label = "Editor",
          focused_block_id = "block:focused",
          layers = {
            {
              blocks = {
                { block_id = "block:focused", label = "WRONG FOCUSED LABEL" },
              },
            },
          },
        },
        {
          window_id = "window:2",
          label = "Agent Tab",
          focused_block_id = "block:bg",
          layers = {
            {
              blocks = {
                { block_id = "block:bg", label = "Fix Migration" },
              },
            },
          },
        },
      },
    }

    local ctx = watcher.extract_view_context(view, "session:1", "block:bg")
    T.eq(ctx.session_label, "prod-api")
    T.eq(ctx.window_id, "window:2")
    T.eq(ctx.window_label, "Agent Tab")
    T.eq(ctx.block_label, "Fix Migration")

    local missing = watcher.extract_view_context(view, "session:1", "block:unknown")
    T.eq(missing.session_label, "prod-api")
    T.eq(missing.block_label, "", "must not borrow focused block label")
  end)

  T.test("watcher deduplicates, rate-limits, isolates child ids, and cleans up", function()
    local clock = 10000
    local sent = {}
    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      dedup_window_ms = 5000,
      rate_limit_ms = 1000,
    })

    local w = watcher.new({
      load_config = function() return cfg end,
      now_ms = function() return clock end,
      resolve_context = function(ctx)
        return {
          session_id = ctx.session_id,
          session_label = "work",
          block_id = ctx.block_id,
          block_label = "agent",
        }
      end,
      dispatch = function(_, notification, done)
        sent[#sent + 1] = notification
        done({ attempts = 1 }, nil)
      end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:b1" }

    -- 1. working is ignored
    local ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "working", msg = "Thinking" },
    })
    T.eq(ok, false)
    T.eq(reason, "ignored_state")
    T.eq(#sent, 0)

    -- 2. blocked dispatches
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "blocked", kind = "permission", msg = "Run rm?" },
    })
    T.eq(ok, true)
    T.eq(reason, "dispatched")
    T.eq(#sent, 1)

    -- 3. exact duplicate within dedup_window_ms is suppressed
    clock = clock + 2000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "blocked", kind = "permission", msg = "Run rm?" },
    })
    T.eq(ok, false)
    T.eq(reason, "deduped")
    T.eq(#sent, 1)

    -- 4. child record id="worker/1" on SAME block is independent and dispatches immediately
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "blocked", kind = "question", title = "Worker 1" },
    })
    T.eq(ok, true)
    T.eq(#sent, 2)

    -- 5. rapid different state on same record within rate_limit_ms is rate-limited
    clock = clock + 300 -- only 300ms since worker/1 notified
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "error", title = "Worker 1", msg = "Boom" },
    })
    T.eq(ok, false)
    T.eq(reason, "rate_limited")
    T.eq(#sent, 2)

    -- 6. after rate_limit_ms passes, error dispatches
    clock = clock + 1000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "error", title = "Worker 1", msg = "Boom" },
    })
    T.eq(ok, true)
    T.eq(#sent, 3)

    -- 7. program_status_removed cleans up specific record id
    T.eq(w._state_count(), 2)
    w.handle_status_removed(ctx, { ids = { "worker/1" } })
    T.eq(w._state_count(), 1)

    -- 8. block_closed cleans up remaining entries for block
    w.handle_block_closed(ctx, { block_id = "block:b1" })
    T.eq(w._state_count(), 0)
  end)
end
