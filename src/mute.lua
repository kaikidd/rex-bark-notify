-- Runtime mute / Do-Not-Disturb state storage shared between Rex Command Palette actions
-- (`src/actions.lua`), CLI (`bark-notify.lua cmd=mute`), and live watcher (`src/watcher.lua`).

local util = require("src.util")
local config = require("src.config")

local M = {}

function M.state_path(config_file, env)
  env = env or config.default_env()
  local env_mute = os.getenv("REX_BARK_MUTE_FILE")
  if env.REX_BARK_MUTE_FILE and util.trim(env.REX_BARK_MUTE_FILE) ~= "" then
    return util.trim(env.REX_BARK_MUTE_FILE)
  end
  if env_mute and util.trim(env_mute) ~= "" then
    return util.trim(env_mute)
  end
  local cfg_path = config.config_path(config_file, env)
  if cfg_path and cfg_path ~= "" then
    return util.path_join(util.dirname(cfg_path), "bark-notify-mute.json")
  end
  return nil
end

local function empty_state()
  return {
    global_until = nil,
    sessions = {},
    blocks = {},
  }
end

local function is_entry_active(val, now_sec)
  if val == true then return true end
  if type(val) == "number" and val > now_sec then return true end
  return false
end

function M.prune(state, now_sec)
  now_sec = now_sec or os.time()
  local out = empty_state()
  if type(state) ~= "table" then return out end

  if type(state.global_until) == "number" and state.global_until > now_sec then
    out.global_until = math.floor(state.global_until)
  end
  if type(state.sessions) == "table" then
    for k, v in pairs(state.sessions) do
      if type(k) == "string" and k ~= "" and is_entry_active(v, now_sec) then
        out.sessions[k] = v
      end
    end
  end
  if type(state.blocks) == "table" then
    for k, v in pairs(state.blocks) do
      if type(k) == "string" and k ~= "" and is_entry_active(v, now_sec) then
        out.blocks[k] = v
      end
    end
  end
  return out
end

function M.load(path, now_sec)
  now_sec = now_sec or os.time()
  if not path or path == "" then return empty_state() end
  local raw = util.read_file(path)
  if not raw or util.trim(raw) == "" then return empty_state() end
  local decoded, err = util.json_decode(util.strip_bom(raw))
  if err or type(decoded) ~= "table" then
    return empty_state()
  end
  return M.prune(decoded, now_sec)
end

-- Write mute state atomically (temp file + rename) so the watcher never reads partial JSON.
function M.save(path, state, exec_fn)
  if not path or path == "" then
    util.user_error("Cannot determine mute state path / 无法确定静音状态文件路径")
  end
  local dir = util.dirname(path)
  local run_exec = exec_fn or (_G.rex and _G.rex.exec)
  if run_exec then
    if util.is_windows() then
      run_exec({ "cmd", "/c", "mkdir", dir })
    else
      run_exec({ "mkdir", "-p", "-m", "700", dir })
    end
  end

  local encoded, err = util.json_encode(state, { indent = true })
  if not encoded then
    util.user_error("Failed to encode mute state: " .. tostring(err))
  end

  local tmp = path .. ".tmp." .. tostring(os.time()) .. "." .. tostring(math.random(100000, 999999))
  local f = io.open(tmp, "wb")
  if not f then
    util.user_error("Cannot write mute state file / 无法写入静音状态文件")
  end
  f:write(encoded .. "\n")
  f:close()

  local ok_ren = os.rename(tmp, path)
  if not ok_ren then
    -- Fallback direct write (e.g. Windows where rename over existing target may fail).
    os.remove(tmp)
    local f2 = io.open(path, "wb")
    if not f2 then
      util.user_error("Cannot update mute state file / 无法更新静音状态文件")
    end
    f2:write(encoded .. "\n")
    f2:close()
  end
  if run_exec and not util.is_windows() then
    run_exec({ "chmod", "600", path })
  end
  return state
end

function M.is_muted(state, session_id, block_id, now_sec)
  if type(state) ~= "table" then return false, nil end
  now_sec = now_sec or os.time()
  if type(state.global_until) == "number" and state.global_until > now_sec then
    return true, "global"
  end
  if type(session_id) == "string" and session_id ~= "" and type(state.sessions) == "table" then
    if is_entry_active(state.sessions[session_id], now_sec) then
      return true, "session"
    end
  end
  if type(block_id) == "string" and block_id ~= "" and type(state.blocks) == "table" then
    if is_entry_active(state.blocks[block_id], now_sec) then
      return true, "block"
    end
  end
  return false, nil
end

function M.remaining_text(until_sec, now_sec, locale)
  if type(until_sec) ~= "number" or until_sec <= now_sec then return "" end
  local mins = math.max(1, math.ceil((until_sec - now_sec) / 60))
  if locale == "en" then
    return tostring(mins) .. "m left"
  end
  return "剩余 " .. tostring(mins) .. " 分钟"
end

function M.apply_choice(path, choice, ctx, now_sec, exec_fn)
  ctx = ctx or {}
  now_sec = now_sec or os.time()
  local state = M.load(path, now_sec)

  if choice == "30m" then
    state.global_until = now_sec + 1800
    M.save(path, state, exec_fn)
    return { action = "muted_global", minutes = 30, until_sec = state.global_until }
  elseif choice == "1h" then
    state.global_until = now_sec + 3600
    M.save(path, state, exec_fn)
    return { action = "muted_global", minutes = 60, until_sec = state.global_until }
  elseif choice == "block" then
    local bid = util.trim(ctx.block_id or "")
    if bid == "" then
      util.user_error("No current block_id available / 无法获取当前窗格 ID")
    end
    if is_entry_active(state.blocks[bid], now_sec) then
      state.blocks[bid] = nil
      M.save(path, state, exec_fn)
      return { action = "unmuted_block", block_id = bid }
    else
      state.blocks[bid] = true
      M.save(path, state, exec_fn)
      return { action = "muted_block", block_id = bid }
    end
  elseif choice == "session" then
    local sid = util.trim(ctx.session_id or "")
    if sid == "" then
      util.user_error("No current session_id available / 无法获取当前会话 ID")
    end
    if is_entry_active(state.sessions[sid], now_sec) then
      state.sessions[sid] = nil
      M.save(path, state, exec_fn)
      return { action = "unmuted_session", session_id = sid }
    else
      state.sessions[sid] = true
      M.save(path, state, exec_fn)
      return { action = "muted_session", session_id = sid }
    end
  elseif choice == "resume" then
    state = empty_state()
    M.save(path, state, exec_fn)
    return { action = "resumed" }
  else
    util.user_error("Unknown mute choice; expected 30m, 1h, block, session, or resume / 未知静音选项")
  end
end

return M
