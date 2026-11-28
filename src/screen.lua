-- Opt-in terminal screen tail extraction & secret redaction for OSC 7501 records
-- that omit `record.msg`. Uses `com.superlogical.terminal.format` plain-text output.

local util = require("src.util")

local M = {}

local REDACT_TAG = "[REDACTED]"

-- Strip residual ANSI CSI/OSC escape sequences if present.
function M.strip_ansi(text)
  if type(text) ~= "string" then return "" end
  -- CSI sequences: ESC [ ... final byte
  local s = text:gsub("\27%[[0-?]*[ -/]*[@-~]", "")
  -- OSC sequences terminated by BEL or ST
  s = s:gsub("\27%][^\7\27]*\7", "")
  s = s:gsub("\27%][^\27]*\27\\", "")
  return s
end

local SENSITIVE_KEYS = {
  password = true,
  passwd = true,
  secret = true,
  api_key = true,
  apikey = true,
  access_token = true,
  refresh_token = true,
  auth_token = true,
  private_key = true,
  device_key = true,
  client_secret = true,
}

local function is_sensitive_key(key)
  local norm = key:lower():gsub("%-", "_")
  return SENSITIVE_KEYS[norm]
    or norm:find("_secret$", 1) ~= nil
    or norm:find("_token$", 1) ~= nil
    or norm:find("_password$", 1) ~= nil
    or norm:find("_passwd$", 1) ~= nil
    or norm:find("_api_key$", 1) ~= nil
    or norm:find("_key$", 1) ~= nil
end

-- Scan and redact sensitive key/value assignments in shell, YAML, log, and JSON formats.
-- Handles quoted/unquoted keys, quoted values with spaces and escaped quotes, and unquoted values,
-- while preserving key names and non-sensitive fields on the same line.
local function redact_assignments(s)
  local out = {}
  local len = #s
  local prev = 1
  local pos = 1

  while pos <= len do
    local ms, me, q1, key, q2, sep = s:find("([\"']?)([A-Za-z_][A-Za-z0-9_%-]*)([\"']?)([%s]*[:=][%s]*)", pos)
    if not ms then break end

    -- Reject mismatched quotes or mid-identifier matches.
    local valid_boundary = (q1 == q2)
    if valid_boundary and q1 == "" and ms > 1 then
      local before = s:sub(ms - 1, ms - 1)
      if before:match("[A-Za-z0-9_%-]") then
        valid_boundary = false
      end
    end

    if not valid_boundary or not is_sensitive_key(key) then
      pos = ms + 1
    else
      local val_start = me + 1
      local ch = val_start <= len and s:sub(val_start, val_start) or ""

      if ch == '"' or ch == "'" then
        -- Quoted value: scan until matching unescaped closing quote (or EOL if truncated).
        local i = val_start + 1
        local closed = false
        while i <= len do
          local c = s:sub(i, i)
          if c == "\\" then
            i = i + 2
          elseif c == ch then
            closed = true
            break
          else
            i = i + 1
          end
        end
        out[#out + 1] = s:sub(prev, me)
        if closed then
          out[#out + 1] = ch .. REDACT_TAG .. ch
          pos = i + 1
          prev = i + 1
        else
          out[#out + 1] = ch .. REDACT_TAG
          pos = len + 1
          prev = len + 1
        end
      elseif ch ~= "" and ch ~= "{" and ch ~= "[" and ch ~= "," and ch ~= ";" and ch ~= "}" and ch ~= "]" and ch ~= ")" then
        local vs, ve = s:find("^[^%s,;%]%}%)]+", val_start)
        if vs then
          local raw_val = s:sub(vs, ve)
          if raw_val == "null" or raw_val == "true" or raw_val == "false" then
            pos = ve + 1
          else
            out[#out + 1] = s:sub(prev, me) .. REDACT_TAG
            pos = ve + 1
            prev = ve + 1
          end
        else
          pos = me + 1
        end
      else
        pos = me + 1
      end
    end
  end

  if prev <= len then
    out[#out + 1] = s:sub(prev)
  end
  return table.concat(out)
end

-- Redact common API tokens, keys, JWTs, auth headers, and password assignments.
function M.redact_secrets(text)
  if type(text) ~= "string" or text == "" then return "" end
  local s = text

  -- Embedded URL credentials: https://user:pass@host
  s = s:gsub("(https?://)[^:%s/@]+:[^%s/@]+@", "%1" .. REDACT_TAG .. "@")
  -- Bark device keys in day.app URLs
  s = s:gsub("(https?://[^/%s]*day%.app/)[A-Za-z0-9_%-]+", "%1" .. REDACT_TAG)
  -- Authorization Bearer / Basic tokens
  s = s:gsub("([Bb][Ee][Aa][Rr][Ee][Rr]%s+)[A-Za-z0-9%.%_%-%+/=]+", "%1" .. REDACT_TAG)
  s = s:gsub("([Bb][Aa][Ss][Ii][Cc]%s+)[A-Za-z0-9%+/=]+", "%1" .. REDACT_TAG)
  -- JWTs (three base64url segments starting with eyJ)
  s = s:gsub("eyJ[A-Za-z0-9_%-]+%.eyJ[A-Za-z0-9_%-]+%.[A-Za-z0-9_%-]+", REDACT_TAG)
  -- GitHub tokens
  s = s:gsub("github_pat_[A-Za-z0-9_]+", REDACT_TAG)
  s = s:gsub("gh[pousr]_[A-Za-z0-9_]+", REDACT_TAG)
  -- OpenAI / Anthropic / Stripe sk- keys (>= 16 chars after prefix)
  s = s:gsub("sk%-[A-Za-z0-9_%-]+", function(m)
    return #m >= 19 and REDACT_TAG or m
  end)
  -- AWS Access Key IDs
  s = s:gsub("A[KS]IA[0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z][0-9A-Z]", REDACT_TAG)
  -- Google API keys
  s = s:gsub("AIza[0-9A-Za-z_%-]+", REDACT_TAG)
  -- Slack tokens
  s = s:gsub("xox[baprs]%-[0-9A-Za-z%-]+", REDACT_TAG)
  -- Sensitive key/value assignments (JSON, shell, YAML, logs)
  s = redact_assignments(s)

  return s
end

-- Heuristic filter for noise lines (empty, pure dividers, bare shell prompts).
local function is_noise_line(line)
  if line == "" then return true end
  -- Bare shell prompt characters
  if line:match("^[%$%%#>❯➜λ]+$") then return true end
  -- Pure ASCII horizontal dividers
  if line:match("^[%-%=_%*%.~`]+$") then return true end
  -- Pure Unicode box-drawing horizontal bars (U+2500..U+257F: E2 94 80 .. E2 95 BF)
  local stripped_box = line:gsub("\226[\148-\149][\128-\191]", ""):gsub("%s+", "")
  if stripped_box == "" then return true end
  return false
end

-- Extract the last `max_lines` meaningful lines from raw terminal screen text,
-- sanitize untrusted control/bidi characters, redact secrets, and cap at `max_bytes`.
function M.extract_tail(raw_text, max_lines, max_bytes)
  if type(raw_text) ~= "string" or raw_text == "" then return "" end
  max_lines = max_lines or 3
  max_bytes = max_bytes or 240

  local cleaned = M.strip_ansi(raw_text):gsub("\r\n", "\n"):gsub("\r", "\n")
  local meaningful = {}
  for line in (cleaned .. "\n"):gmatch("([^\n]*)\n") do
    local safe = util.sanitize_untrusted(line)
    if not is_noise_line(safe) then
      meaningful[#meaningful + 1] = M.redact_secrets(safe)
    end
  end
  if #meaningful == 0 then return "" end

  local start_idx = math.max(1, #meaningful - max_lines + 1)
  local picked = {}
  for i = start_idx, #meaningful do
    picked[#picked + 1] = meaningful[i]
  end
  local joined = table.concat(picked, "\n")
  return util.truncate_utf8(joined, max_bytes)
end

return M
