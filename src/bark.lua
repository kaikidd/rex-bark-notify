-- Bark HTTP POST sender using system curl via stdin config (`curl -q -K -`).
-- Neither bark_url (with key), device_key, nor notification body appear in argv/ps.
-- Supports both synchronous execution (`send_sync`) and non-blocking async (`send_async`)
-- for Rex's `rex.on` event loop via `rex.exec.start` + `rex.after`.

local util = require("src.util")
local config = require("src.config")

local M = {}

local MAX_RESPONSE_BYTES = 65536
local POLL_INTERVAL_SEC = 0.05

local function curl_quote(str)
  -- In curl config files (-K), double-quoted strings interpret \\, \", \t, \n, \r, \v.
  local escaped = str
    :gsub("\\", "\\\\")
    :gsub('"', '\\"')
    :gsub("\r", "\\r")
    :gsub("\n", "\\n")
    :gsub("\t", "\\t")
  return '"' .. escaped .. '"'
end

function M.build_request(cfg, payload)
  config.require_endpoint(cfg)
  local body_tbl = {}
  for k, v in pairs(payload) do
    body_tbl[k] = v
  end
  if cfg.device_key then
    body_tbl.device_key = cfg.device_key
  end
  local json_body, err = util.json_encode(body_tbl)
  if not json_body then
    util.user_error("Failed to encode Bark request body: " .. tostring(err))
  end

  local timeout_sec = string.format("%.3f", cfg.timeout_ms / 1000)
  local argv = {
    "curl",
    "-q",
    "--silent",
    "--show-error",
    "--max-time", timeout_sec,
    "--max-filesize", tostring(MAX_RESPONSE_BYTES),
    "--write-out", "\n%{http_code}",
    "--config", "-",
  }

  -- Pass URL, headers, and JSON body via stdin so secrets never appear in argv.
  local stdin = table.concat({
    "url = " .. curl_quote(cfg.bark_url),
    'request = "POST"',
    'header = "Content-Type: application/json; charset=utf-8"',
    "data-raw = " .. curl_quote(json_body),
    "",
  }, "\n")

  return argv, stdin
end

-- Evaluate curl execution outcome into:
--   { ok = true }
--   or { ok = false, retry = bool, error = string }
function M.evaluate_result(result, stdout_text, overflow)
  if overflow then
    return { ok = false, retry = false, error = "Bark response is too large / 服务端响应过长" }
  end
  if not result then
    return { ok = false, retry = true, error = "Bark network request failed / 网络请求失败" }
  end
  if result.timed_out or result.code == 28 then
    return { ok = false, retry = true, error = "Bark request timed out / 请求超时" }
  end
  if result.code == 63 then
    return { ok = false, retry = false, error = "Bark response is too large / 服务端响应过长" }
  end
  if not result.ok then
    -- Never echo curl stderr: it may embed the URL or device key.
    return { ok = false, retry = true, error = "Bark network request failed / 网络请求失败" }
  end

  local raw = stdout_text or result.stdout or ""
  if #raw > MAX_RESPONSE_BYTES + 16 then
    return { ok = false, retry = false, error = "Bark response is too large / 服务端响应过长" }
  end

  local body, code_str = raw:match("^(.*)\n(%d%d%d)$")
  if not code_str then
    code_str = raw:match("^(%d%d%d)$")
    body = ""
  end
  local status = tonumber(code_str)
  if not status then
    return { ok = false, retry = true, error = "Bark network request failed / 网络请求失败" }
  end

  if status >= 300 and status < 400 then
    return { ok = false, retry = false, error = "Bark redirect refused / 拒绝重定向" }
  end
  if status < 200 or status >= 300 then
    local retry = (status == 429 or status >= 500)
    return { ok = false, retry = retry, error = "Bark HTTP " .. tostring(status) }
  end

  if #body > MAX_RESPONSE_BYTES then
    return { ok = false, retry = false, error = "Bark response is too large / 服务端响应过长" }
  end

  local decoded, derr = util.json_decode(body)
  if derr or type(decoded) ~= "table" then
    return { ok = false, retry = false, error = "Bark returned invalid JSON / 服务端响应不是有效 JSON" }
  end
  if decoded.code == 200 then
    return { ok = true }
  end
  local bcode = decoded.code
  local retry = (bcode == 429) or (util.is_integer(bcode) and bcode >= 500)
  return { ok = false, retry = retry, error = "Bark rejected the notification / Bark 拒绝了通知" }
end

