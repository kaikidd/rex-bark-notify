local screen = require("src.screen")

return function(T)
  T.test("screen.extract_tail strips ANSI, skips noise lines, keeps last N lines, and truncates UTF-8 safely", function()
    local raw = table.concat({
      "old line 1",
      "\27[31mError: migration 0042 failed\27[0m",
      "Detail: duplicate column email",
      "──────────────────────────",
      "Run `npm run db:fix` to retry",
      "   ",
      "$",
    }, "\n")

    local out = screen.extract_tail(raw, 3, 240)
    T.eq(out, "Error: migration 0042 failed\nDetail: duplicate column email\nRun `npm run db:fix` to retry")

    local out2 = screen.extract_tail(raw, 2, 240)
    T.eq(out2, "Detail: duplicate column email\nRun `npm run db:fix` to retry")
  end)

  T.test("screen.redact_secrets redacts tokens, keys, JWTs, URLs, and password assignments", function()
    -- Construct synthetic token fixtures at runtime to avoid triggering secret scanners.
    local fake_sk = "sk-" .. "proj-" .. string.rep("a", 20)
    local fake_ghp = "ghp" .. "_" .. string.rep("A", 36)
    local fake_ghpat = "github_pat" .. "_" .. string.rep("B", 24)
    local fake_aws = "AKIA" .. string.rep("0", 16)
    local fake_slack = "xoxb" .. "-" .. string.rep("1", 10) .. "-" .. string.rep("x", 10)
    local fake_google_key = "AIza" .. string.rep("X", 35)

    local samples = {
      { "OPENAI_API_KEY=" .. fake_sk, fake_sk },
      { "token: " .. fake_ghp, fake_ghp },
      { fake_ghpat, fake_ghpat },
      { "aws=" .. fake_aws, fake_aws },
      { "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.signature123", "eyJhbGci" },
      { "https://alice:s3cr3t@db.example.com/app", "s3cr3t" },
      { "https://api.day.app/ExampleBarkKey999", "ExampleBarkKey999" },
      { "DB_PASSWORD=my_super_secret", "my_super_secret" },
      { fake_slack, fake_slack },
    }
    for _, pair in ipairs(samples) do
      local redacted = screen.redact_secrets(pair[1])
      T.falsy(redacted:find(pair[2], 1, true), "secret leaked in: " .. redacted)
      T.match(redacted, "%[REDACTED%]")
    end

    -- Standalone Google API key check (not behind a sensitive assignment key)
    T.eq(screen.redact_secrets(fake_google_key), "[REDACTED]")
  end)

  T.test("screen.extract_tail redacts JSON quoted keys, spaced quoted values, and escaped quotes while preserving non-sensitive fields", function()
    T.eq(
      screen.extract_tail([=[{"password":"example-demo-value"}]=], 3, 240),
      [=[{"password":"[REDACTED]"}]=]
    )
    T.eq(
      screen.extract_tail([=[{"api_key": "fake-generic-credential"}]=], 3, 240),
      [=[{"api_key": "[REDACTED]"}]=]
    )
    T.eq(
      screen.extract_tail([=[DB_PASSWORD="example demo value"]=], 3, 240),
      [=[DB_PASSWORD="[REDACTED]"]=]
    )
    T.eq(
      screen.extract_tail([=[DB_PASSWORD=example-demo-value]=], 3, 240),
      [=[DB_PASSWORD=[REDACTED]]=]
    )
    -- Escaped quotes inside quoted value + preserving non-sensitive fields on the same line
    T.eq(
      screen.extract_tail([=[{"user":"alice","password":"part1 \"quoted\" part2","ok":true}]=], 3, 240),
      [=[{"user":"alice","password":"[REDACTED]","ok":true}]=]
    )
    -- Single-quoted key & single-quoted value with spaces and escaped quote
    T.eq(
      screen.extract_tail("{'api_key': 'secret \\'inner\\' tail', 'env': 'prod'}", 3, 240),
      "{'api_key': '[REDACTED]', 'env': 'prod'}"
    )
    -- Nested JSON object under sensitive key redacts inner sensitive leaf without eating braces
    T.eq(
      screen.extract_tail([=[{"secrets":{"api_key":"nested secret val"},"host":"db1"}]=], 3, 240),
      [=[{"secrets":{"api_key":"[REDACTED]"},"host":"db1"}]=]
    )
  end)
end
