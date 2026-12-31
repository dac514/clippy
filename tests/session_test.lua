--[[
  Tests for the way through the work: Listen, Apply, Check and Listen again
  (src/session.lua). The session drives modules that touch Renoise. They are
  replaced here by a small stand-in for a song, in which Clippy's cuts make the
  mix quieter, as they do in a real one.
]]

local t = require "tests.helper"
local fake = require "tests.fake"
local flow = require "src.flow"
local hand = require "src.hand"
local measure = require "src.dsp.measure"
local plan_lib = require "src.plan"

-- The stand-in ----------------------------------------------------------------

local BASS, HATS, MASTER = 1, 2, 3

---@class World
---@field info SongInfo The song as it is now.
---@field lufs table<integer, number> The loudness of each track without Clippy's devices.
---@field loss number How much quieter Clippy's cuts make the mix, in dB.
---@field plan Plan? What the last Apply put into the song.
---@field renders { tracks: integer[], with_devices: boolean }[] Every run of Listen.
---@field waiting fun()? The end of the run that is going on.
---@field on_apply fun()? Called after an Apply, once.
---@field tool_data string?
local world

---@param muddy boolean
---@param lufs number
---@return Measurement
local function sound(muddy, lufs)
  return measure.from_curve(function(freq)
    local level = -30 - 3 * math.log(freq / 100) / math.log(2)
    if muddy and freq >= 250 and freq <= 500 then
      level = level + 12
    end
    return level
  end, { lufs = lufs, peak_db = -3 })
end

local function new_song()
  world = {
    info = {
      bpm = 120,
      tracks = {
        fake.track(BASS, "Bass"),
        fake.track(HATS, "Hats"),
        fake.track(MASTER, "Mst", { type = "master" }),
      },
    },
    lufs = { -20, -25, -12.6 },
    loss = 2.5,
    renders = {},
  }
end

---What the master's level devices in the song add, in dB.
---@return number
local function gain()
  local sum = 0
  local master_plan = world.plan and plan_lib.find(world.plan, MASTER)
  for _, move in ipairs(master_plan and plan_lib.active(master_plan) or {}) do
    sum = sum + (move.boost_db or 0) + (move.gain_db or 0)
  end
  return sum
end

---@return integer
local function count()
  local n = 0
  for _, track in ipairs(world.info.tracks) do
    for _, device in ipairs(track.devices) do
      n = n + (device.owned and 1 or 0)
    end
  end
  return n
end

local history = {}

