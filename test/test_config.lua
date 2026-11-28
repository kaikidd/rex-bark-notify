local config = require("src.config")
local util = require("src.util")

return function(T)
  T.test("config defaults", function()
    local cfg = config.normalize({})
    T.eq(cfg.enabled, true)
    T.eq(cfg.locale, "zh-CN")
    T.eq(cfg.timeout_ms, 5000)
    T.eq(cfg.retries, 1)
    T.eq(cfg.dedup_window_ms, 3000)
    T.eq(cfg.rate_limit_ms, 1000)
    T.eq(cfg.grace_ms, 8000)
    T.eq(cfg.min_working_ms, 15000)
    T.eq(cfg.replace_by_record, true)
    T.eq(cfg.auto_dismiss, true)
    T.eq(cfg.uuremote.enabled, false)
    T.eq(cfg.uuremote.window_type, 0)
  end)

  T.test("config validates grace_ms, min_working_ms, replace_by_record, auto_dismiss, and notification.id", function()
    local cfg = config.normalize({
      grace_ms = 5000,
      min_working_ms = 20000,
      replace_by_record = false,
      auto_dismiss = false,
      notification = { id = "custom-{block_short_id}" },
      states = {
        error = { enabled = true, grace_ms = 0 },
      },
    })
    T.eq(cfg.grace_ms, 5000)
    T.eq(cfg.min_working_ms, 20000)
    T.eq(cfg.replace_by_record, false)
    T.eq(cfg.auto_dismiss, false)
    T.eq(cfg.states.error.grace_ms, 0)
    T.eq(cfg.notification.id, "custom-{block_short_id}")

    T.throws(function() config.normalize({ grace_ms = -1 }) end, "grace_ms")
    T.throws(function() config.normalize({ grace_ms = 300001 }) end, "grace_ms")
    T.throws(function() config.normalize({ min_working_ms = -5 }) end, "min_working_ms")
    T.throws(function() config.normalize({ replace_by_record = "yes" }) end, "replace_by_record")
    T.throws(function() config.normalize({ auto_dismiss = 1 }) end, "auto_dismiss")
    T.throws(function() config.normalize({ states = { done = { grace_ms = -1 } } }) end, "grace_ms")
  end)

  T.test("config validates escalation and screen_excerpt options", function()
    local def = config.normalize({})
    T.eq(def.escalation.enabled, false)
    T.eq(def.escalation.after_ms, 60000)
    T.eq(def.escalation.states.blocked, true)
    T.eq(def.escalation.notification.level, "critical")
    T.eq(def.escalation.notification.call, "1")
    T.eq(def.screen_excerpt.enabled, false)
    T.eq(def.screen_excerpt.only_when_msg_missing, true)
    T.eq(def.screen_excerpt.lines, 3)
    T.eq(def.screen_excerpt.max_chars, 240)
    T.eq(def.screen_excerpt.target, "body")

    local custom = config.normalize({
      escalation = {
        enabled = true,
        after_ms = 30000,
        states = { "blocked", "error" },
        initial_notification = { level = "active", call = "0" },
        notification = { level = "critical", call = "1", sound = "alarm", volume = 6 },
      },
      screen_excerpt = {
        enabled = true,
        only_when_msg_missing = false,
        lines = 4,
        max_chars = 300,
        target = "both",
      },
    })
    T.eq(custom.escalation.enabled, true)
    T.eq(custom.escalation.after_ms, 30000)
    T.eq(custom.escalation.states.error, true)
    T.eq(custom.screen_excerpt.target, "both")

    T.throws(function() config.normalize({ escalation = { after_ms = 500 } }) end, "after_ms")
    T.throws(function() config.normalize({ escalation = { states = { "working" } } }) end, "invalid state")
    T.throws(function() config.normalize({ screen_excerpt = { lines = 11 } }) end, "lines")
    T.throws(function() config.normalize({ screen_excerpt = { target = "title" } }) end, "target")
  end)

  T.test("config rejects unknown root key without echoing key", function()
    local err = T.throws(function()
      config.normalize({ super_secret_typo = "token123" })
    end, "unknown option")
    T.falsy(err:find("super_secret_typo", 1, true), "must not echo unknown key")
    T.falsy(err:find("token123", 1, true), "must not echo value")
  end)

  T.test("config validates bark_url endpoints and /push + device_key", function()
    local c1 = config.normalize({ bark_url = "https://api.day.app/realkey123" })
    T.eq(c1.bark_url, "https://api.day.app/realkey123")
    config.require_endpoint(c1)

    local c2 = config.normalize({ bark_url = "https://bark.example.com/prefix/push", device_key = "k123" })
    T.eq(c2.device_key, "k123")
    config.require_endpoint(c2)

    T.throws(function()
      config.normalize({ bark_url = "https://bark.example.com/push" })
    end, "requires device_key")

    T.throws(function()
      config.normalize({ bark_url = "https://api.day.app/mykey", device_key = "extra" })
    end, "requires a /push")

    T.throws(function()
      config.normalize({ bark_url = "https://user:pass@api.day.app/key" })
    end, "without userinfo")

    T.throws(function()
      config.normalize({ bark_url = "https://api.day.app/key?sound=alarm" })
    end, "without userinfo")

    T.throws(function()
      config.normalize({ bark_url = "https://api.day.app/" })
    end, "push endpoint")

    T.throws(function()
      local c = config.normalize({ bark_url = "https://api.day.app/YOUR_BARK_KEY" })
      config.require_endpoint(c)
    end, "Replace the example")
  end)

  T.test("config env overrides BARK_URL and BARK_DEVICE_KEY", function()
    local cfg = config.normalize({
      bark_url = "https://api.day.app/YOUR_BARK_KEY",
    }, {
      BARK_URL = "https://self.example.com/push",
      BARK_DEVICE_KEY = "env-key-999",
    })
    T.eq(cfg.bark_url, "https://self.example.com/push")
    T.eq(cfg.device_key, "env-key-999")
    config.require_endpoint(cfg)
  end)

  T.test("config validates call, volume, level, badge, isArchive and false removal", function()
    local cfg = config.normalize({
      notification = {
        level = "critical",
        call = "1",
        volume = 5.5,
        badge = 3,
        isArchive = 1,
        icon = false,
      },
      states = {
        done = { enabled = true, notification = { call = 0, volume = 0 } },
        blocked = { enabled = true, notification = { call = false, volume = false } },
        error = { enabled = false },
      },
    })
    T.eq(cfg.notification.call, "1")
    T.eq(cfg.notification.volume, 5.5)
    T.eq(cfg.notification.icon, false)

    T.throws(function()
      config.normalize({ notification = { call = true } })
    end, "call must be")

    T.throws(function()
      config.normalize({ notification = { volume = "5" } })
    end, "volume must be")

    T.throws(function()
      config.normalize({ notification = { volume = 11 } })
    end, "volume must be")

    T.throws(function()
      config.normalize({ notification = { body = false } })
    end, "body cannot be removed")

    T.throws(function()
      config.normalize({ notification = { title = "{unknown_var}" } })
    end, "unknown template variable")

    T.throws(function()
      config.normalize({ states = { working = { enabled = true } } })
    end, "unknown option")
  end)

  T.test("config validates uuremote rules", function()
    local c1 = config.normalize({ uuremote = { enabled = true } })
    T.eq(c1.uuremote.enabled, true)

    local c2 = config.normalize({
      uuremote = {
        enabled = true,
        anonymous_device_id = "opaque+/=&",
        window_type = 1,
        callback = "myapp://result",
      },
    })
    T.eq(c2.uuremote.window_type, 1)

    T.throws(function()
      config.normalize({ uuremote = { enabled = true, window_type = 1 } })
    end, "requires anonymous_device_id")

    T.throws(function()
      config.normalize({ uuremote = { enabled = true, callback = "myapp://result" } })
    end, "requires anonymous_device_id")

    T.throws(function()
      config.normalize({ uuremote = { enabled = true, anonymous_device_id = "id", callback = "not-a-url" } })
    end, "scheme and host")
  end)

  T.test("config path resolution prefers explicit then REX_BARK_CONFIG then XDG then HOME", function()
    T.eq(config.config_path("/explicit/a.json", { REX_BARK_CONFIG = "/env/b.json" }), "/explicit/a.json")
    T.eq(config.config_path(nil, { REX_BARK_CONFIG = "/env/b.json", XDG_CONFIG_HOME = "/xdg" }), "/env/b.json")
    if not util.is_windows() then
      T.eq(config.config_path(nil, { XDG_CONFIG_HOME = "/xdg", HOME = "/home/u" }), "/xdg/rex/bark-notify.json")
      T.eq(config.config_path(nil, { HOME = "/home/u" }), "/home/u/.config/rex/bark-notify.json")
    end
  end)

  T.test("config init creates file and refuses overwrite", function()
    local tmp = "/tmp/rex-bark-test-init-" .. tostring(os.time()) .. "-" .. tostring(math.random(100000)) .. ".json"
    os.remove(tmp)
    local created = config.init(tmp, "en", function() end)
    T.eq(created, tmp)
    local raw = util.read_file(tmp)
    T.match(raw, '"locale": "en"')
    T.match(raw, "YOUR_BARK_KEY")

    T.throws(function()
      config.init(tmp, "zh-CN", function() end)
    end, "already exists")
    os.remove(tmp)
  end)
end
