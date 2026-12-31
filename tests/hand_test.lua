--[[
  Tests for what the user does to Clippy's devices in Renoise (src/hand.lua),
  and for how the planner takes it into the plan. A small stand-in for the song
  is edited the way a user would do it, then `sync` has to find out.
]]

local t = require "tests.helper"
local fake = require "tests.fake"
local board = require "src.board"
local devices = require "src.devices"
local hand = require "src.hand"
local measure = require "src.dsp.measure"
local plan_lib = require "src.plan"
local planner = require "src.planner"

-- A song with a hi-hat, a kick and the master ----------------------------------

---@class FakeSession
---@field info SongInfo
---@field written Written
---@field edits HandEdits
---@field plan Plan
---@field opts PlannerOptions

---A spectrum with a clank at 2.5 kHz and rumble, so that hats get a high-pass
---and a cut.
local function spectrum()
  return measure.from_curve(function(freq)
    local level = -30 - 3 * math.log(freq / 100) / math.log(2)
    if freq >= 2400 and freq <= 2700 then
      level = level + 16
    end
    return level
  end)
end

---@return FakeSession
local function session()
  local info = {
    bpm = 120,
    tracks = {
      fake.track(1, "Hats"),
      fake.track(2, "Kick"),
      fake.track(3, "Mst", { type = "master" }),
    },
  }
  return {
    info = info,
    written = {},
    edits = {},
    opts = {
      roles = { "hats", "kick", "master" },
      measurements = { spectrum(), spectrum(), spectrum() },
      switches = {},
      complaints = {},
    },
    plan = { tracks = {}, listened = false, notes = {} },
  }
end

---@param s FakeSession
local function replan(s)
  s.opts.edits = s.edits
  s.plan = planner.build(s.info, s.opts)
  hand.place(s.plan, s.written)
end

