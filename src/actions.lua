-- Optional Rex Command Palette actions for ~/.config/rex/init.lua.
-- Usage in ~/.config/rex/init.lua:
--   package.path = "/path/to/rex-bark-notify/?.lua;" .. package.path
--   require("src.actions").register()
--   rex.bind("cmd+shift+m", "bark_mute") -- optional shortcut for Do Not Disturb picker

local util = require("src.util")
local config = require("src.config")
local message = require("src.message")
local bark = require("src.bark")
local mute = require("src.mute")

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

  -- Note: `rex.ui.pick` MUST be called directly inside `run` (never inside `pcall`).
  rex.action{
    name = "bark_mute",
    title = "Bark Notify: Mute / Do Not Disturb… / 免打扰设置…",
    category = "Bark Notify",
    keywords = "bark notify mute dnd snooze silence resume 免打扰 静音",
    args = { choice = "string?" },
    run = function(ctx, args)
      args = args or {}
      ctx = ctx or {}
      local now_sec = os.time()
      local mpath = mute.state_path(default_config)
      local state = mute.load(mpath, now_sec)

      local choice = args.choice
      if choice == nil then
        local global_detail = mute.remaining_text(state.global_until, now_sec, "zh-CN")
        local block_muted = ctx.block_id and state.blocks[ctx.block_id] and "已静音" or ""
        local session_muted = ctx.session_id and state.sessions[ctx.session_id] and "已静音" or ""

        local items = {
          {
            id = "30m",
            title = "静音 30 分钟 / Mute 30m",
            subtitle = "全局暂停推送 30 分钟，到点自动恢复",
            icon = "clock",
            detail = global_detail,
          },
          {
            id = "1h",
            title = "静音 1 小时 / Mute 1h",
            subtitle = "全局暂停推送 1 小时，到点自动恢复",
            icon = "clock",
            detail = global_detail,
          },
        }
        if ctx.block_id and ctx.block_id ~= "" then
          items[#items + 1] = {
            id = "block",
            title = block_muted ~= "" and "取消静音当前窗格 / Unmute Current Block" or "仅静音当前窗格 / Mute Current Block",
            subtitle = util.short_id(ctx.block_id),
            icon = "terminal",
            detail = block_muted,
          }
        end
        if ctx.session_id and ctx.session_id ~= "" then
          items[#items + 1] = {
            id = "session",
            title = session_muted ~= "" and "取消静音当前会话 / Unmute Current Session" or "仅静音当前会话 / Mute Current Session",
            subtitle = util.short_id(ctx.session_id),
            icon = "folder",
            detail = session_muted,
          }
        end
        items[#items + 1] = {
          id = "resume",
          title = "立即恢复全部通知 / Resume All Notifications",
          subtitle = "清除全局、会话和窗格静音状态",
          icon = "star",
        }

        local picked, why = rex.ui.pick{
          title = "Bark Notify · 免打扰 / Do Not Disturb",
          placeholder = "选择静音方式…",
          items = items,
        }
        if picked == nil then
          if why == "cancelled" then
            return { cancelled = true }
          end
          error("bark_mute prompt failed: " .. tostring(why), 0)
        end
        choice = picked
      end

      local ok, res = pcall(mute.apply_choice, mpath, choice, ctx, now_sec)
      if not ok then
        error(util.format_error(res), 0)
      end
      rex.log("info", "rex-bark-notify: mute updated (" .. tostring(res.action) .. ")")
      return res
    end,
  }
end

return M
