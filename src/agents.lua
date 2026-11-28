-- Built-in coding agent & CLI tool names, OSC 7501 app aliases, and LobeHub PNG avatars.
-- Uses LobeHub's 640x640 PNG brand icons (WebP avatars failed real iOS Bark display tests).

local M = {}

M.AVATAR_BASE_URL = "https://unpkg.com/@lobehub/icons-static-png@1.97.0/light"

M.APPS = {
  pi = { name = "Pi", avatar = "pi" },
  claude = { name = "Claude Code", avatar = "claudecode" },
  codex = { name = "Codex", avatar = "codex" },
  gemini = { name = "Gemini CLI", avatar = "geminicli" },
  cursor = { name = "Cursor Agent", avatar = "cursor" },
  devin = { name = "Devin CLI", avatar = "devin" },
  agy = { name = "Antigravity CLI", avatar = "antigravity" },
  cline = { name = "Cline", avatar = "cline" },
  omp = { name = "OMP", avatar = nil },
  mastracode = { name = "MastraCode", avatar = "mastra" },
  opencode = { name = "OpenCode", avatar = "opencode" },
  copilot = { name = "GitHub Copilot CLI", avatar = "githubcopilot" },
  kimi = { name = "Kimi Code CLI", avatar = "kimi" },
  kiro = { name = "Kiro CLI", avatar = "kiro" },
  droid = { name = "Droid", avatar = nil },
  amp = { name = "Amp", avatar = "amp" },
  grok = { name = "Grok CLI", avatar = "grok" },
  hermes = { name = "Hermes Agent", avatar = "hermesagent" },
  kilo = { name = "Kilo Code CLI", avatar = "kilocode" },
  qodercli = { name = "Qoder CLI", avatar = "qoder" },
  qwen = { name = "Qwen Code", avatar = "qwen" },
  maki = { name = "Maki", avatar = nil },
  muse = { name = "Muse", avatar = nil },
}

-- Common OSC 7501 `app` identifiers mapped to canonical entries above.
M.ALIASES = {
  ["claude-code"] = "claude",
  ["claude_code"] = "claude",
  ["gemini-cli"] = "gemini",
  ["gemini_cli"] = "gemini",
  ["cursor-agent"] = "cursor",
  ["cursor_agent"] = "cursor",
  ["antigravity"] = "agy",
  ["antigravity-cli"] = "agy",
  ["github-copilot"] = "copilot",
  ["github_copilot"] = "copilot",
  ["copilot-cli"] = "copilot",
  ["kimi-code"] = "kimi",
  ["kimi_code"] = "kimi",
  ["kilo-code"] = "kilo",
  ["kilo_code"] = "kilo",
  ["qoder"] = "qodercli",
  ["qwen-code"] = "qwen",
  ["qwen_code"] = "qwen",
  ["hermes-agent"] = "hermes",
  ["hermes_agent"] = "hermes",
  ["devin-cli"] = "devin",
  ["kiro-cli"] = "kiro",
  ["grok-cli"] = "grok",
  ["mastra"] = "mastracode",
}

function M.defaults(app_id)
  if type(app_id) ~= "string" or app_id == "" then return nil end
  local lower = app_id:lower()
  local canonical = M.ALIASES[lower] or lower
  local entry = M.APPS[canonical]
  if not entry then return nil end
  local result = { name = entry.name }
  if entry.avatar then
    result.icon = M.AVATAR_BASE_URL .. "/" .. entry.avatar .. ".png"
  end
  return result
end

return M
