local config = require("src.config")
local bark = require("src.bark")

return function(T)
  T.test("bark.build_request keeps URL, device_key, and body out of argv", function()
    local cfg = config.normalize({
      bark_url = "https://bark.example.com/push",
      device_key = "SUPER_SECRET_KEY_123",
    })
    local argv, stdin = bark.build_request(cfg, { title = 'Hello "World"', body = "Line1\nLine2" })
    local joined_argv = table.concat(argv, " ")
    T.falsy(joined_argv:find("SUPER_SECRET_KEY_123", 1, true), "device_key must not be in argv")
    T.falsy(joined_argv:find("bark.example.com", 1, true), "bark_url must not be in argv")
    T.falsy(joined_argv:find("Hello", 1, true), "payload must not be in argv")
    T.match(joined_argv, "%-q")
    T.match(joined_argv, "%-%-config %-")
    T.match(stdin, 'url = "https://bark%.example%.com/push"')
    T.match(stdin, "SUPER_SECRET_KEY_123")
  end)

  T.test("bark.evaluate_result handles HTTP, Bark JSON, redirects, timeouts, and size caps", function()
    local r_ok = bark.evaluate_result({ ok = true, code = 0 }, '{"code":200,"message":"success"}\n200', false)
    T.eq(r_ok.ok, true)

    local r_302 = bark.evaluate_result({ ok = true, code = 0 }, "\n302", false)
    T.eq(r_302.ok, false)
    T.eq(r_302.retry, false)
    T.match(r_302.error, "redirect")

    local r_400 = bark.evaluate_result({ ok = true, code = 0 }, '{"code":400}\n400', false)
    T.eq(r_400.ok, false)
    T.eq(r_400.retry, false)
    T.eq(r_400.error, "Bark HTTP 400")

    local r_429 = bark.evaluate_result({ ok = true, code = 0 }, "\n429", false)
    T.eq(r_429.ok, false)
    T.eq(r_429.retry, true)

    local r_503 = bark.evaluate_result({ ok = true, code = 0 }, "\n503", false)
    T.eq(r_503.ok, false)
    T.eq(r_503.retry, true)

    local r_b500 = bark.evaluate_result({ ok = true, code = 0 }, '{"code":502}\n200', false)
    T.eq(r_b500.ok, false)
    T.eq(r_b500.retry, true)

    local r_b400 = bark.evaluate_result({ ok = true, code = 0 }, '{"code":400}\n200', false)
    T.eq(r_b400.ok, false)
    T.eq(r_b400.retry, false)

    local r_badjson = bark.evaluate_result({ ok = true, code = 0 }, "not json\n200", false)
    T.eq(r_badjson.ok, false)
    T.eq(r_badjson.retry, false)

    local r_timeout = bark.evaluate_result({ ok = false, code = 28, timed_out = true }, "", false)
    T.eq(r_timeout.ok, false)
    T.eq(r_timeout.retry, true)
    T.match(r_timeout.error, "timed out")

    local r_big = bark.evaluate_result({ ok = true, code = 0 }, "", true)
    T.eq(r_big.ok, false)
    T.eq(r_big.retry, false)
    T.match(r_big.error, "too large")
  end)

  T.test("bark.send_sync retries transient errors with exponential backoff", function()
    local cfg = config.normalize({ bark_url = "https://api.day.app/realkey", retries = 2 })
    local calls = 0
    local sleeps = {}
    local res = bark.send_sync(cfg, { body = "hi" }, {
      exec = function()
        calls = calls + 1
        if calls < 3 then
          return { ok = true, code = 0, stdout = "\n503" }
        end
        return { ok = true, code = 0, stdout = '{"code":200}\n200' }
      end,
      sleep = function(sec) sleeps[#sleeps + 1] = sec end,
    })
    T.eq(res.attempts, 3)
    T.eq(#sleeps, 2)
    T.eq(sleeps[1], 0.25)
    T.eq(sleeps[2], 0.5)
  end)

  T.test("bark.send_async retries non-blockingly via rex.after", function()
    local cfg = config.normalize({ bark_url = "https://api.day.app/realkey", retries = 1 })
    local attempts = 0
    local queue = {}
    local done_res, done_err

    bark.send_async(cfg, { body = "hi" }, function(res, err)
      done_res, done_err = res, err
    end, {
      after = function(_, fn) queue[#queue + 1] = fn end,
      exec_start = function(_, opts)
        attempts = attempts + 1
        local body = attempts == 1 and "\n429" or '{"code":200}\n200'
        opts.stdout(body)
        local ticks = 0
        return {
          running = function()
            ticks = ticks + 1
            return ticks == 1
          end,
          wait = function()
            return { ok = true, code = 0 }
          end,
        }
      end,
    })

    while #queue > 0 do
      local fn = table.remove(queue, 1)
      fn()
    end
    T.eq(done_err, nil)
    T.eq(done_res.attempts, 2)
  end)

  T.test("bark.dismiss_payload and dismiss_async send id + delete=1", function()
    T.eq(bark.dismiss_payload(""), nil)
    local dp = bark.dismiss_payload("rex-995ea72e89b6")
    T.eq(dp.id, "rex-995ea72e89b6")
    T.eq(dp.delete, "1")

    local cfg = config.normalize({ bark_url = "https://api.day.app/realkey", retries = 2 })
    local captured_stdin
    local queue = {}
    local done_res, done_err
    bark.dismiss_async(cfg, "rex-995ea72e89b6", function(res, err)
      done_res, done_err = res, err
    end, {
      after = function(_, fn) queue[#queue + 1] = fn end,
      exec_start = function(_, opts)
        captured_stdin = opts.stdin
        opts.stdout('{"code":200}\n200')
        return {
          running = function() return false end,
          wait = function() return { ok = true, code = 0 } end,
        }
      end,
    })
    while #queue > 0 do table.remove(queue, 1)() end
    T.eq(done_err, nil)
    T.eq(done_res.attempts, 1)
    T.match(captured_stdin, '\\"delete\\":\\"1\\"')
    T.match(captured_stdin, '\\"id\\":\\"rex%-995ea72e89b6\\"')
  end)
end
