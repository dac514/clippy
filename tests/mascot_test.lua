--[[
  Tests for the mascot: its shape in each mood, and what it says.
]]

local t = require "tests.helper"
local shape = require "src.mascot_shape"
local lines = require "src.lines"

---@param pose MascotPose
---@return number highest, number lowest
local function extent(pose)
  local highest, lowest = -math.huge, math.huge
  for _, y in ipairs(pose.ys) do
    highest, lowest = math.max(highest, y), math.min(lowest, y)
  end
  return highest, lowest
end

---@param pose MascotPose
---@param level number
---@return integer points at or above `level`
local function count_at_top(pose, level)
  local n = 0
  for _, y in ipairs(pose.ys) do
    if y >= level then
      n = n + 1
    end
  end
  return n
end

-- Shape -----------------------------------------------------------------------

for _, mood in ipairs { "idle", "listening", "asking", "happy", "clipped", "sorry" } do
  local pose = shape.pose(mood, 1.0)
  t.eq(#pose.xs, shape.POINTS, mood .. ": the wave has all its points")
  t.eq(#pose.ys, shape.POINTS, mood .. ": for both axes")
  local highest, lowest = extent(pose)
  t.check(highest <= 1.0001 and lowest >= -1.4, mood .. ": the wave stays inside the picture")
  t.check(pose.face_x > 0 and pose.face_x < 0.4, mood .. ": the face is near the front")
  t.eq(#pose.color, 3, mood .. ": has a colour")
end

do
  local idle = shape.pose("idle", 1.0)
  local highest, lowest = extent(idle)
  t.check(highest < 0.6, "idle: the top is cut flat")
  t.check(lowest < -0.95, "idle: the bottom is not")
  t.check(count_at_top(idle, highest - 0.001) >= 6, "idle: several points share the flat top")

  local happy = shape.pose("happy", 0)
  t.check(extent(happy) > 0.9, "happy: a full, smooth sine")
  t.eq(happy.eyes, "happy", "happy: smiling eyes")
  t.eq(happy.mouth, "smile", "happy: a smile")

  local clipped = shape.pose("clipped", 1.0)
  local top, bottom = extent(clipped)
  t.check(top > 0.99 and bottom < -0.99, "clipped: the wave fills the height")
  t.check(count_at_top(clipped, 0.99) >= shape.POINTS / 3, "clipped: it is nearly square")
  t.eq(clipped.eyes, "wide", "clipped: wide eyes")
  t.check(clipped.shake ~= 0, "clipped: it shakes")
  t.check(clipped.color[1] > 200 and clipped.color[2] < 120, "clipped: it is red")

  local sorry = shape.pose("sorry", 1.0)
  local last = sorry.ys[#sorry.ys]
  t.check(last < -0.2, "sorry: the tail droops")
  t.check(sorry.look_y < 0, "sorry: it looks down")

  t.eq(shape.pose("listening", 1.0).headphones, true, "listening: headphones on")
  t.eq(shape.pose("listening", 1.0).eyes, "closed", "listening: eyes closed")
  t.eq(shape.pose("asking", 1.0).brow, true, "asking: one eyebrow up")

  t.eq(shape.pose("idle", 0.05).eyes, "closed", "idle: it blinks")
  t.eq(shape.pose("idle", 2.0).eyes, "open", "idle: and opens its eyes again")
  local unknown = "nonsense" ---@type any
  t.eq(
    shape.pose(unknown, 1.0).color[1],
    shape.pose("idle", 1.0).color[1],
    "an unknown mood is idle"
  )
end

-- Lines -----------------------------------------------------------------------

do
  local mood, text = lines.hello()
  t.eq(mood, "idle", "hello: idle")
  t.check(text:find "Listen" ~= nil, "hello: points to Listen")

  mood, text = lines.plan {
    listened = true,
    clipped = 1705,
    findings = {
      { track = "Kick", label = "Mud", text = "x" },
      { track = "Mst", label = "Loudness", text = "y" },
    },
    moves = 4,
    tracks = 2,
    notes = {},
  }
  t.eq(mood, "clipped", "plan: a clipping master comes first")
  t.check(text:find "1705 samples hit" ~= nil, "plan: with the number of samples")

  mood, text = lines.plan {
    listened = true,
    clipped = 0,
    findings = { { track = "Kick", label = "Mud", text = "A peak at 323 Hz." } },
    moves = 1,
    tracks = 1,
    notes = {},
  }
  t.eq(mood, "idle", "plan: faults without clipping")
  t.check(text:find "It looks like Kick has a problem: mud" ~= nil, "plan: names the first fault")

  mood, text =
    lines.plan { listened = true, clipped = 0, findings = {}, moves = 0, tracks = 0, notes = {} }
  t.eq(mood, "happy", "plan: no faults makes it happy")

  mood, text = lines.plan {
    listened = true,
    clipped = 0,
    findings = {},
    moves = 0,
    tracks = 0,
    asking = { name = "Track 08", role = "Bass" },
    notes = { "A note." },
  }
  t.eq(mood, "asking", "plan: a weak role guess makes it ask")
  t.check(text:find "Is Track 08 a bass%?" ~= nil, "plan: it asks about the track")
  t.check(text:find "A note%." ~= nil, "plan: planner notes are passed on")

  mood, text =
    lines.plan { listened = false, clipped = 0, findings = {}, moves = 3, tracks = 3, notes = {} }
  t.check(text:find "3 moves are on" ~= nil, "plan: before Listen it counts the filters")

  mood = lines.complaint("Muddy", "Cut around 300 Hz.", 0)
  t.eq(mood, "sorry", "complaint: nothing to switch on")
  mood, text = lines.complaint("Muddy", "Cut around 300 Hz.", 1)
  t.check(text:find "1 move%." ~= nil, "complaint: one move is singular")

  mood, text = lines.checked {
    lufs = -14.0,
    peak = -1.0,
    clipped = 0,
    target = -14,
    ceiling = -1,
    lines = { "Kick, 323 Hz: planned -6.0 dB, measured -5.3 dB." },
    adjusting = false,
  }
  t.eq(mood, "happy", "checked: on target")
  t.check(
    text:find "on target" ~= nil and text:find "measured %-5.3 dB" ~= nil,
    "checked: reports the numbers"
  )
  mood = lines.checked {
    lufs = -9,
    peak = 0,
    clipped = 12,
    target = -14,
    ceiling = -1,
    lines = {},
    adjusting = false,
  }
  t.eq(mood, "clipped", "checked: over the ceiling")
  mood = lines.checked {
    lufs = -17,
    peak = -3,
    clipped = 0,
    target = -14,
    ceiling = -1,
    lines = {},
    adjusting = true,
  }
  t.eq(mood, "listening", "checked: still adjusting")

  mood, text =
    lines.applied { inserted = 2, updated = 1, removed = 0, tracks = 2, dropped = 1, corrected = 0 }
  t.eq(mood, "happy", "applied: happy")
  t.check(
    text:find "3 devices of mine are on 2 tracks" ~= nil,
    "applied: counts devices and tracks"
  )
  t.check(text:find "1 move did not fit" ~= nil, "applied: reports dropped moves")
  t.eq((lines.taken_back()), "sorry", "taken back: sorry")
  t.eq((lines.not_understood()), "sorry", "not understood: sorry")
end

t.done()
