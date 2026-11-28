-- Configuration loading, initialization, strict validation, and normalization.
-- Mirrors herdr-bark-notify's strict secret-safe validation while adding OSC 7501 options.

local util = require("src.util")

local M = {}

M.VARIABLES = {
  app = true,
  app_id = true,
  state = true,
  state_label = true,
  emoji = true,
  kind = true,
  kind_label = true,
  msg = true,
  message = true,
  title = true,
  record_id = true,
  progress = true,
  session = true,
  session_id = true,
  window = true,
  window_id = true,
  block = true,
  block_id = true,
  block_short_id = true,
  block_label = true,
  terminal_title = true,
  duration = true,
  duration_line = true,
  screen_excerpt = true,
}

M.NOTIFICATION_FIELDS = {
  id = true,
  title = true,
  subtitle = true,
  body = true,
  group = true,
  sound = true,
  icon = true,
  url = true,
  level = true,
  call = true,
  volume = true,
  badge = true,
  isArchive = true,
  copy = true,
}

M.STATES = {
  done = true,
  blocked = true,
  error = true,
}

local ROOT_KEYS = {
  bark_url = true,
  device_key = true,
  enabled = true,
  locale = true,
  timeout_ms = true,
  retries = true,
  dedup_window_ms = true,
  rate_limit_ms = true,
  grace_ms = true,
  min_working_ms = true,
  replace_by_record = true,
  auto_dismiss = true,
  escalation = true,
  screen_excerpt = true,
  uuremote = true,
  notification = true,
  states = true,
  apps = true,
}

local LEVELS = {
  active = true,
  passive = true,
  timeSensitive = true,
  critical = true,
}

local function check_object(val, label)
  if not util.is_object(val) then
    util.user_error(label .. " must be an object / 必须为对象")
  end
end

local function check_keys(val, allowed, label)
  check_object(val, label)
  -- Never echo user-provided keys or values: config may contain credentials.
  for k, _ in pairs(val) do
    if not allowed[k] then
      util.user_error(label .. ": unknown option / 存在未知配置项")
    end
  end
end

local function check_integer(val, min, max, label)
  if not util.is_integer(val) or val < min or val > max then
    util.user_error(string.format("%s must be an integer in %d..%d", label, min, max))
  end
end

local function check_non_empty_string(val, label)
  if type(val) ~= "string" or util.trim(val) == "" then
    util.user_error(label .. " must be a non-empty string / 必须为非空字符串")
  end
end

function M.validate_template(val, label)
  if type(val) ~= "string" then
    util.user_error(label .. " must be a string / 必须为字符串")
  end
  for name in val:gmatch("{([^{}]+)}") do
    if not M.VARIABLES[name] then
      util.user_error(label .. ": unknown template variable / 未知模板变量")
    end
  end
end

local function validate_notification(val, label)
  check_keys(val, M.NOTIFICATION_FIELDS, label)
  for key, v in pairs(val) do
    -- `false` explicitly removes an inherited optional field (Lua JSON decode turns null into nil).
    if v == false then
      if key == "body" then
        util.user_error(label .. ".body cannot be removed / 通知正文不能为空")
      end
    elseif key == "badge" then
      check_integer(v, 0, 99999, label .. ".badge")
    elseif key == "isArchive" then
      check_integer(v, 0, 1, label .. ".isArchive")
    elseif key == "call" then
      if v ~= 0 and v ~= 1 and v ~= "0" and v ~= "1" then
        util.user_error(label .. '.call must be 0, 1, "0" or "1" / 必须为 0 或 1')
      end
    elseif key == "volume" then
      if not util.is_finite_number(v) or v < 0 or v > 10 then
        util.user_error(label .. ".volume must be a number in 0..10 / 必须为 0 到 10 的数字")
      end
    elseif key == "level" then
      if type(v) ~= "string" or not LEVELS[v] then
        util.user_error(label .. ".level is invalid / 通知级别无效")
      end
    else
      M.validate_template(v, label .. "." .. key)
    end
  end
end

