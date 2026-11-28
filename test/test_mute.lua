local mute = require("src.mute")

return function(T)
  T.test("mute 30m/1h global mute, expiration, block/session toggle, and resume", function()
    local tmp = "/tmp/rex-bark-mute-test-" .. tostring(os.time()) .. "-" .. tostring(math.random(100000)) .. ".json"
    os.remove(tmp)

    local now = 1700000000
    local ctx = { session_id = "session:s1", block_id = "block:b1" }

    -- Missing file => not muted
    local st0 = mute.load(tmp, now)
    local muted, reason = mute.is_muted(st0, "session:s1", "block:b1", now)
    T.eq(muted, false)
    T.eq(reason, nil)

    -- Mute 30m
    local r1 = mute.apply_choice(tmp, "30m", ctx, now, function() end)
    T.eq(r1.action, "muted_global")
    T.eq(r1.until_sec, now + 1800)

    local st1 = mute.load(tmp, now + 60)
    muted, reason = mute.is_muted(st1, "session:s1", "block:b1", now + 60)
    T.eq(muted, true)
    T.eq(reason, "global")
    T.match(mute.remaining_text(st1.global_until, now + 60, "zh-CN"), "29 分钟")
    T.match(mute.remaining_text(st1.global_until, now + 60, "en"), "29m left")

    -- Auto-expires after 30m
    local st_exp = mute.load(tmp, now + 1800)
    muted = mute.is_muted(st_exp, "session:s1", "block:b1", now + 1800)
    T.eq(muted, false)

    -- Block toggle mute / unmute
    local rb1 = mute.apply_choice(tmp, "block", ctx, now + 1800, function() end)
    T.eq(rb1.action, "muted_block")
    local stb = mute.load(tmp, now + 1800)
    muted, reason = mute.is_muted(stb, "session:s1", "block:b1", now + 1800)
    T.eq(muted, true)
    T.eq(reason, "block")
    local m_other = mute.is_muted(stb, "session:s1", "block:b2", now + 1800)
    T.eq(m_other, false)

    local rb2 = mute.apply_choice(tmp, "block", ctx, now + 1800, function() end)
    T.eq(rb2.action, "unmuted_block")

    -- Session mute + resume clears all
    local rs1 = mute.apply_choice(tmp, "session", ctx, now + 1800, function() end)
    T.eq(rs1.action, "muted_session")
    local sts = mute.load(tmp, now + 1800)
    muted, reason = mute.is_muted(sts, "session:s1", "block:b2", now + 1800)
    T.eq(muted, true)
    T.eq(reason, "session")

    local rr = mute.apply_choice(tmp, "resume", ctx, now + 1800, function() end)
    T.eq(rr.action, "resumed")
    local str = mute.load(tmp, now + 1800)
    muted = mute.is_muted(str, "session:s1", "block:b1", now + 1800)
    T.eq(muted, false)

    -- Corrupt JSON fails open safely
    local f = assert(io.open(tmp, "wb"))
    f:write("{bad json")
    f:close()
    local st_bad = mute.load(tmp, now)
    T.eq(mute.is_muted(st_bad, "session:s1", "block:b1", now), false)

    os.remove(tmp)
  end)
end
