local agents = require("src.agents")

return function(T)
  T.test("agents covers 23 canonical entries with 19 PNG avatars and 4 nil", function()
    local total, with_icon, without_icon = 0, 0, 0
    for id, _ in pairs(agents.APPS) do
      total = total + 1
      local d = agents.defaults(id)
      T.truthy(d and d.name, "expected name for " .. id)
      if d.icon then
        with_icon = with_icon + 1
        T.match(d.icon, "^https://unpkg%.com/@lobehub/icons%-static%-png@1%.97%.0/light/.+%.png$")
      else
        without_icon = without_icon + 1
      end
    end
    T.eq(total, 23, "total canonical agents")
    T.eq(with_icon, 19, "agents with PNG avatar")
    T.eq(without_icon, 4, "agents without avatar")
  end)

  T.test("agents resolves OSC 7501 aliases case-insensitively", function()
    local d1 = agents.defaults("claude-code")
    T.eq(d1.name, "Claude Code")
    T.match(d1.icon, "/claudecode%.png$")

    local d2 = agents.defaults("Claude-Code")
    T.eq(d2.name, "Claude Code")

    local d3 = agents.defaults("gemini-cli")
    T.eq(d3.name, "Gemini CLI")
    T.match(d3.icon, "/geminicli%.png$")

    local d4 = agents.defaults("antigravity")
    T.eq(d4.name, "Antigravity CLI")
    T.match(d4.icon, "/antigravity%.png$")

    local d5 = agents.defaults("droid")
    T.eq(d5.name, "Droid")
    T.eq(d5.icon, nil)

    T.eq(agents.defaults("terraform"), nil)
    T.eq(agents.defaults(""), nil)
  end)
end