local function validate_states(val, label)
  check_keys(val, M.STATES, label)
  local entry_keys = { enabled = true, notification = true, grace_ms = true }
  for _, entry in pairs(val) do
    check_keys(entry, entry_keys, label .. " entry")
    if entry.enabled ~= nil and type(entry.enabled) ~= "boolean" then
      util.user_error(label .. ".enabled must be boolean")
    end
    if entry.grace_ms ~= nil then
      check_integer(entry.grace_ms, 0, 300000, label .. ".grace_ms")
    end
    if entry.notification ~= nil then
      validate_notification(entry.notification, label .. ".notification")
    end
  end
end

local function validate_uuremote(val)
  local allowed = { enabled = true, anonymous_device_id = true, window_type = true, callback = true }
  check_keys(val, allowed, "uuremote")
  local remote = {
    enabled = false,
    window_type = 0,
  }
  for k, v in pairs(val) do remote[k] = v end

  if type(remote.enabled) ~= "boolean" then
    util.user_error("uuremote.enabled must be boolean")
  end
  check_integer(remote.window_type, 0, 1, "uuremote.window_type")

  if remote.anonymous_device_id ~= nil then
    check_non_empty_string(remote.anonymous_device_id, "uuremote.anonymous_device_id")
    remote.anonymous_device_id = util.trim(remote.anonymous_device_id)
  end
  if remote.enabled and remote.window_type == 1 and not remote.anonymous_device_id then
    util.user_error("uuremote.window_type=1 requires anonymous_device_id / 画中画需要绑定设备标识")
  end
  if remote.callback ~= nil then
    if type(remote.callback) ~= "string" then
      util.user_error("uuremote.callback must be a string / 必须为字符串")
    end
    if remote.callback ~= "" then
      local parsed = util.parse_url(remote.callback)
      if not parsed or not parsed.host or parsed.userinfo then
        util.user_error("uuremote.callback must be a URL with scheme and host / 回调地址必须包含协议和主机")
      end
      if remote.enabled and not remote.anonymous_device_id then
        util.user_error("uuremote.callback requires anonymous_device_id / 回调需要绑定设备标识")
      end
    end
  end
  return remote
end

local function validate_escalation(val)
  local allowed = {
    enabled = true,
    after_ms = true,
    states = true,
    initial_notification = true,
    notification = true,
  }
  check_keys(val, allowed, "escalation")

  local esc = {
    enabled = false,
    after_ms = 60000,
    states = { blocked = true },
    initial_notification = {
      level = "timeSensitive",
      call = "0",
    },
    notification = {
      level = "critical",
      call = "1",
      sound = "alarm",
      volume = 5,
    },
  }
  if val.enabled ~= nil then
    if type(val.enabled) ~= "boolean" then
      util.user_error("escalation.enabled must be boolean")
    end
    esc.enabled = val.enabled
  end
  if val.after_ms ~= nil then
    check_integer(val.after_ms, 1000, 3600000, "escalation.after_ms")
    esc.after_ms = val.after_ms
  end
  if val.states ~= nil then
    if type(val.states) ~= "table" or not util.is_array_like(val.states) then
      util.user_error("escalation.states must be a non-empty array / 必须为非空数组")
    end
    local set = {}
    for _, st in ipairs(val.states) do
      if type(st) ~= "string" or not M.STATES[st] then
        util.user_error("escalation.states contains invalid state / 包含无效状态")
      end
      set[st] = true
    end
    esc.states = set
  end
  if val.initial_notification ~= nil then
    validate_notification(val.initial_notification, "escalation.initial_notification")
    esc.initial_notification = val.initial_notification
  end
  if val.notification ~= nil then
    validate_notification(val.notification, "escalation.notification")
    esc.notification = val.notification
  end
  return esc
end

local function validate_screen_excerpt(val)
  local allowed = {
    enabled = true,
    only_when_msg_missing = true,
    lines = true,
    max_chars = true,
    target = true,
  }
  check_keys(val, allowed, "screen_excerpt")

  local se = {
    enabled = false,
    only_when_msg_missing = true,
    lines = 3,
    max_chars = 240,
    target = "body",
  }
  for k, v in pairs(val) do se[k] = v end

  if type(se.enabled) ~= "boolean" then
    util.user_error("screen_excerpt.enabled must be boolean")
  end
  if type(se.only_when_msg_missing) ~= "boolean" then
    util.user_error("screen_excerpt.only_when_msg_missing must be boolean")
  end
  check_integer(se.lines, 1, 10, "screen_excerpt.lines")
  check_integer(se.max_chars, 40, 1000, "screen_excerpt.max_chars")
  if se.target ~= "body" and se.target ~= "copy" and se.target ~= "both" then
    util.user_error("screen_excerpt.target must be body, copy, or both")
  end
  return se