-- Synchronous send with retries (used by CLI `test`, `event`, and `init.lua` actions).
function M.send_sync(cfg, payload, opts)
  opts = opts or {}
  local exec_fn = opts.exec or (_G.rex and _G.rex.exec)
  local sleep_fn = opts.sleep or (_G.rex and _G.rex.sleep)
  if not exec_fn then
    util.user_error("rex.exec is unavailable / 当前环境不支持 rex.exec")
  end

  local argv, stdin = M.build_request(cfg, payload)
  local max_retries = cfg.retries or 0
  local exec_timeout = math.ceil(cfg.timeout_ms / 1000) + 2

  for attempt = 0, max_retries do
    local res, start_err = exec_fn(argv, {
      stdin = stdin,
      timeout = exec_timeout,
      stderr = false,
    })
    local outcome
    if not res and start_err then
      outcome = { ok = false, retry = false, error = "Cannot start curl / 无法启动 curl" }
    else
      outcome = M.evaluate_result(res, res and res.stdout or "", false)
    end
    if outcome.ok then
      return { attempts = attempt + 1 }
    end
    if not outcome.retry or attempt == max_retries then
      util.user_error(outcome.error)
    end
    if sleep_fn then
      sleep_fn(0.25 * (2 ^ attempt))
    end
  end
end

-- Non-blocking asynchronous send for `rex.on` event handlers.
-- Uses `rex.exec.start(..., { detach = true })` + `rex.after` so the Rex event loop never stalls.
function M.send_async(cfg, payload, on_done, opts)
  opts = opts or {}
  local start_fn = opts.exec_start or (_G.rex and _G.rex.exec and _G.rex.exec.start)
  local after_fn = opts.after or (_G.rex and _G.rex.after)
  if not start_fn or not after_fn then
    -- Fallback to sync if async primitives are unavailable (e.g. inside init.lua action).
    local ok, res = pcall(M.send_sync, cfg, payload, opts)
    if on_done then
      if ok then on_done(res, nil) else on_done(nil, util.format_error(res)) end
    end
    return
  end

  local ok_req, argv, stdin = pcall(M.build_request, cfg, payload)
  if not ok_req then
    if on_done then on_done(nil, util.format_error(argv)) end
    return
  end

  local max_retries = cfg.retries or 0
  local exec_timeout = math.ceil(cfg.timeout_ms / 1000) + 2

  local function run_attempt(attempt)
    local chunks = {}
    local st = { bytes = 0, overflow = false }

    local handle, start_err = start_fn(argv, {
      detach = true,
      stdin = stdin,
      timeout = exec_timeout,
      stderr = false,
      stdout = function(data)
        if st.overflow then return end
        st.bytes = st.bytes + #data
        if st.bytes > MAX_RESPONSE_BYTES + 16 then
          st.overflow = true
          if handle and handle.kill then
            pcall(function() handle:kill("SIGTERM") end)
          end
          return
        end
        chunks[#chunks + 1] = data
      end,
    })

    if not handle then
      local msg = start_err and "Cannot start curl / 无法启动 curl" or "Bark network request failed / 网络请求失败"
      if on_done then on_done(nil, msg) end
      return
    end

    local function poll()
      if handle:running() then
        after_fn(POLL_INTERVAL_SEC, poll)
        return
      end
      local res = handle:wait()
      local outcome = M.evaluate_result(res, table.concat(chunks), st.overflow)
      if outcome.ok then
        if on_done then on_done({ attempts = attempt + 1 }, nil) end
        return
      end
      if not outcome.retry or attempt >= max_retries then
        if on_done then on_done(nil, outcome.error) end
        return
      end
      after_fn(0.25 * (2 ^ attempt), function()
        run_attempt(attempt + 1)
      end)
    end

    after_fn(POLL_INTERVAL_SEC, poll)
  end

  run_attempt(0)
end

-- Recall / dismiss an existing Bark notification by its `id` (`delete = "1"`).
function M.dismiss_payload(bark_id)
  if type(bark_id) ~= "string" or util.trim(bark_id) == "" then
    return nil
  end
  return {
    id = util.trim(bark_id),
    delete = "1",
  }
end

function M.dismiss_async(cfg, bark_id, on_done, opts)
  local payload = M.dismiss_payload(bark_id)
  if not payload then
    if on_done then on_done(nil, nil) end
    return
  end
  local dismiss_cfg = {}
  for k, v in pairs(cfg) do dismiss_cfg[k] = v end
  -- Best-effort silent recall: cap retries at 1 to stay lightweight.
  dismiss_cfg.retries = math.min(cfg.retries or 0, 1)
  return M.send_async(dismiss_cfg, payload, on_done, opts)
end

return M
