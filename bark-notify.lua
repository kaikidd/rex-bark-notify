-- Rex Bark Notify — Pure Lua OSC 7501 Bark notification watcher & CLI for Rex.
--
-- Watch all sessions (official Rex event script pattern):
--   rex do bark-notify.lua --all
--
-- Subcommands:
--   rex do bark-notify.lua cmd=init [config=PATH] [locale=zh-CN|en]
--   rex do bark-notify.lua cmd=check [config=PATH]
--   rex do bark-notify.lua cmd=preview [config=PATH] [state=done|blocked|error] [event=PATH]
--   rex do bark-notify.lua cmd=test [config=PATH] [state=done|blocked|error]
--   rex do bark-notify.lua cmd=event event=PATH [config=PATH]
--   rex do bark-notify.lua cmd=help

-- Ensure local `src.*` modules resolve regardless of working directory (e.g. launchd).
do
  local info = debug and debug.getinfo and debug.getinfo(1, "S")
  local source = info and info.source or ""
  if source ~= "" then
    local script_path = source:sub(1, 1) == "@" and source:sub(2) or source
    local dir = script_path:match("^(.*)[/\\][^/\\]+$")
    if dir and dir ~= "" then
      local sep = package.config:sub(1, 1) or "/"
      package.path = dir .. sep .. "?.lua;" .. package.path
    end
  end
end

local util = require("src.util")
local config = require("src.config")
local message = require("src.message")
local bark = require("src.bark")
local watcher = require("src.watcher")
local mute = require("src.mute")

local HELP = [[
Rex Bark Notify (OSC 7501) / Rex Bark 通知

Usage / 用法:
  rex do bark-notify.lua --all                      Watch all sessions (default: watch) / 监听所有会话
  rex do bark-notify.lua cmd=init [locale=zh-CN|en] Create config without overwriting / 初始化配置
  rex do bark-notify.lua cmd=check                  Validate config, no network / 检查配置（不发请求）
  rex do bark-notify.lua cmd=preview [state=...]    Print notification JSON, no network / 预览通知
  rex do bark-notify.lua cmd=test [state=...]       Send a labeled test notification / 发送测试通知
  rex do bark-notify.lua cmd=mute choice=...        Mute/resume (30m|1h|block|session|resume|status) / 免打扰控制
  rex do bark-notify.lua cmd=event event=PATH       Process one event JSON fixture / 发送单条示例事件
  rex do bark-notify.lua cmd=help                   Show this help / 显示帮助

Arguments (key=value):
  cmd=watch|init|check|preview|test|mute|event|help  Command (default: watch)
  config=PATH                                        Explicit bark-notify.json path
  state=done|blocked|error                           State for preview/test (default: done)
  choice=30m|1h|block|session|resume|status          Choice for mute command (default: status)
  event=PATH                                         Event JSON file for preview/event
  locale=zh-CN|en                                    Locale for init (default: zh-CN)

Config defaults to $XDG_CONFIG_HOME/rex/bark-notify.json or ~/.config/rex/bark-notify.json
(Windows: %AppData%\rex\bark-notify.json), or REX_BARK_CONFIG.
BARK_URL and BARK_DEVICE_KEY override credentials in config.
]]

local ALLOWED_ARGS = {
  cmd = true,
  config = true,
  state = true,
  choice = true,
  event = true,
  locale = true,
  help = true,
}

local VALID_CMDS = {
  watch = true,
  init = true,
  check = true,
  preview = true,
  test = true,
  mute = true,
  event = true,
  help = true,
}

local function parse_args(args)
  args = args or {}
  for k, _ in pairs(args) do
    if not ALLOWED_ARGS[k] then
      util.user_error("Unknown argument; use cmd=help / 未知参数")
    end
  end
  if args.help == true then
    return { cmd = "help" }
  end
  local cmd = args.cmd or "watch"
  if type(cmd) ~= "string" or not VALID_CMDS[cmd] then
    util.user_error("Unknown command; use cmd=help / 未知命令")
  end
  if args.config ~= nil and type(args.config) ~= "string" then
    util.user_error("config must be a path string / config 必须为路径字符串")
  end
  if args.event ~= nil then
    if type(args.event) ~= "string" or util.trim(args.event) == "" then
      util.user_error("event must be a path string / event 必须为路径字符串")
    end
    if cmd ~= "event" and cmd ~= "preview" then
      util.user_error("event is only supported by event/preview")
    end
  end
  if args.state ~= nil then
    if type(args.state) ~= "string" or not config.STATES[args.state] then
      util.user_error("state must be done, blocked, or error")
    end
    if cmd ~= "preview" and cmd ~= "test" then
      util.user_error("state is only supported by preview/test")
    end
  end
  if args.state and args.event then
    util.user_error("Use either state or event, not both")
  end
  if args.locale ~= nil then
    if cmd ~= "init" then
      util.user_error("locale is only supported by init")
    end
    if args.locale ~= "zh-CN" and args.locale ~= "en" then
      util.user_error("locale must be zh-CN or en")
    end
  end
  if args.choice ~= nil then
    if cmd ~= "mute" then
      util.user_error("choice is only supported by mute")
    end
    if type(args.choice) ~= "string" then
      util.user_error("choice must be a string")
    end
  end
  if cmd == "event" and not args.event then
    util.user_error("event command requires event=PATH")
  end
  return {
    cmd = cmd,
    config = args.config,
    state = args.state,
    choice = args.choice,
    event = args.event,
    locale = args.locale,
  }