end

function M.normalize(raw, env)
  env = env or {}
  check_keys(raw, ROOT_KEYS, "config")

  local cfg = {
    enabled = true,
    locale = "zh-CN",
    timeout_ms = 5000,
    retries = 1,
    dedup_window_ms = 3000,
    rate_limit_ms = 1000,
    grace_ms = 8000,
    min_working_ms = 15000,
    replace_by_record = true,
    auto_dismiss = true,
    notification = {},
    states = {},
    apps = {},
  }
  for k, v in pairs(raw) do cfg[k] = v end

  if type(cfg.enabled) ~= "boolean" then
    util.user_error("enabled must be boolean")
  end
  if cfg.locale ~= "zh-CN" and cfg.locale ~= "en" then
    util.user_error("locale must be zh-CN or en")
  end
  check_integer(cfg.timeout_ms, 100, 10000, "timeout_ms")
  check_integer(cfg.retries, 0, 2, "retries")
  check_integer(cfg.dedup_window_ms, 0, 60000, "dedup_window_ms")
  check_integer(cfg.rate_limit_ms, 0, 60000, "rate_limit_ms")
  check_integer(cfg.grace_ms, 0, 300000, "grace_ms")
  check_integer(cfg.min_working_ms, 0, 3600000, "min_working_ms")
  if type(cfg.replace_by_record) ~= "boolean" then
    util.user_error("replace_by_record must be boolean")
  end
  if type(cfg.auto_dismiss) ~= "boolean" then
    util.user_error("auto_dismiss must be boolean")
  end

  cfg.uuremote = validate_uuremote(cfg.uuremote == nil and {} or cfg.uuremote)
  cfg.escalation = validate_escalation(cfg.escalation == nil and {} or cfg.escalation)
  cfg.screen_excerpt = validate_screen_excerpt(cfg.screen_excerpt == nil and {} or cfg.screen_excerpt)
  validate_notification(cfg.notification, "notification")
  validate_states(cfg.states, "states")
  check_object(cfg.apps, "apps")

  local app_entry_keys = { name = true, notification = true, states = true }
  for _, entry in pairs(cfg.apps) do
    check_keys(entry, app_entry_keys, "apps entry")
    if entry.name ~= nil then
      check_non_empty_string(entry.name, "apps.name")
    end
    if entry.notification ~= nil then
      validate_notification(entry.notification, "apps.notification")
    end
    if entry.states ~= nil then
      validate_states(entry.states, "apps.states")
    end
  end

  local env_url = env.BARK_URL and util.trim(env.BARK_URL) or ""
  if env_url ~= "" then cfg.bark_url = env_url end
  local env_key = env.BARK_DEVICE_KEY and util.trim(env.BARK_DEVICE_KEY) or ""
  if env_key ~= "" then cfg.device_key = env_key end

  if cfg.device_key ~= nil then
    check_non_empty_string(cfg.device_key, "device_key")
    cfg.device_key = util.trim(cfg.device_key)
  end

  if cfg.bark_url ~= nil then
    check_non_empty_string(cfg.bark_url, "bark_url")
    cfg.bark_url = util.trim(cfg.bark_url)
    local parsed = util.parse_url(cfg.bark_url)
    if not parsed
      or (parsed.scheme ~= "https" and parsed.scheme ~= "http")
      or parsed.userinfo
      or parsed.query
      or parsed.fragment
      or parsed.path == "/"
    then
      util.user_error("bark_url must be an HTTP(S) push endpoint without userinfo, query or fragment / 请填写推送端点")
    end
    local clean_path = parsed.path:gsub("/$", "")
    local is_push = clean_path:sub(-5) == "/push"
    if is_push and not cfg.device_key then
      util.user_error("/push requires device_key / 缺少设备密钥")
    end
    if not is_push and cfg.device_key then
      util.user_error("device_key requires a /push endpoint")
    end
  end

  return cfg
end

