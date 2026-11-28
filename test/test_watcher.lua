local config = require("src.config")
local watcher = require("src.watcher")

local function make_fake_scheduler()
  local timers = {}
  local function after(sec, fn)
    local t = { delay = sec, fn = fn, cancelled = false, fired = false }
    function t:cancel() self.cancelled = true end
    timers[#timers + 1] = t
    return t
  end
  local function flush_all()
    local i = 1
    while i <= #timers do
      local t = timers[i]
      if not t.cancelled and not t.fired then
        t.fired = true
        t.fn()
      end
      i = i + 1
    end
  end
  return after, flush_all, timers
end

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
    local dismissed = {}
    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      dedup_window_ms = 5000,
      rate_limit_ms = 1000,
      grace_ms = 0,
      min_working_ms = 0,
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
      dismiss = function(_, bark_id, done)
        dismissed[#dismissed + 1] = bark_id
        done({ attempts = 1 }, nil)
      end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000a1b2c3" }

    -- 1. working is ignored and does not dismiss when nothing was pushed
    local ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "working", msg = "Thinking" },
    })
    T.eq(ok, false)
    T.eq(reason, "working")
    T.eq(#sent, 0)
    T.eq(#dismissed, 0)

    -- 2. blocked dispatches with stable Bark id
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "blocked", kind = "permission", msg = "Run rm?" },
    })
    T.eq(ok, true)
    T.eq(reason, "dispatched")
    T.eq(#sent, 1)
    T.truthy(sent[1].bark_id and #sent[1].bark_id > 0)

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

    -- 4. child record id="worker/1" on SAME block is independent and has its own Bark id
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "blocked", kind = "question", title = "Worker 1" },
    })
    T.eq(ok, true)
    T.eq(#sent, 2)
    T.truthy(sent[2].bark_id ~= sent[1].bark_id)

    -- 5. rapid different state on same record within rate_limit_ms is rate-limited
    clock = clock + 300
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "error", title = "Worker 1", msg = "Boom" },
    })
    T.eq(ok, false)
    T.eq(reason, "rate_limited")
    T.eq(#sent, 2)

    -- 6. after rate_limit_ms passes, error dispatches reusing worker/1 Bark id (in-place overwrite)
    clock = clock + 1000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "error", title = "Worker 1", msg = "Boom" },
    })
    T.eq(ok, true)
    T.eq(#sent, 3)
    T.eq(sent[3].bark_id, sent[2].bark_id, "same record reuses Bark id for in-place update")

    -- 7. program_status_removed dismisses worker/1 notification and cleans up entry
    T.eq(w._state_count(), 2)
    w.handle_status_removed(ctx, { ids = { "worker/1" } })
    T.eq(w._state_count(), 1)
    T.eq(#dismissed, 1)
    T.eq(dismissed[1], sent[3].bark_id)

    -- 8. block_closed dismisses remaining root entry and cleans up
    w.handle_block_closed(ctx, { block_id = ctx.block_id })
    T.eq(w._state_count(), 0)
    T.eq(#dismissed, 2)
    T.eq(dismissed[2], sent[1].bark_id)
  end)

  T.test("Feature 1 & 2: grace period cancels if handled at desk, dispatches if unhandled, auto-dismisses on resume", function()
    local clock = 100000
    local sent = {}
    local dismissed = {}
    local after, flush_all, timers = make_fake_scheduler()
    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      grace_ms = 8000,
      min_working_ms = 0,
      auto_dismiss = true,
      states = {
        error = { enabled = true, grace_ms = 0 },
      },
    })

    local w = watcher.new({
      load_config = function() return cfg end,
      now_ms = function() return clock end,
      after = after,
      resolve_context = function(ctx)
        return { session_id = ctx.session_id, session_label = "proj", block_id = ctx.block_id, block_label = "Claude" }
      end,
      dispatch = function(_, n, done)
        sent[#sent + 1] = n
        done({ attempts = 1 }, nil)
      end,
      dismiss = function(_, id, done)
        dismissed[#dismissed + 1] = id
        done({ attempts = 1 }, nil)
      end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000bbbbbb" }

    -- Case A: blocked arrives -> scheduled (8s grace), user approves in 2s -> working cancels timer, 0 pushes, 0 dismiss!
    local ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "blocked", kind = "permission", msg = "Run tests?" },
    })
    T.eq(ok, true)
    T.eq(reason, "scheduled")
    T.eq(#sent, 0)
    T.eq(timers[1].delay, 8)

    -- Duplicate ping during grace period keeps same timer (does not schedule a second one)
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "blocked", kind = "permission", msg = "Run tests?" },
    })
    T.eq(ok, false)
    T.eq(reason, "pending_same")
    T.eq(#timers, 1)

    clock = clock + 2000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "working", msg = "Running tests" },
    })
    T.eq(reason, "cancelled_pending")
    T.eq(timers[1].cancelled, true)
    flush_all()
    T.eq(#sent, 0, "cancelled grace timer must not send")
    T.eq(#dismissed, 0, "never-sent notification must not dismiss")

    -- Case B: blocked arrives, user is away -> grace period expires -> dispatches -> later user returns (working) -> auto-dismiss!
    clock = clock + 20000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "blocked", kind = "question", msg = "Deploy?" },
    })
    T.eq(reason, "scheduled")
    clock = clock + 8000
    flush_all()
    T.eq(#sent, 1)
    local sent_id = sent[1].bark_id
    T.truthy(sent_id)

    -- User handles it at desk -> state=working -> auto-dismisses the lock-screen notification!
    clock = clock + 5000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "working", msg = "Deploying" },
    })
    T.eq(reason, "dismissed")
    T.eq(#dismissed, 1)
    T.eq(dismissed[1], sent_id)

    -- Case C: states.error.grace_ms = 0 dispatches immediately without waiting for timer
    clock = clock + 2000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "error", msg = "Deploy failed" },
    })
    T.eq(ok, true)
    T.eq(reason, "dispatched")
    T.eq(#sent, 2)
    T.eq(sent[2].bark_id, sent_id)
  end)

  T.test("Feature 3: working duration tracking and min_working_ms short-task filter", function()
    local clock = 500000
    local sent = {}
    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      grace_ms = 0,
      min_working_ms = 15000,
      rate_limit_ms = 0,
    })

    local w = watcher.new({
      load_config = function() return cfg end,
      now_ms = function() return clock end,
      resolve_context = function(ctx)
        return { session_id = ctx.session_id, session_label = "app", block_id = ctx.block_id, block_label = "Codex" }
      end,
      dispatch = function(_, n, done)
        sent[#sent + 1] = n
        done({ attempts = 1 }, nil)
      end,
      dismiss = function(_, _, done) done({ attempts = 1 }, nil) end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000cccccc" }

    -- 1. Quick task: working -> 4s -> done (< 15s) => skipped!
    w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "working" } })
    clock = clock + 4000
    local ok, reason = w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "done", msg = "Quick answer" } })
    T.eq(ok, false)
    T.eq(reason, "too_short")
    T.eq(#sent, 0)

    -- 2. Quick blocked: working -> 3s -> blocked (< 15s) => NEVER filtered! And preserves working start time!
    clock = clock + 5000
    w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "working" } })
    clock = clock + 3000
    ok, reason = w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "blocked", kind = "permission", msg = "Edit file?" } })
    T.eq(ok, true)
    T.eq(reason, "dispatched")
    T.eq(#sent, 1)
    T.eq(sent[1].variables.duration, "3秒")

    -- Resumes working for 20s more -> total task duration = 23s (>= 15s) -> done notifies with 23s!
    clock = clock + 5000
    w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "working" } })
    clock = clock + 15000
    ok, reason = w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "done", msg = "Big refactor complete" } })
    T.eq(ok, true)
    T.eq(reason, "dispatched")
    T.eq(#sent, 2)
    T.eq(sent[2].variables.duration, "23秒")
    T.match(sent[2].payload.body, "耗时: 23秒")

    -- 3. Quick error (< 15s) is NEVER filtered
    clock = clock + 5000
    w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "working" } })
    clock = clock + 2000
    ok, reason = w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "error", msg = "Crash" } })
    T.eq(ok, true)
    T.eq(#sent, 3)

    -- 4. done without prior working (e.g. watcher restarted mid-task) is NOT dropped
    local ctx2 = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000dddddd" }
    ok, reason = w.handle_status_changed(ctx2, { name = "program_status_changed", id = "", record = { effective_app = "codex", state = "done", msg = "Finished" } })
    T.eq(ok, true)
    T.eq(#sent, 4)
    T.eq(sent[4].variables.duration, "")
  end)

  T.test("regression: worker/1 and worker_1 in same terminal keep distinct Bark IDs across update and dismiss", function()
    local clock = 200000
    local sent = {}
    local dismissed = {}
    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      grace_ms = 0,
      min_working_ms = 0,
      rate_limit_ms = 0,
      auto_dismiss = true,
    })

    local w = watcher.new({
      load_config = function() return cfg end,
      now_ms = function() return clock end,
      resolve_context = function(ctx)
        return { session_id = ctx.session_id, session_label = "app", block_id = ctx.block_id, block_label = "Agent" }
      end,
      dispatch = function(_, n, done)
        sent[#sent + 1] = n
        done({ attempts = 1 }, nil)
      end,
      dismiss = function(_, id, done)
        dismissed[#dismissed + 1] = id
        done({ attempts = 1 }, nil)
      end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000eeeeee" }

    -- Both worker/1 and worker_1 enter blocked in the same terminal block
    w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "blocked", kind = "permission", msg = "Slash worker" },
    })
    w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker_1",
      record = { effective_app = "claude-code", state = "blocked", kind = "question", msg = "Underscore worker" },
    })

    T.eq(#sent, 2)
    local id_slash = sent[1].bark_id
    local id_under = sent[2].bark_id
    T.truthy(id_slash ~= id_under, "worker/1 and worker_1 must not share a Bark ID")

    -- worker/1 transitions from blocked -> done: must reuse id_slash
    clock = clock + 1000
    w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "done", msg = "Slash done" },
    })
    T.eq(#sent, 3)
    T.eq(sent[3].bark_id, id_slash, "worker/1 done must reuse its own Bark ID")

    -- worker/1 resumes working: must dismiss ONLY id_slash, NOT id_under
    clock = clock + 1000
    w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "worker/1",
      record = { effective_app = "claude-code", state = "working" },
    })
    T.eq(#dismissed, 1)
    T.eq(dismissed[1], id_slash)
    T.truthy(dismissed[1] ~= id_under)
  end)

  T.test("Feature 4: two-stage Gentle -> Critical escalation with program_status confirmation", function()
    local clock = 300000
    local sent = {}
    local dismissed = {}
    local after, flush_all = make_fake_scheduler()
    local live_records = {}

    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      grace_ms = 0,
      min_working_ms = 0,
      rate_limit_ms = 0,
      notification = { level = "critical", call = "1", sound = "alarm", volume = 5 },
      escalation = {
        enabled = true,
        after_ms = 60000,
        states = { "blocked" },
        initial_notification = { level = "timeSensitive", call = "0", sound = "minuet" },
        notification = { level = "critical", call = "1", sound = "alarm", volume = 6 },
      },
    })

    local w = watcher.new({
      load_config = function() return cfg end,
      now_ms = function() return clock end,
      after = after,
      query_program_status = function() return live_records end,
      resolve_context = function(ctx)
        return { session_id = ctx.session_id, session_label = "proj", block_id = ctx.block_id, block_label = "Claude" }
      end,
      dispatch = function(_, n, done)
        sent[#sent + 1] = n
        done({ attempts = 1 }, nil)
      end,
      dismiss = function(_, id, done)
        dismissed[#dismissed + 1] = id
        done({ attempts = 1 }, nil)
      end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000111111" }

    -- 1. First blocked sends GENTLE notification (overrides global critical/call=1)
    live_records = {
      { id = "", effective_app = "claude-code", state = "blocked", kind = "permission", msg = "Approve deploy?" },
    }
    w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = live_records[1],
    })
    T.eq(#sent, 1)
    T.eq(sent[1].payload.level, "timeSensitive")
    T.eq(sent[1].payload.call, "0")
    T.eq(sent[1].payload.sound, "minuet")

    -- 2. After 60s, live_records still shows same blocked => ESCALATES to critical + alarm with same Bark id!
    clock = clock + 60000
    flush_all()
    T.eq(#sent, 2)
    T.eq(sent[2].payload.level, "critical")
    T.eq(sent[2].payload.call, "1")
    T.eq(sent[2].payload.sound, "alarm")
    T.eq(sent[2].payload.volume, "6")
    T.eq(sent[2].bark_id, sent[1].bark_id, "escalated push updates in place via same Bark id")

    -- 3. New blocked where live_records has already changed before timer fires => escalation aborts!
    clock = clock + 5000
    w.handle_status_changed(ctx, { name = "program_status_changed", id = "", record = { effective_app = "claude-code", state = "working" } })
    T.eq(#dismissed, 1)
    clock = clock + 5000
    w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "claude-code", state = "blocked", kind = "question", msg = "Continue?" },
    })
    T.eq(#sent, 3)
    -- Simulate terminal already moved on without event arriving yet
    live_records = { { id = "", effective_app = "claude-code", state = "working" } }
    clock = clock + 60000
    flush_all()
    T.eq(#sent, 3, "secondary confirmation abort must prevent false escalation")
  end)

  T.test("Feature 5 & 6: live mute suppresses notifications and screen_excerpt captures + redacts when msg missing", function()
    local clock = 400000
    local sent = {}
    local capture_calls = 0
    local current_mute = nil

    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      grace_ms = 0,
      min_working_ms = 0,
      rate_limit_ms = 0,
      screen_excerpt = {
        enabled = true,
        only_when_msg_missing = true,
        lines = 2,
        max_chars = 200,
        target = "both",
      },
    })

    local w = watcher.new({
      load_config = function() return cfg end,
      load_mute = function() return current_mute end,
      now_ms = function() return clock end,
      capture_screen = function()
        capture_calls = capture_calls + 1
        return "line0\nFATAL: auth failed for sk-proj-1234567890abcdefghij\nRetry with new key\n$"
      end,
      resolve_context = function(ctx)
        return { session_id = ctx.session_id, session_label = "api", block_id = ctx.block_id, block_label = "Build" }
      end,
      dispatch = function(_, n, done)
        sent[#sent + 1] = n
        done({ attempts = 1 }, nil)
      end,
      dismiss = function(_, _, done) done({ attempts = 1 }, nil) end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000222222" }

    -- Muted block is skipped
    current_mute = { blocks = { [ctx.block_id] = true }, sessions = {} }
    local ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "codex", state = "error" },
    })
    T.eq(ok, false)
    T.eq(reason, "muted_block")
    T.eq(#sent, 0)
    T.eq(capture_calls, 0)

    -- Unmuted + missing msg -> captures screen, redacts token, fills both body and copy!
    current_mute = nil
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "codex", state = "error" },
    })
    T.eq(ok, true)
    T.eq(capture_calls, 1)
    T.match(sent[1].payload.body, "FATAL: auth failed for %[REDACTED%]")
    T.match(sent[1].payload.body, "Retry with new key")
    T.falsy(sent[1].payload.body:find("sk-proj-1234567890", 1, true))
    T.eq(sent[1].payload.copy, "FATAL: auth failed for [REDACTED]\nRetry with new key")

    -- When record.msg IS present and only_when_msg_missing=true -> does NOT call capture_screen
    clock = clock + 5000
    ok, reason = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "codex", state = "done", msg = "Explicit message" },
    })
    T.eq(ok, true)
    T.eq(capture_calls, 1, "must not capture screen when msg is already present")
    T.eq(sent[2].payload.copy, nil)
  end)

  T.test("regression: screen_excerpt target=both redacts JSON keys and spaced/escaped quoted passwords in body and copy", function()
    local clock = 450000
    local sent = {}
    local cfg = config.normalize({
      bark_url = "https://api.day.app/realkey",
      grace_ms = 0,
      min_working_ms = 0,
      rate_limit_ms = 0,
      screen_excerpt = {
        enabled = true,
        only_when_msg_missing = true,
        lines = 3,
        max_chars = 240,
        target = "both",
      },
    })

    local w = watcher.new({
      load_config = function() return cfg end,
      now_ms = function() return clock end,
      capture_screen = function()
        return table.concat({
          [=[{"user":"alice","password":"example \"quoted\" secret"}]=],
          [=[{"api_key": "fake-generic-credential"}]=],
          [=[DB_PASSWORD="example demo value"]=],
        }, "\n")
      end,
      resolve_context = function(ctx)
        return { session_id = ctx.session_id, session_label = "api", block_id = ctx.block_id, block_label = "Deploy" }
      end,
      dispatch = function(_, n, done)
        sent[#sent + 1] = n
        done({ attempts = 1 }, nil)
      end,
      dismiss = function(_, _, done) done({ attempts = 1 }, nil) end,
      log = function() end,
    })

    local ctx = { session_id = "session:s1", block_id = "block:01a20000-0000-7000-8000-000000333333" }
    local ok = w.handle_status_changed(ctx, {
      name = "program_status_changed",
      id = "",
      record = { effective_app = "codex", state = "error" },
    })
    T.eq(ok, true)
    T.eq(#sent, 1)

    local body = sent[1].payload.body
    local copy = sent[1].payload.copy
    for _, field_val in ipairs({ body, copy }) do
      T.truthy(field_val and field_val ~= "")
      for _, leaked in ipairs({ "example", "quoted", "secret", "fake-generic-credential", "demo", "value" }) do
        T.falsy(field_val:find(leaked, 1, true), "leaked fragment '" .. leaked .. "' in: " .. field_val)
      end
      T.truthy(field_val:find([=["user":"alice"]=], 1, true), "non-sensitive field preserved")
      T.truthy(field_val:find([=["password":"[REDACTED]"]=], 1, true), "JSON password redacted")
      T.truthy(field_val:find([=["api_key": "[REDACTED]"]=], 1, true), "JSON api_key redacted")
      T.truthy(field_val:find([=[DB_PASSWORD="[REDACTED]"]=], 1, true), "spaced DB_PASSWORD redacted")
    end
  end)
end