local stand_ins = {
  ["src.solo"] = { finish = function() end, forget = function() end },
  ["src.song_reader"] = {
    read = function()
      return hand.copy(world.info)
    end,
  },
  ["src.apply"] = {
    history = history,
    count = function()
      return count(), 0
    end,
    reset = function()
      for i in ipairs(history) do
        history[i] = nil
      end
    end,
    apply = function(_, plan, written, keep)
      history[#history + 1] = { keep = keep }
      world.plan = hand.copy(plan)
      local now = fake.apply(world.info, plan, written)
      if world.on_apply then
        world.on_apply()
        world.on_apply = nil
      end
      return { devices = count(), tracks = 1, removed = 0, dropped = 0 }, now
    end,
  },
  ["src.listen"] = {
    start = function(_, opts)
      world.renders[#world.renders + 1] = { tracks = opts.tracks, with_devices = opts.with_devices }
      opts.on_progress(0, #opts.tracks + 1, "the whole mix", nil)
      world.waiting = function()
        local out = {}
        for _, index in ipairs(opts.tracks) do
          out[index] = sound(index == BASS, world.lufs[index])
        end
        local lufs = world.lufs[MASTER]
        if opts.with_devices then
          lufs = lufs - world.loss + gain()
        end
        out[MASTER] = sound(false, lufs)
        opts.on_done(out, nil)
      end
      return true, nil, 1, 1
    end,
  },
}
for name, module in pairs(stand_ins) do
  package.loaded[name] = module
end
rawset(_G, "renoise", {
  song = function()
    return {
      tracks = world.info.tracks,
      sequencer = { pattern_sequence = { 1 } },
      tool_data = world.tool_data,
    }
  end,
})

local session = require "src.session"
local S = session.state

---Let the renders finish, with every pass that follows from them.
---@param before fun()? Called before each run ends.
local function finish(before)
  local done = world.waiting
  while done do
    if before then
      before()
    end
    world.waiting = nil
    done()
    done = world.waiting
  end
end

---@return FlowState
local function state()
  return (session.flow())
end

---Listen, Apply and Check, on a song that was just loaded.
local function through_check()
  new_song()
  session.refresh "song"
  session.listen()
  finish()
  session.apply()
  session.check()
  finish()
end

-- The tests -------------------------------------------------------------------

do -- Check corrects the level, and hears each track once.
  through_check()
  local renders = world.renders
  t.eq(#renders, 3, "check: one Listen and two passes of Check")
  t.eq(#renders[2].tracks, 2, "check: the first pass hears every track")
  t.eq(#renders[3].tracks, 0, "check: the second pass hears only the whole mix")
  t.check(
    math.abs(assert(S.after)[MASTER].lufs + 14) < 0.01,
    "check: the correction brings the mix to the target"
  )
  t.check(S.after[BASS] ~= nil and S.after[HATS] ~= nil, "check: the tracks stay measured")
  t.check(S.comparisons[BASS] ~= nil, "check: and compared")
  t.eq(flow.stage(state()), "checked", "check: all steps are done")
  t.eq(#history, 1, "check: a correction is not an Apply of its own")
end

do -- Listen again, on the same song.
  through_check()
  local level = gain()
  session.listen()
  finish()
  t.check(not state().pending, "again: the same song needs no change")
  t.check(S.speech:find "nothing new to apply" ~= nil, "again: and Clippy says so")
  t.eq(S.mood, "happy", "again: with a happy face")
  world.lufs[MASTER] = world.lufs[MASTER] + 0.2
  session.listen()
  finish()
  t.check(not state().pending, "again: a small difference between two renders is no change")
  session.apply()
  t.check(math.abs(gain() - level) < 0.01, "again: Apply leaves the level alone")
  world.renders = {}
  session.check()
  finish()
  t.eq(#world.renders, 1, "again: Check has nothing to correct")
end

do -- Listen again, after the mix changed.
  through_check()
  world.lufs[MASTER], world.lufs[BASS] = -9, -15
  session.listen()
  finish()
  t.eq(S.level, nil, "changed: the old correction is gone")
  t.check(state().pending, "changed: the level has to change")
  t.check(S.speech:find "changes on Mst" ~= nil, "changed: and Clippy says where")
end

do -- The correction is in the song file.
  through_check()
  world.tool_data = session.notes()
  session.refresh "song"
  t.eq(S.measurements, nil, "reopened: the measurements are gone")
  session.listen()
  finish()
  t.check(not state().pending, "reopened: the same song needs no change")
  world.tool_data = nil
  session.refresh "song"
  t.eq(S.level, nil, "reopened: another song starts without a correction")
end

do -- The user changes a device between two passes.
  new_song()
  session.refresh "song"
  session.listen()
  finish()
  session.apply()
  world.on_apply = function()
    local devices = world.info.tracks[BASS].devices
    table.remove(devices, #devices)
  end
  session.check()
  finish()
  t.eq(#world.renders[3].tracks, 2, "touched: every track is heard again")
end

do -- A mix that the limiter cannot bring to the target.
  new_song()
  world.lufs[MASTER] = -40
  session.refresh "song"
  session.listen()
  finish()
  session.apply()
  session.check()
  finish()
  local correction = S.level and S.level.correction or 0
  t.check(S.speech:find "cannot get closer" ~= nil, "limit: Clippy says that it cannot do more")
  world.renders = {}
  session.check()
  finish()
  t.eq(#world.renders, 1, "limit: another Check does not try again")
  t.eq(S.level and S.level.correction or 0, correction, "limit: and the correction does not grow")
end

do -- A mix that never settles.
  new_song()
  world.loss = 0
  session.refresh "song"
  session.listen()
  finish()
  session.apply()
  world.renders = {}
  session.check()
  finish(function()
    world.loss = world.loss + 2
  end)
  t.eq(#world.renders, 1 + session.MAX_PASSES, "restless: Check stops after its last correction")
end

t.done()
