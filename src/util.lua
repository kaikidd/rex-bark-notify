-- Pure Lua 5.1 utilities for Rex Bark Notify.
-- Zero external dependencies; works inside Rex's Lua 5.1 runtime and LuaJIT.

local M = {}

-- Sentinel prefix for expected, secret-safe user/configuration errors.
local USER_ERROR_PREFIX = "USER_ERROR:"

function M.user_error(msg)
  error(USER_ERROR_PREFIX .. tostring(msg), 0)
end

function M.is_user_error(err)
  return type(err) == "string" and err:sub(1, #USER_ERROR_PREFIX) == USER_ERROR_PREFIX
end

function M.format_error(err)
  if M.is_user_error(err) then
    return err:sub(#USER_ERROR_PREFIX + 1)
  end
  return "Unexpected error / 运行失败"
end

function M.trim(value)
  if type(value) ~= "string" then return "" end
  return (value:gsub("^%s+", ""):gsub("%s+$", ""))
end

function M.first_non_empty(...)
  local n = select("#", ...)
  for i = 1, n do
    local v = select(i, ...)
    if type(v) == "string" then
      local t = M.trim(v)
      if t ~= "" then return t end
    end
  end
  return ""
end

function M.strip_bom(str)
  if type(str) ~= "string" then return "" end
  if str:sub(1, 3) == "\239\187\191" then
    return str:sub(4)
  end
  return str
end

function M.is_array_like(t)
  if type(t) ~= "table" then return false end
  local count = 0
  for k, _ in pairs(t) do
    if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then
      return false
    end
    count = count + 1
  end
  return count > 0 and count == #t
end

function M.is_object(t)
  return type(t) == "table" and not M.is_array_like(t)
end

function M.is_integer(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge and math.floor(v) == v
end

function M.is_finite_number(v)
  return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- Sanitize untrusted OSC 7501 text per protocol Security section:
-- strip ASCII C0/DEL control chars, C1 control chars (U+0080..U+009F),
-- and Unicode bidi overrides / isolates / zero-width invisible formatting chars.
local UNSAFE_UTF8_PATTERNS = {
  "\226\128[\139-\143]", -- U+200B..U+200F (ZWSP, ZWNJ, ZWJ, LRM, RLM)
  "\226\128[\170-\174]", -- U+202A..U+202E (LRE, RLE, PDF, LRO, RLO)
  "\226\129[\160-\175]", -- U+2060..U+206F (WJ, LRI, RLI, FSI, PDI, invisibles)
  "\239\187\191",        -- U+FEFF (BOM / ZWNBSP)
  "\194[\128-\159]",     -- U+0080..U+009F (C1 control characters)
  "\216\156",            -- U+061C (Arabic Letter Mark)
}

function M.sanitize_untrusted(value)
  if type(value) ~= "string" then return "" end
  local s = value:gsub("[%z\1-\31\127]+", " ")
  for _, pat in ipairs(UNSAFE_UTF8_PATTERNS) do
    s = s:gsub(pat, "")
  end
  return M.trim(s)
end

-- Truncate a UTF-8 string to at most `max_bytes` bytes on a valid codepoint boundary (no ellipsis).
function M.truncate_utf8_prefix(str, max_bytes)
  if type(str) ~= "string" or max_bytes <= 0 then return "" end
  if #str <= max_bytes then return str end
  local i = 1
  local last_end = 0
  local len = #str
  while i <= len do
    local b = str:byte(i)
    local char_len = 1
    if b >= 240 then
      char_len = 4
    elseif b >= 224 then
      char_len = 3
    elseif b >= 192 then
      char_len = 2
    end
    local next_end = i + char_len - 1
    if next_end > max_bytes or next_end > len then
      break
    end
    last_end = next_end
    i = next_end + 1
  end
  return str:sub(1, last_end)
end

-- UTF-8 byte-safe truncation that never splits a multibyte sequence.
-- Uses U+2026 HORIZONTAL ELLIPSIS (3 bytes in UTF-8) when truncated.
function M.truncate_utf8(str, max_bytes)
  if type(str) ~= "string" then return "" end
  if #str <= max_bytes then return str end
  if max_bytes <= 3 then
    return M.truncate_utf8_prefix(str, max_bytes)
  end
  return M.truncate_utf8_prefix(str, max_bytes - 3) .. "\226\128\166"
end

-- RFC 3986 percent-encoding (equivalent to JS encodeURIComponent for query values).
function M.percent_encode(str)
  if type(str) ~= "string" then str = tostring(str) end
  return (str:gsub("([^A-Za-z0-9%-_%.~])", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

-- Strict HTTP(S) / generic URL parser for config validation.
-- Returns table { scheme, authority, userinfo, host, port, path, query, fragment } or nil.
function M.parse_url(raw)
  if type(raw) ~= "string" or raw == "" or raw:find("%s") then
    return nil
  end
  local scheme, rest = raw:match("^([A-Za-z][A-Za-z0-9%+%-%.]*):(.*)$")
  if not scheme then return nil end
  scheme = scheme:lower()

  local fragment
  local hash_pos = rest:find("#", 1, true)
  if hash_pos then
    fragment = rest:sub(hash_pos + 1)
    rest = rest:sub(1, hash_pos - 1)
  end

  local query
  local q_pos = rest:find("?", 1, true)
  if q_pos then
    query = rest:sub(q_pos + 1)
    rest = rest:sub(1, q_pos - 1)
  end

  if rest:sub(1, 2) ~= "//" then
    return nil
  end
  local after_slashes = rest:sub(3)
  local slash_pos = after_slashes:find("/", 1, true)
  local authority, path
  if slash_pos then
    authority = after_slashes:sub(1, slash_pos - 1)
    path = after_slashes:sub(slash_pos)
  else
    authority = after_slashes
    path = "/"
  end
  if authority == "" then return nil end

  local userinfo, hostport
  local at_pos = authority:find("@", 1, true)
  if at_pos then
    userinfo = authority:sub(1, at_pos - 1)
    hostport = authority:sub(at_pos + 1)
  else
    hostport = authority
  end
  if hostport == "" then return nil end

  local host, port
  if hostport:sub(1, 1) == "[" then
    -- IPv6 literal: [::1] or [::1]:8080
    local h, tail = hostport:match("^(%[[^%]]+%])(.*)$")
    if not h then return nil end
    host = h
    if tail ~= "" then
      port = tail:match("^:(%d+)$")
      if not port then return nil end
    end
  else
    local colon_pos = hostport:find(":", 1, true)
    if colon_pos then
      host = hostport:sub(1, colon_pos - 1)
      port = hostport:sub(colon_pos + 1)
      if host == "" or not port:match("^%d+$") then return nil end
    else
      host = hostport
    end
    if host:find("[^A-Za-z0-9%.%-_]") then return nil end
  end
  if port then
    local pnum = tonumber(port)
    if not pnum or pnum < 1 or pnum > 65535 then return nil end
  end

  return {
    scheme = scheme,
    authority = authority,
    userinfo = userinfo,
    host = host,
    port = port,
    path = path,
    query = query,
    fragment = fragment,
  }
end

function M.short_id(id)
  if type(id) ~= "string" then return "" end
  local t = M.trim(id)
  if t == "" then return "" end
  -- Strip Rex prefix like "block:" or "session:" before shortening
  local body = t:match("^[^:]+:(.+)$") or t
  if #body <= 8 then return body end
  return "\226\128\166" .. body:sub(-6)
end

-- Pure Lua 5.1 32-bit DJB2 hash (no bitwise library required).
function M.hash32_hex(str)
  local h = 5381
  for i = 1, #str do
    h = (h * 33 + str:byte(i)) % 4294967296
  end
  return string.format("%08x", h)
end

-- Build a deterministic, ASCII-safe Bark notification ID (<= 64 bytes for APNs collapse-id).
-- Always includes a hash of raw `record_id` for non-root records so characters replaced
-- during sanitization (e.g. `worker/1` vs `worker_1`) never collide.
function M.make_bark_id(block_id, record_id)
  local blk = M.trim(block_id or "")
  if blk == "" then return "" end
  local body = (blk:match("^[^:]+:(.+)$") or blk):gsub("[^A-Za-z0-9]", "")
  local blk_part = #body > 12 and body:sub(-12) or body
  if blk_part == "" then
    blk_part = M.hash32_hex(blk)
  end
  local base = "rex-" .. blk_part
  local rec = M.trim(record_id or "")
  if rec == "" then
    return base
  end
  local suffix = "-" .. M.hash32_hex(rec)
  local safe_rec = rec:gsub("[^A-Za-z0-9%.%-_]", "_")
  local max_rec = 64 - #base - 1 - #suffix
  if #safe_rec > max_rec then
    safe_rec = safe_rec:sub(1, max_rec)
  end
  return base .. "-" .. safe_rec .. suffix
end

-- Format elapsed working duration in human-readable localized form.
function M.format_duration(ms, locale)
  if type(ms) ~= "number" or ms < 0 or ms ~= ms or ms == math.huge then
    return ""
  end
  local zh = (locale == "zh-CN")
  if ms < 1000 then
    return zh and "<1秒" or "<1s"
  end
  local total_sec = math.floor(ms / 1000)
  local hours = math.floor(total_sec / 3600)
  local mins = math.floor((total_sec % 3600) / 60)
  local secs = total_sec % 60
  if hours > 0 then
    if zh then
      return string.format("%d小时%d分%d秒", hours, mins, secs)
    end
    return string.format("%dh %dm %ds", hours, mins, secs)
  elseif mins > 0 then
    if zh then
      return string.format("%d分%d秒", mins, secs)
    end
    return string.format("%dm %ds", mins, secs)
  else
    if zh then
      return string.format("%d秒", secs)
    end
    return string.format("%ds", secs)
  end
end

-- Parse RFC 3339 timestamp (e.g. Rex `record.updated_at`) into UTC Unix epoch milliseconds,
-- matching `os.time() * 1000` regardless of local timezone.
function M.parse_rfc3339_ms(ts)
  if type(ts) ~= "string" then return nil end
  local y, mo, d, h, mi, s, frac, tz = ts:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[Tt](%d%d):(%d%d):(%d%d)(%.?%d*)(.*)$")
  if not y then return nil end
  local t_local = os.time({
    year = tonumber(y),
    month = tonumber(mo),
    day = tonumber(d),
    hour = tonumber(h),
    min = tonumber(mi),
    sec = tonumber(s),
  })
  if not t_local then return nil end
  local utc_of_t = os.time(os.date("!*t", t_local))
  local local_offset = os.difftime(t_local, utc_of_t)
  local ts_offset = 0
  if tz and tz ~= "" and tz ~= "Z" and tz ~= "z" then
    local sign, tzh, tzm = tz:match("^([%+%-])(%d%d):?(%d%d)$")
    if sign then
      ts_offset = (tonumber(tzh) * 3600 + tonumber(tzm) * 60) * (sign == "-" and -1 or 1)
    end
  end
  local sub_ms = 0
  if frac and #frac > 1 then
    local digits = (frac:sub(2) .. "000"):sub(1, 3)
    sub_ms = tonumber(digits) or 0
  end
  return (t_local + local_offset - ts_offset) * 1000 + sub_ms
end

function M.read_file(path)
  local f, err = io.open(path, "rb")
  if not f then return nil, err end
  local content = f:read("*a")
  f:close()
  return content
end

function M.file_exists(path)
  local f = io.open(path, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

function M.dirname(path)
  if type(path) ~= "string" then return "." end
  local dir = path:match("^(.*)[/\\][^/\\]+$")
  if not dir or dir == "" then
    if path:sub(1, 1) == "/" then return "/" end
    return "."
  end
  return dir
end

function M.path_join(a, b)
  if not a or a == "" then return b end
  if not b or b == "" then return a end
  local sep = package.config:sub(1, 1) or "/"
  if a:sub(-1) == "/" or a:sub(-1) == "\\" then
    return a .. b
  end
  return a .. sep .. b
end

function M.is_windows()
  return (package.config:sub(1, 1) == "\\")
end

-- Resolve a JSON codec: prefers Rex's built-in `rex.json`, falls back to a tiny
-- pure-Lua codec so unit tests can also run offline in standalone LuaJIT.
function M.json_encode(value, opts)
  if _G.rex and _G.rex.json and _G.rex.json.encode then
    return _G.rex.json.encode(value, opts)
  end
  return M._fallback_json_encode(value, opts and opts.indent and 0 or nil)
end

function M.json_decode(text)
  if _G.rex and _G.rex.json and _G.rex.json.decode then
    return _G.rex.json.decode(text)
  end
  return M._fallback_json_decode(text)
end

local function escape_json_string(s)
  local map = {
    ["\\"] = "\\\\",
    ['"'] = '\\"',
    ["\b"] = "\\b",
    ["\f"] = "\\f",
    ["\n"] = "\\n",
    ["\r"] = "\\r",
    ["\t"] = "\\t",
  }
  return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
    return map[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

function M._fallback_json_encode(v, indent)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return v and "true" or "false" end
  if t == "number" then
    if not M.is_finite_number(v) then return nil, "cannot encode non-finite number" end
    return tostring(v)
  end
  if t == "string" then return escape_json_string(v) end
  if t ~= "table" then return nil, "unsupported type: " .. t end

  if M.is_array_like(v) then
    local parts = {}
    for i = 1, #v do
      local enc, err = M._fallback_json_encode(v[i], indent and (indent + 2) or nil)
      if not enc then return nil, err end
      parts[i] = enc
    end
    if indent then
      local pad = string.rep(" ", indent)
      local inner = string.rep(" ", indent + 2)
      return "[\n" .. inner .. table.concat(parts, ",\n" .. inner) .. "\n" .. pad .. "]"
    end
    return "[" .. table.concat(parts, ",") .. "]"
  end

  local keys = {}
  for k, _ in pairs(v) do
    if type(k) ~= "string" then return nil, "object keys must be strings" end
    keys[#keys + 1] = k
  end
  table.sort(keys)
  if #keys == 0 then return "{}" end
  local parts = {}
  for i, k in ipairs(keys) do
    local enc, err = M._fallback_json_encode(v[k], indent and (indent + 2) or nil)
    if not enc then return nil, err end
    if indent then
      parts[i] = escape_json_string(k) .. ": " .. enc
    else
      parts[i] = escape_json_string(k) .. ":" .. enc
    end
  end
  if indent then
    local pad = string.rep(" ", indent)
    local inner = string.rep(" ", indent + 2)
    return "{\n" .. inner .. table.concat(parts, ",\n" .. inner) .. "\n" .. pad .. "}"
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

-- Minimal RFC 8259 JSON decoder for offline LuaJIT testing (matches rex.json.decode semantics:
-- null becomes nil, and null in arrays is skipped).
function M._fallback_json_decode(str)
  if type(str) ~= "string" then return nil, "expected string" end
  local pos = 1
  local len = #str

  local function skip_ws()
    while pos <= len do
      local c = str:byte(pos)
      if c == 32 or c == 9 or c == 10 or c == 13 then
        pos = pos + 1
      else
        break
      end
    end
  end

  local parse_value

  local function codepoint_to_utf8(cp)
    if cp <= 0x7F then
      return string.char(cp)
    elseif cp <= 0x7FF then
      return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    elseif cp <= 0xFFFF then
      return string.char(
        0xE0 + math.floor(cp / 4096),
        0x80 + (math.floor(cp / 64) % 64),
        0x80 + (cp % 64)
      )
    else
      return string.char(
        0xF0 + math.floor(cp / 262144),
        0x80 + (math.floor(cp / 4096) % 64),
        0x80 + (math.floor(cp / 64) % 64),
        0x80 + (cp % 64)
      )
    end
  end

  local function parse_string()
    pos = pos + 1 -- skip opening "
    local out = {}
    while pos <= len do
      local c = str:sub(pos, pos)
      if c == '"' then
        pos = pos + 1
        return table.concat(out)
      elseif c == "\\" then
        pos = pos + 1
        local esc = str:sub(pos, pos)
        if esc == '"' or esc == "\\" or esc == "/" then
          out[#out + 1] = esc
          pos = pos + 1
        elseif esc == "b" then out[#out + 1] = "\b"; pos = pos + 1
        elseif esc == "f" then out[#out + 1] = "\f"; pos = pos + 1
        elseif esc == "n" then out[#out + 1] = "\n"; pos = pos + 1
        elseif esc == "r" then out[#out + 1] = "\r"; pos = pos + 1
        elseif esc == "t" then out[#out + 1] = "\t"; pos = pos + 1
        elseif esc == "u" then
          local hex = str:sub(pos + 1, pos + 4)
          if not hex:match("^[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]$") then
            return nil, "invalid unicode escape"
          end
          local cp = tonumber(hex, 16)
          pos = pos + 5
          if cp >= 0xD800 and cp <= 0xDBFF and str:sub(pos, pos + 1) == "\\u" then
            local hex2 = str:sub(pos + 2, pos + 5)
            local lo = tonumber(hex2, 16)
            if lo and lo >= 0xDC00 and lo <= 0xDFFF then
              cp = 0x10000 + ((cp - 0xD800) * 1024) + (lo - 0xDC00)
              pos = pos + 6
            end
          end
          out[#out + 1] = codepoint_to_utf8(cp)
        else
          return nil, "invalid escape"
        end
      elseif c:byte() < 32 then
        return nil, "control char in string"
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
    return nil, "unterminated string"
  end

  local function parse_number()
    local s, e = str:find("^%-?%d+%.?%d*[eE]?[%+%-]?%d*", pos)
    if not s then return nil, "invalid number" end
    local raw = str:sub(s, e)
    if raw:match("^%-?0%d") or raw:match("%.$") or raw:match("[eE][%+%-]?$") then
      return nil, "invalid number"
    end
    local n = tonumber(raw)
    if not n then return nil, "invalid number" end
    pos = e + 1
    return n
  end

  local function parse_array()
    pos = pos + 1 -- skip [
    local arr = {}
    skip_ws()
    if str:sub(pos, pos) == "]" then
      pos = pos + 1
      return arr
    end
    while pos <= len do
      skip_ws()
      local val, err, is_null = parse_value()
      if err then return nil, err end
      if not is_null then
        arr[#arr + 1] = val
      end
      skip_ws()
      local ch = str:sub(pos, pos)
      if ch == "]" then
        pos = pos + 1
        return arr
      elseif ch == "," then
        pos = pos + 1
      else
        return nil, "expected , or ]"
      end
    end
    return nil, "unterminated array"
  end

  local function parse_object()
    pos = pos + 1 -- skip {
    local obj = {}
    skip_ws()
    if str:sub(pos, pos) == "}" then
      pos = pos + 1
      return obj
    end
    while pos <= len do
      skip_ws()
      if str:sub(pos, pos) ~= '"' then return nil, "expected string key" end
      local k, kerr = parse_string()
      if kerr then return nil, kerr end
      skip_ws()
      if str:sub(pos, pos) ~= ":" then return nil, "expected :" end
      pos = pos + 1
      skip_ws()
      local val, verr, is_null = parse_value()
      if verr then return nil, verr end
      if not is_null then
        obj[k] = val
      end
      skip_ws()
      local ch = str:sub(pos, pos)
      if ch == "}" then
        pos = pos + 1
        return obj
      elseif ch == "," then
        pos = pos + 1
      else
        return nil, "expected , or }"
      end
    end
    return nil, "unterminated object"
  end

  parse_value = function()
    skip_ws()
    local c = str:sub(pos, pos)
    if c == '"' then return parse_string()
    elseif c == "{" then return parse_object()
    elseif c == "[" then return parse_array()
    elseif c == "t" and str:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
    elseif c == "f" and str:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
    elseif c == "n" and str:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil, nil, true
    elseif c == "-" or (c >= "0" and c <= "9") then return parse_number()
    else return nil, "unexpected character at " .. pos end
  end

  skip_ws()
  local val, err = parse_value()
  if err then return nil, err end
  skip_ws()
  if pos <= len then return nil, "trailing characters" end
  return val
end

return M