---What src/apply.lua does to the song, on the stand-in.
---@param s FakeSession
local function apply(s)
  local now = {}
  for _, track_plan in ipairs(s.plan.tracks) do
    local old = {}
    for _, device in ipairs(s.info.tracks[track_plan.track].devices) do
      old[device.display_name] = device
    end
    local chain, records = {}, {}
    for _, spec in ipairs((devices.build(track_plan))) do
      local device = old[spec.name]
      if device then
        for _, param in ipairs(spec.params) do
          device.values[param.index] = param.value
        end
      else
        device = fake.applied(spec)
      end
      chain[#chain + 1] = device
      local record = {
        key = spec.key,
        asked = {},
        values = hand.copy(device.values),
        seen = hand.copy(device.values),
        moves = {},
        labels = {},
        edited = {},
        bands = {},
      }
      for i, move in ipairs(spec.moves) do
        record.moves[i] = move.id
        record.labels[move.id] = move.label
        record.edited[move.id] = move.hand
      end
      for band, moves in pairs(spec.bands or {}) do
        record.bands[band] = {}
        for i, move in ipairs(moves) do
          record.bands[band][i] = move.id
        end
      end
      records[spec.name] = record
    end
    for name, record in pairs(s.written[track_plan.track] or {}) do
      if record.gone and not records[name] then
        records[name] = record
      end
    end
    s.info.tracks[track_plan.track].devices = chain
    now[track_plan.track] = records
  end
  s.written = now
  hand.settle(s.edits)
end

---@param s FakeSession
---@return HandEvent[] events, boolean changed
local function sync(s)
  local events, changed = hand.sync(s.info, s.written, s.edits)
  replan(s)
  return events, changed
end

---@param s FakeSession
---@param track integer
---@param name string
---@return SongDevice?
local function device(s, track, name)
  for _, entry in ipairs(s.info.tracks[track].devices) do
    if entry.display_name == name then
      return entry
    end
  end
  return nil
end

---@param s FakeSession
---@param track integer
---@param name string
local function delete(s, track, name)
  local chain = s.info.tracks[track].devices
  for i, entry in ipairs(chain) do
    if entry.display_name == name then
      return table.remove(chain, i)
    end
  end
end

---@param s FakeSession
---@param track integer
---@param id string
---@return Move?
local function move(s, track, id)
  for _, entry in ipairs(assert(plan_lib.find(s.plan, track)).moves) do
    if entry.id == id then
      return entry
    end
  end
  return nil
end

---@param s FakeSession
---@return boolean
local function pending(s)
  return board.pending(board.rows(s.info, s.plan, nil, s.written))
end

---The band that holds a move.
---@param s FakeSession
---@param id string
---@return integer
local function band_of(s, id)
  for band, ids in pairs(s.written[1]["Clippy EQ"].bands) do
    if ids[1] == id then
      return band
    end
  end
  error("no band holds " .. id)
end

---@return FakeSession
local function applied()
  local s = session()
  replan(s)
  apply(s)
  replan(s)
  return s
end

local HP, EQ = "Clippy High-pass", "Clippy EQ"

do -- Nothing happened.
  local s = applied()
  t.check(device(s, 1, HP) ~= nil and device(s, 1, EQ) ~= nil, "start: the hats have both devices")
  local events, changed = sync(s)
  t.eq(#events, 0, "quiet: no event")
  t.check(not changed, "quiet: no change")
  t.check(next(s.edits) == nil, "quiet: no edit")
  t.check(not pending(s), "quiet: the song is up to date")
end

do -- The user changes a band that Clippy made.
  local s = applied()
  local proposal = assert(move(s, 1, "clang")).gain
  local n = band_of(s, "clang")
  local eq = assert(device(s, 1, EQ))
  eq.values[n], eq.values[10 + n] = -9, 2200
  local events = sync(s)
  t.eq(#events, 1, "edited band: one event")
  t.eq(events[1].kind, "changed", "edited band: the device was changed")
  local clang = assert(move(s, 1, "clang"))
  t.eq(clang.gain, -9, "edited band: the plan holds the user's gain")
  t.eq(clang.freq, 2200, "edited band: and frequency")
  t.check(clang.hand and clang.on, "edited band: the move is on and marked")
  t.eq(assert(clang.proposal).gain, proposal, "edited band: the proposal is not lost")
  t.check(not pending(s), "edited band: there is nothing to apply, it is in the song already")
  t.check(
    board.blocks(s.info.tracks[1], plan_lib.find(s.plan, 1))[2].hand,
    "edited band: the block"
  )
  t.eq(#(sync(s)), 0, "edited band: it is reported once")

  -- Strength does not scale what the user set.
  s.opts.boldness = 0.6
  replan(s)
  t.eq(assert(move(s, 1, "clang")).gain, -9, "edited band: strength leaves it alone")
  t.check(
    math.abs(assert(assert(move(s, 1, "clang")).proposal).gain - proposal * 0.6) < 0.01,
    "edited band: the proposal follows the strength"
  )
  s.opts.boldness = 1

  -- Another Apply keeps it, and it stays an edit.
  apply(s)
  sync(s)
  t.eq(assert(device(s, 1, EQ)).values[n], -9, "edited band: Apply keeps the value")
  t.check(assert(move(s, 1, "clang")).hand, "edited band: after Apply it is still the user's")

  -- A new change goes to a free band.
  s.opts.complaints = { { problem = "dull" } }
  replan(s)
  t.check(pending(s), "new problem: there is something to apply")
  apply(s)
  sync(s)
  t.eq(assert(device(s, 1, EQ)).values[n], -9, "new problem: the user's band did not move")
  t.eq(band_of(s, "clang"), n, "new problem: and it is still the same band")
  t.check(assert(move(s, 1, "brighter")).on, "new problem: the new change is in")
  t.check(not pending(s), "new problem: the song is up to date")

  -- Reset, then Apply.
  hand.reset(s.written, s.edits, 1, "clang")
  replan(s)
  t.check(not assert(move(s, 1, "clang")).hand, "reset: the move is Clippy's again")
  t.check(pending(s), "reset: the song still has to follow")
  t.eq(#(sync(s)), 0, "reset: the old value is not taken for a new edit")
  t.check(not assert(move(s, 1, "clang")).hand, "reset: also after another look")
  apply(s)
  sync(s)
  t.check(math.abs(eq.values[n] - proposal) < 0.01, "reset: Apply writes the proposal")
  t.check(next(s.edits) == nil, "reset: no edit is left")
end

do -- The user drags a band and then undoes that.
  local s = applied()
  local n = band_of(s, "clang")
  local eq = assert(device(s, 1, EQ))
  local before = eq.values[n]
  eq.values[n] = 5
  sync(s)
  eq.values[n] = before
  sync(s)
  t.check(next(s.edits) == nil, "undone drag: no edit is left")
end

do -- Automation moves a band by itself.
  local s = applied()
  local n = band_of(s, "clang")
  local eq = assert(device(s, 1, EQ))
  eq.automated, eq.values[n] = { [n] = true }, -2
  local events, changed = sync(s)
  t.check(#events == 0 and not changed, "automated band: it is not an edit")
  t.check(not pending(s), "automated band: and nothing is pending")
  eq.automated = nil
  sync(s)
  t.eq(
    assert(move(s, 1, "clang")).gain,
    -2,
    "automated band: without it, the value that is left counts"
  )
end

do -- Two devices on one track never share an id.
  local s = applied()
  s.written, s.edits = {}, {}
  sync(s)
  local ids = {}
  for id in pairs(s.edits[1]) do
    ids[#ids + 1] = id
  end
  t.eq(#ids, 2, "ids: one for each device")
  hand.reset(s.written, s.edits, 1, "yours_1")
  local eq = assert(device(s, 1, EQ))
  eq.values[8], eq.values[18] = 4, 5000
  sync(s)
  t.check(s.edits[1].yours_3 ~= nil, "ids: a new one is not one that was used before")
end

do -- The user makes Clippy's band flat.
  local s = applied()
  assert(device(s, 1, EQ)).values[band_of(s, "clang")] = 0
  sync(s)
  local clang = assert(move(s, 1, "clang"))
  t.check(not clang.on and clang.removed, "flat band: the move is off")
end

do -- Bands of the user's own.
  local s = applied()
  local eq = assert(device(s, 1, EQ))
  eq.values[7], eq.values[17], eq.values[27] = 13.5, 80, 0.7
  eq.values[5] = 0.01
  sync(s)
  local own = assert(move(s, 1, "yours_1"))
  t.eq(own.kind, "yours", "own band: it is the user's")
  t.eq(own.gain, 13.5, "own band: with a gain past Clippy's own limit")
  t.eq(own.freq, 80, "own band: and its frequency")
  t.eq(plan_lib.brief(own), "boost 80 Hz by 13.5 dB", "own band: it can be described")
  t.eq(move(s, 1, "yours_2"), nil, "own band: a flat band is nothing")
  t.check(not pending(s), "own band: it is in the song already")
  eq.values[4], eq.values[14] = 3, 7000
  sync(s)
  t.check(move(s, 1, "yours_2") ~= nil, "own band: a second one gets its own id")

  -- Unticking it takes it out at the next Apply, and a tick brings it back.
  s.opts.switches = { { yours_1 = false } }
  replan(s)
  t.check(not assert(move(s, 1, "yours_1")).on, "own band: it can be unticked")
  apply(s)
  sync(s)
  t.eq(eq.values[7], 0, "own band: then Apply makes it flat")
  t.eq(assert(move(s, 1, "yours_1")).gain, 13.5, "own band: its values are remembered")
  s.opts.switches = {}
  replan(s)
  apply(s)
  local found = false
  for band = 2, 9 do
    found = found or eq.values[band] == 13.5
  end
  t.check(found, "own band: a tick brings it back")

  hand.reset(s.written, s.edits, 1, "yours_1")
  replan(s)
  t.eq(move(s, 1, "yours_1"), nil, "own band: Reset takes it out of the plan")
end

do -- The user deletes a device.
  local s = applied()
  delete(s, 1, HP)
  local events = sync(s)
  t.eq(events[1] and events[1].kind, "removed", "deleted: it is noticed")
  local definition = assert(move(s, 1, "definition"))
  t.check(not definition.on and definition.removed, "deleted: its move is off")
  t.check(not pending(s), "deleted: nothing to apply")
  apply(s)
  sync(s)
  t.eq(device(s, 1, HP), nil, "deleted: Apply does not put it back")
  t.eq(#(sync(s)), 0, "deleted: it is reported once")
  hand.reset(s.written, s.edits, 1, "definition")
  replan(s)
  t.check(assert(move(s, 1, "definition")).on, "deleted: Reset switches the move on again")
  t.check(pending(s), "deleted: and Apply has something to do")
  apply(s)
  sync(s)
  t.check(device(s, 1, HP) ~= nil, "deleted: then it is back")
  t.check(next(s.edits) == nil, "deleted: without an edit")
end

do -- Deleted, then Ctrl+Z in Renoise.
  local s = applied()
  local gone = delete(s, 1, HP)
  sync(s)
  table.insert(s.info.tracks[1].devices, 1, gone)
  local events = sync(s)
  t.eq(events[1] and events[1].kind, "back", "undelete: it is noticed")
  t.check(assert(move(s, 1, "definition")).on, "undelete: the move is on again")
  t.check(not pending(s), "undelete: the song is up to date")
end

do -- A device that is not an EQ, with a parameter that the plan does not mention.
  local s = applied()
  local limiter = assert(device(s, 3, "Clippy Limiter"))
  local boost = limiter.values[1]
  limiter.values[1], limiter.values[4] = 2, 200
  sync(s)
  local loudness = assert(move(s, 3, "loudness"))
  t.check(loudness.hand, "limiter: the move is the user's")
  t.eq(loudness.boost_db, 2, "limiter: with the user's boost")
  t.check(not pending(s), "limiter: the song is up to date")
  s.opts.correction = 3
  replan(s)
  t.eq(assert(move(s, 3, "loudness")).boost_db, 2, "limiter: a loudness correction leaves it alone")
  s.opts.correction = nil
  hand.reset(s.written, s.edits, 3, "loudness")
  replan(s)
  t.check(pending(s), "limiter: Reset needs an Apply")
  apply(s)
  sync(s)
  t.check(math.abs(limiter.values[1] - boost) < 0.01, "limiter: Reset brings the boost back")
  t.eq(limiter.values[4], 80, "limiter: and the parameter that the plan does not mention")
  t.check(not pending(s) and next(s.edits) == nil, "limiter: and then all is settled")
end

do -- A high-pass that the user turns into a low-pass.
  local s = applied()
  local filter = assert(device(s, 1, HP))
  filter.values[1], filter.values[2] = 0, 0.9
  sync(s)
  local definition = assert(move(s, 1, "definition"))
  t.eq(definition.shape, "other", "low-pass: it is not a high-pass any more")
  t.eq(plan_lib.brief(definition), "set by you", "low-pass: the text does not lie about it")
  t.check(not pending(s), "low-pass: Apply leaves it alone")
end

do -- A rule that no longer asks for the change.
  local s = applied()
  assert(device(s, 1, EQ)).values[band_of(s, "clang")] = -9
  sync(s)
  s.opts.roles = { "synth", "kick", "master" }
  replan(s)
  local kept = assert(move(s, 1, "clang"), "orphan: the change is still there")
  t.eq(kept.kind, "yours", "orphan: it is the user's now")
  t.eq(kept.gain, -9, "orphan: with the user's value")
  t.check(kept.label ~= "Yours", "orphan: and it keeps its label")
end

do -- A song from an older version: devices without a record.
  local s = applied()
  s.written, s.edits = {}, {}
  sync(s)
  local own = {}
  for _, entry in ipairs(assert(plan_lib.find(s.plan, 1)).moves) do
    if entry.on then
      own[#own + 1] = entry
    end
  end
  t.eq(#own, 2, "no record: two changes are on")
  for _, entry in ipairs(own) do
    t.eq(entry.kind, "yours", "no record: and they count as the user's")
  end
  t.check(not assert(move(s, 1, "clang")).on, "no record: Clippy does not cut the same place twice")
  t.check(not pending(s), "no record: nothing is overwritten")
end

do -- Ctrl+Z of a whole Apply is not a deletion.
  local s = session()
  replan(s)
  local before = hand.copy(s.written)
  apply(s)
  replan(s)
  local chains = {}
  for i, track in ipairs(s.info.tracks) do
    chains[i], track.devices = track.devices, {}
  end
  t.check(hand.was_undone(s.info, s.written, before), "undo: every device is gone at once")
  for i, track in ipairs(s.info.tracks) do
    track.devices = chains[i]
  end
  t.check(not hand.was_undone(s.info, s.written, before), "undo: not when they are all there")
  delete(s, 1, HP)
  t.check(not hand.was_undone(s.info, s.written, before), "undo: one deletion is not an undo")

  -- The second Apply changes two devices, and Ctrl+Z brings the old values back.
  s = applied()
  local old = hand.copy(s.info)
  before = hand.copy(s.written)
  s.opts.complaints = { { problem = "dull" } } -- hats and master
  replan(s)
  apply(s)
  t.check(not hand.was_undone(s.info, s.written, before), "undo: the second Apply is in")
  s.info = old
  t.check(hand.was_undone(s.info, s.written, before), "undo: the second Apply was undone")
end

do -- A problem that shares a device with an edit, and two problems on one move.
  local s = session()
  s.opts.complaints = { { problem = "clangy_hats" }, { problem = "muddy" } }
  replan(s)
  local definition = assert(move(s, 1, "definition"))
  t.eq(table.concat(definition.problems, " "), "clangy_hats muddy", "problems: a move knows both")
  t.check(
    definition.note:find "Clangy hats" ~= nil and definition.note:find "Muddy" ~= nil,
    "problems: and says so"
  )
  t.eq(assert(move(s, 1, "clang")).problems[1], "clangy_hats", "problems: one problem, one id")
  local rows = board.rows(s.info, s.plan)
  t.eq(
    table.concat(rows[1].blocks[1].problems, " "),
    "clangy_hats muddy",
    "problems: the block carries them"
  )
  local touched = board.touched(rows, s.plan, "clangy_hats")
  t.eq(#touched, 1, "problems: one track was changed for the hats")
  t.eq(touched[1].name, "Hats", "problems: and it is the hats")
  t.eq(#board.touched(rows, s.plan, "harsh"), 0, "problems: a problem that was not picked")

  -- A problem that takes boosts out instead of adding something.
  s.opts.complaints = { { problem = "dull" }, { problem = "hissy" } }
  replan(s)
  rows = board.rows(s.info, s.plan)
  t.check(not assert(move(s, 1, "brighter")).on, "problems: hissy takes the boost out")
  t.eq(board.touched(rows, s.plan, "hissy")[1].name, "Hats", "problems: and we know where")
end

t.done()
