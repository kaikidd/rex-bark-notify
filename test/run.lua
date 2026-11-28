-- Pure Lua unit test runner.
-- Works in both Rex (`rex do test/run.lua`) and standalone LuaJIT (`luajit test/run.lua`).

do
  local sep = package.config:sub(1, 1) or "/"
  local test_dir
  local info = debug and debug.getinfo and debug.getinfo(1, "S")
  local source = info and info.source or ""
  if source ~= "" then
    local script_path = source:sub(1, 1) == "@" and source:sub(2) or source
    test_dir = script_path:match("^(.*)[/\\][^/\\]+$")
  end
  if not test_dir or test_dir == "" then
    -- Rex pre-populates package.path with the script's own directory.
    test_dir = package.path:match("^([^;]+)[/\\]%?%.lua")
  end
  if test_dir and test_dir ~= "" then
    local root_dir = test_dir:match("^(.*)[/\\][^/\\]+$") or "."
    package.path = root_dir .. sep .. "?.lua;" .. test_dir .. sep .. "?.lua;" .. package.path
  end
end

-- Use a table for counters (immune to Lua VM open-upvalue quirks after pcall errors).
local stats = { passed = 0, failed = 0 }

local T = {}

function T.test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    stats.passed = stats.passed + 1
    print("PASS: " .. name)
  else
    stats.failed = stats.failed + 1
    io.stderr:write("FAIL: " .. name .. "\n  " .. tostring(err) .. "\n")
  end
end

function T.eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", msg or "mismatch", tostring(expected), tostring(actual)), 2)
  end
end

function T.truthy(val, msg)
  if not val then
    error(msg or "expected truthy value", 2)
  end
end

function T.falsy(val, msg)
  if val then
    error((msg or "expected falsy value") .. " (got " .. tostring(val) .. ")", 2)
  end
end

function T.match(str, pattern, msg)
  if type(str) ~= "string" or not str:find(pattern) then
    error(string.format("%s: %q did not match %q", msg or "pattern mismatch", tostring(str), pattern), 2)
  end
end

function T.throws(fn, pattern, msg)
  local ok, err = pcall(fn)
  if ok then
    error((msg or "expected error") .. " (no error thrown)", 2)
  end
  if pattern and not tostring(err):find(pattern) then
    error(string.format("%s: error %q did not match %q", msg or "wrong error", tostring(err), pattern), 2)
  end
  return tostring(err)
end

local suites = {
  "test_config",
  "test_agents",
  "test_message",
  "test_watcher",
  "test_bark",
  "test_mute",
  "test_screen",
}

for _, name in ipairs(suites) do
  require(name)(T)
end

print(string.format("\nSummary: %d passed, %d failed", stats.passed, stats.failed))
if stats.failed > 0 then
  if _G.rex and _G.rex.stop then
    _G.rex.stop(1)
  else
    os.exit(1)
  end
end