function M.require_endpoint(cfg)
  if not cfg.bark_url then
    util.user_error("Missing bark_url: configure bark-notify.json or BARK_URL / 请配置 Bark 地址")
  end
  local url_upper = cfg.bark_url:upper()
  local key_upper = (cfg.device_key or ""):upper()
  if url_upper:find("YOUR_BARK_KEY", 1, true)
    or url_upper:find("REPLACE_ME", 1, true)
    or cfg.bark_url:find("你的BarkKey", 1, true)
    or key_upper:find("YOUR_BARK_KEY", 1, true)
    or key_upper:find("REPLACE_ME", 1, true)
  then
    util.user_error("Replace the example Bark key before sending / 请替换示例密钥")
  end
end

function M.default_env()
  return {
    BARK_URL = os.getenv("BARK_URL"),
    BARK_DEVICE_KEY = os.getenv("BARK_DEVICE_KEY"),
    REX_BARK_CONFIG = os.getenv("REX_BARK_CONFIG"),
    REX_BARK_MUTE_FILE = os.getenv("REX_BARK_MUTE_FILE"),
    XDG_CONFIG_HOME = os.getenv("XDG_CONFIG_HOME"),
    HOME = os.getenv("HOME"),
    APPDATA = os.getenv("APPDATA"),
  }
end

function M.config_path(explicit_path, env)
  env = env or M.default_env()
  if explicit_path and util.trim(explicit_path) ~= "" then
    return util.trim(explicit_path)
  end
  if env.REX_BARK_CONFIG and util.trim(env.REX_BARK_CONFIG) ~= "" then
    return util.trim(env.REX_BARK_CONFIG)
  end
  if util.is_windows() then
    if env.APPDATA and env.APPDATA ~= "" then
      return util.path_join(util.path_join(env.APPDATA, "rex"), "bark-notify.json")
    end
    return nil
  end
  if env.XDG_CONFIG_HOME and env.XDG_CONFIG_HOME ~= "" then
    return util.path_join(util.path_join(env.XDG_CONFIG_HOME, "rex"), "bark-notify.json")
  end
  if env.HOME and env.HOME ~= "" then
    return util.path_join(util.path_join(util.path_join(env.HOME, ".config"), "rex"), "bark-notify.json")
  end
  return nil
end

function M.load(file, env, opts)
  env = env or M.default_env()
  opts = opts or {}
  local raw = {}
  local has_env_url = env.BARK_URL and util.trim(env.BARK_URL) ~= ""

  if file and file ~= "" then
    local content = util.read_file(file)
    if content == nil then
      if not has_env_url and not opts.allow_missing then
        util.user_error("Cannot read config file; run init or set BARK_URL / 无法读取配置文件，请先运行 init 或设置 BARK_URL")
      end
    else
      local decoded, derr = util.json_decode(util.strip_bom(content))
      if derr or decoded == nil then
        util.user_error("Config file is not valid JSON / 配置不是有效 JSON")
      end
      raw = decoded
    end
  end

  return M.normalize(raw, env)
end

-- Create initial config file without overwriting existing files.
-- On Unix, creates parent dir (0700) and config file (0600) using rex.exec when available.
function M.init(file, locale, exec_fn)
  locale = locale or "zh-CN"
  if not file or file == "" then
    util.user_error("init requires config path or HOME/XDG_CONFIG_HOME")
  end
  if locale ~= "zh-CN" and locale ~= "en" then
    util.user_error("locale must be zh-CN or en")
  end
  if util.file_exists(file) then
    util.user_error("Config file already exists; it was not overwritten / 配置已存在，未覆盖")
  end

  local dir = util.dirname(file)
  local run_exec = exec_fn or (_G.rex and _G.rex.exec)
  if run_exec then
    if util.is_windows() then
      run_exec({ "cmd", "/c", "mkdir", dir })
    else
      run_exec({ "mkdir", "-p", "-m", "700", dir })
    end
  end

  local payload = "{\n"
    .. '  "bark_url": "https://api.day.app/YOUR_BARK_KEY",\n'
    .. '  "locale": "' .. locale .. '"\n'
    .. "}\n"

  local f = io.open(file, "wb")
  if not f then
    util.user_error("Cannot create config file / 无法创建配置文件")
  end
  f:write(payload)
  f:close()

  if run_exec and not util.is_windows() then
    run_exec({ "chmod", "600", file })
  end
  return file
end

return M