end

local function load_fixture(path)
  local raw = util.read_file(path)
  if not raw then
    util.user_error("Cannot read event file / 无法读取事件文件")
  end
  local decoded, err = util.json_decode(util.strip_bom(raw))
  if err or not util.is_object(decoded) then
    util.user_error("event file: invalid JSON object / 事件文件不是有效 JSON 对象")
  end
  local ctx = type(decoded.context) == "table" and decoded.context or {}
  local ev = type(decoded.event) == "table" and decoded.event or decoded
  return ev, ctx
end

local function main()
  local opts = parse_args(_G.rex and _G.rex.args or {})
  if opts.cmd == "help" then
    io.write(HELP)
    return
  end

  local env = config.default_env()
  local file = config.config_path(opts.config, env)

  if opts.cmd == "init" then
    local created = config.init(file, opts.locale or "zh-CN")
    print("Created " .. created .. ". Replace YOUR_BARK_KEY. / 已创建配置，请替换示例密钥。")
    return
  end

  if opts.cmd == "check" then
    local cfg = config.load(file, env)
    config.require_endpoint(cfg)
    print(string.format(
      "Configuration valid; locale=%s; enabled=%s. / 配置有效（未测试网络）。",
      cfg.locale,
      tostring(cfg.enabled)
    ))
    return
  end

  if opts.cmd == "preview" then
    local cfg = config.load(file, env, { allow_missing = true })
    local ev, ctx
    if opts.event then
      ev, ctx = load_fixture(opts.event)
    else
      ev, ctx = message.sample_event(opts.state or "done")
    end
    local notification = message.build(cfg, ev, ctx)
    if not notification then
      print("Skipped: event/state disabled or unsupported. / 事件不支持或已关闭。")
      return
    end
    print(util.json_encode(notification.payload, { indent = true }))
    return
  end

  if opts.cmd == "test" then
    local cfg = config.load(file, env)
    local ev, ctx = message.sample_event(opts.state or "done")
    local notification = message.build(cfg, ev, ctx, { force = true, no_id = true })
    notification.payload.title = "[TEST / 测试] " .. (notification.payload.title or "Rex Bark")
    local res = bark.send_sync(cfg, notification.payload)
    print(string.format(
      "Bark notification sent (%s; attempts=%d). / Bark 通知已发送。",
      notification.variables.state,
      res.attempts
    ))
    return
  end

  if opts.cmd == "mute" then
    local mpath = mute.state_path(opts.config, env)
    local choice = opts.choice or "status"
    if choice == "status" then
      local state = mute.load(mpath)
      print(util.json_encode(state, { indent = true }))
      return
    end
    local ctx = {
      session_id = _G.rex and _G.rex.session_id or "",
      block_id = _G.rex and _G.rex.block_id or "",
    }
    local res = mute.apply_choice(mpath, choice, ctx)
    print(util.json_encode(res, { indent = true }))
    return
  end

  if opts.cmd == "event" then
    local ev, ctx = load_fixture(opts.event)
    if not message.event_state(ev) then
      return
    end
    local cfg = config.load(file, env)
    local notification = message.build(cfg, ev, ctx)
    if not notification then
      return
    end
    local res = bark.send_sync(cfg, notification.payload)
    print(string.format(
      "Bark notification sent (%s; attempts=%d). / Bark 通知已发送。",
      notification.variables.state,
      res.attempts
    ))
    return
  end

  -- Default command: watch all Rex sessions for OSC 7501 events.
  if not (_G.rex and _G.rex.on) then
    util.user_error("watch requires running with `rex do bark-notify.lua --all`")
  end
  watcher.attach({
    config_file = file,
    env = env,
  })
end

local ok, err = pcall(main)
if not ok then
  io.stderr:write(util.format_error(err) .. "\n")
  if _G.rex and _G.rex.stop then
    _G.rex.stop(1)
  else
    os.exit(1)
  end
end
