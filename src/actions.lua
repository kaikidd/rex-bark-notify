-- Optional Rex Command Palette actions for ~/.config/rex/init.lua.
-- Usage in ~/.config/rex/init.lua:
--   package.path = "/path/to/rex-bark-notify/?.lua;" .. package.path
--   require("src.actions").register()

local util = require("src.util")
local config = require("src.config")
local message = require("src.message")
local bark = require("src.bark")

local M = {}

local function run_check(config_file)
  local file = config.config_path(config_file)
  local cfg = config.load(file)
  config.require_endpoint(cfg)
  return {
    valid = true,
    locale = cfg.locale,
    enabled = cfg.enabled,
    config = file or "(env)",
  }
end

local function run_preview(config_file, state)
  local file = config.config_path(config_file)
  local cfg = config.load(file, nil, { allow_missing = true })
  local ev, ctx = message.sample_event(state or "done")
  local notification = message.build(cfg, ev, ctx)
  if not notification then
    return { skipped = true, reason = "state disabled" }
  end
  return notification.payload
end

local function run_test(config_file, state)
  state = state or "done"
  local file = config.config_path(config_file)
  local cfg = config.load(file)
  local ev, ctx = message.sample_event(state)
  local notification = message.build(cfg, ev, ctx, { force = true, no_id = true })
  notification.payload.title = "[TEST / 测试] " .. (notification.payload.title or "Rex Bark")
  local res = bark.send_sync(cfg, notification.payload)
  return {
    sent = true,
    state = state,
    attempts = res.attempts,
  }
end

local function wrap_action(fn)
  return function(_, args)
    local ok, res = pcall(fn, args or {})
    if not ok then
      error(util.format_error(res), 0)
    end
    return res
  end
end

function M.register(opts)
  opts = opts or {}
  local default_config = opts.config

  rex.action{
    name = "bark_check",
    title = "Check Bark Configuration / 检查 Bark 配置",
    category = "Bark Notify",
    keywords = "bark notify check config",
    run = wrap_action(function()
      return run_check(default_config)
    end),
  }

  rex.action{
    name = "bark_preview",
    title = "Preview Bark Notification / 预览 Bark 通知",
    category = "Bark Notify",
    keywords = "bark notify preview",
    args = { state = "string?" },
    run = wrap_action(function(args)
      return run_preview(default_config, args.state)
    end),
  }

  rex.action{
    name = "bark_test_done",
    title = "Send Bark Done Test / 发送完成测试通知",
    category = "Bark Notify",
    keywords = "bark notify test done",
    run = wrap_action(function()
      return run_test(default_config, "done")
    end),
  }

  rex.action{
    name = "bark_test_blocked",
    title = "Send Bark Blocked Test / 发送待处理测试通知",
    category = "Bark Notify",
    keywords = "bark notify test blocked",
    run = wrap_action(function()
      return run_test(default_config, "blocked")
    end),
  }

  rex.action{
    name = "bark_test_error",
    title = "Send Bark Error Test / 发送出错测试通知",
    category = "Bark Notify",
    keywords = "bark notify test error",
    run = wrap_action(function()
      return run_test(default_config, "error")
    end),
  }
end

return M
