--[[
  Tests for the mascot: its shape in each mood, and what it says.
]]

local t = require "tests.helper"
local shape = require "src.mascot_shape"
local lines = require "src.lines"

-- Shape -----------------------------------------------------------------------

for _, mood in ipairs { "idle", "listening", "asking", "happy", "clipped", "sorry" } do
  local pose = shape.pose(mood, 1.0)
  t.eq(#pose.color, 3, mood .. ": has a colour")
  t.check(pose.level >= 0 and pose.level <= 1, mood .. ": the needle stays on the scale")
  t.check(math.abs(pose.bob) <= 3, mood .. ": the body stays inside the picture")
end

do
  t.eq(shape.pose("idle", 0.05).eyes, "closed", "idle: it blinks")
  t.eq(shape.pose("idle", 2.0).eyes, "open", "idle: and opens its eyes again")
  t.eq(shape.pose("idle", 2.0).mouth, "smile", "idle: a small smile")

  local listening = shape.pose("listening", 1.0)
  t.eq(listening.headphones, true, "listening: headphones on")
  t.eq(listening.eyes, "closed", "listening: eyes closed")
  t.check(
    shape.pose("listening", 0.1).level ~= shape.pose("listening", 0.4).level,
    "listening: the needle moves with the music"
  )

  t.eq(shape.pose("asking", 1.0).brow, "raised", "asking: one eyebrow up")

  local happy = shape.pose("happy", 0)
  t.eq(happy.eyes, "happy", "happy: smiling eyes")
  t.eq(happy.mouth, "grin", "happy: a grin")

  local clipped = shape.pose("clipped", 1.0)
  t.eq(clipped.level, 1, "clipped: the needle is at the end of the scale")
  t.eq(clipped.eyes, "wide", "clipped: wide eyes")
  t.check(clipped.shake ~= 0, "clipped: it shakes")
  t.check(clipped.color[1] > 200 and clipped.color[2] < 120, "clipped: it is red")

  local sorry = shape.pose("sorry", 1.0)
  t.eq(sorry.brow, "worried", "sorry: worried eyebrows")
  t.eq(sorry.mouth, "frown", "sorry: a frown")
  t.check(sorry.look_y < 0, "sorry: it looks down")
  t.check(sorry.level < 0.2, "sorry: the needle drops")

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
  t.check(text:find "listen to your song" ~= nil, "hello: offers to listen")
  t.check(text:lower():find "gist" == nil, "hello: names no outside source")

  mood, text =
    lines.plan { listened = false, clipped = 0, findings = {}, moves = 3, tracks = 3, notes = {} }
  t.check(text:find "have not listened" ~= nil, "plan: before Listen there is no plan")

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
  t.check(text:find "Shall I apply the plan%?$" ~= nil, "plan: the question comes last")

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
  t.check(text:find "Shall I apply it%?$" ~= nil, "plan: and asks to apply")

  mood, text =
    lines.plan { listened = true, clipped = 0, findings = {}, moves = 0, tracks = 0, notes = {} }
  t.eq(mood, "happy", "plan: no faults makes it happy")

  mood, text = lines.plan {
    listened = true,
    clipped = 0,
    findings = {},
    moves = 0,
    tracks = 0,
    unsure = { { name = "Track 08", role = "Bass" } },
    notes = { "A note." },
  }
  t.eq(mood, "asking", "plan: a weak role guess makes it ask")
  t.check(
    text:find 'not sure what Track 08 is. My guess is "Bass"' ~= nil,
    "plan: it names the guess"
  )
  t.check(text:find "A note%." ~= nil, "plan: planner notes are passed on")

  mood, text = lines.plan {
    listened = true,
    clipped = 0,
    findings = {},
    moves = 0,
    tracks = 0,
    unsure = { { name = "Track 07" }, { name = "Track 08", role = "Bass" }, { name = "Track 09" } },
    notes = {},
  }
  t.eq(mood, "asking", "plan: guesses make it ask")
  t.check(
    text:find "not sure what 3 tracks are" ~= nil,
    "plan: guesses and unknown tracks are counted"
  )
  t.check(text:find "general rules" ~= nil, "plan: they get the general rules")
  t.check(text:find "yellow question mark" ~= nil, "plan: and the plan marks each of them")
  t.check(text:find "Track 08" == nil, "plan: no single track is named")

  mood, text = lines.plan {
    listened = true,
    clipped = 0,
    findings = {},
    moves = 0,
    tracks = 0,
    unsure = { { name = "Track 07" } },
    notes = {},
  }
  t.eq(mood, "happy", "plan: an unknown track is not a question")
  t.check(text:find "could not tell what Track 07 is" ~= nil, "plan: one unknown track is named")

  -- Which part of the song was listened to.
  t.eq(lines.heard("song", 1, 62, 62), nil, "heard: the whole song needs no sentence")
  t.eq(lines.heard("busy", 1, 3, 3), nil, "heard: a short song that was heard whole needs none")
  t.eq(
    lines.heard("busy", 30, 39, 62),
    "I listened to the busiest part, positions 30 to 39 of 62.",
    "heard: the busiest part"
  )
  t.eq(
    lines.heard("pattern", 9, 9, 22),
    "I listened to one pattern, at position 9 of 22.",
    "heard: one pattern"
  )
  mood, text = lines.plan {
    listened = true,
    clipped = 0,
    findings = {},
    moves = 0,
    tracks = 0,
    heard = lines.heard("busy", 30, 39, 62),
    notes = {},
  }
  t.check(text:find "^I listened to the busiest part" ~= nil, "plan: it starts with what was heard")

  -- Clippy's devices are in the song, and Listen measured the mix without them.
  local function again(clipped, present)
    return lines.plan {
      listened = true,
      clipped = clipped,
      findings = {
        { track = "Kick", label = "Mud", text = "x" },
        { track = "Bass", label = "Mud", text = "x" },
        { track = "Mst", label = "Loudness", text = "y" },
      },
      moves = 3,
      tracks = 3,
      notes = {},
      present = present,
    }
  end
  mood, text = again(676, { faults = 3, limiter = true, checked = false, waiting = {} })
  t.eq(mood, "happy", "again: the clipping without my devices is no alarm")
  t.check(text:find "measured the song without my devices" ~= nil, "again: says what it heard")
  t.check(text:find "Without them, your master clips" ~= nil, "again: also about the clipping")
  t.check(text:find "all of them are in the song already" ~= nil, "again: the faults are not new")
  t.check(text:find "nothing new to apply" ~= nil, "again: and there is nothing to apply")
  t.check(text:find "Shall I check the result%?$" ~= nil, "again: the next step is Check")
  mood, text = again(0, { faults = 3, limiter = true, checked = true, waiting = {} })
  t.check(text:find "Shall I" == nil, "again: no question after Check")
  mood, text = again(0, { faults = 2, limiter = true, checked = false, waiting = { "Mst" } })
  t.eq(mood, "idle", "again: something is left to do")
  t.check(text:find "holds the changes for 2 of them" ~= nil, "again: what is done is counted")
  t.check(
    text:find "changes on Mst that are not in the song yet" ~= nil,
    "again: the rest is named"
  )
  t.check(text:find "Shall I apply them%?$" ~= nil, "again: with the question last")
  mood = again(676, { faults = 2, limiter = false, checked = false, waiting = { "Mst" } })
  t.eq(mood, "clipped", "again: without my limiter the master does clip")

  local function complaint(added, removed, tracks)
    return lines.complaint(
      "Muddy",
      "Cut around 300 Hz.",
      { added = added, removed = removed, tracks = tracks }
    )
  end
  mood, text = complaint(0, 0, {})
  t.eq(mood, "sorry", "complaint: nothing to add")
  mood, text = complaint(1, 0, { "Kick" })
  t.check(text:find "I added 1 change on Kick%." ~= nil, "complaint: one change is singular")
  mood, text = complaint(3, 0, { "Kick", "Bass", "Gtr" })
  t.check(text:find "3 changes on Kick, Bass and Gtr%." ~= nil, "complaint: the tracks are named")
  mood, text = complaint(6, 0, { "A", "B", "C", "D", "E", "F" })
  t.check(text:find "on A, B, C and 3 more%." ~= nil, "complaint: but not all of many")
  mood, text = complaint(0, 2, { "Kick", "Bass" })
  t.check(text:find "I took out 2 changes on Kick and Bass" ~= nil, "complaint: a boost went out")
  mood, text = complaint(0, 0, { "Kick" })
  t.check(text:find "does that already on Kick" ~= nil, "complaint: the plan had it")
  t.check(text:lower():find "gist" == nil, "complaint: names no outside source")

  mood, text = lines.checked {
    lufs = -14.0,
    peak = -1.0,
    clipped = 0,
    target = -14,
    limiter = "mine",
    lines = { "Kick, 323 Hz: planned -6.0 dB, measured -5.3 dB." },
    adjusting = false,
  }
  t.eq(mood, "happy", "checked: on target")
  t.check(
    text:find "on target" ~= nil and text:find "measured %-5.3 dB" ~= nil,
    "checked: reports the numbers"
  )
  mood, text = lines.checked {
    lufs = -9,
    peak = 0,
    over = 1,
    clipped = 12,
    target = -14,
    limiter = "off",
    lines = {},
    adjusting = false,
  }
  t.eq(mood, "clipped", "checked: the red face is for a master that clips")
  t.check(text:find "Tick it on the master" ~= nil, "checked: and it says what to do")
  local function too_high(limiter, adjusting)
    return lines.checked {
      lufs = -14,
      peak = -0.1,
      over = 0.9,
      clipped = 0,
      target = -14,
      limiter = limiter,
      lines = {},
      adjusting = adjusting,
    }
  end
  mood, text = too_high("mine", false)
  t.eq(mood, "idle", "checked: high peaks without clipping are no alarm")
  t.check(text:find "0.9 dB higher than I want" ~= nil, "checked: they are named")
  t.check(text:find "after my limiter" ~= nil, "checked: with the cause")
  t.check(text:find "on target" == nil, "checked: and it is not called on target")
  mood, text = too_high("yours", false)
  t.check(text:find "You set the limiter yourself" ~= nil, "checked: the user's limiter stays")
  mood, text = too_high("mine", true)
  t.eq(mood, "listening", "checked: high peaks are corrected in another pass")
  t.check(text:find "after my limiter" == nil, "checked: no advice while Clippy still works on it")
  mood = lines.checked {
    lufs = -17,
    peak = -3,
    clipped = 0,
    target = -14,
    limiter = "mine",
    lines = {},
    adjusting = true,
  }
  t.eq(mood, "listening", "checked: still adjusting")
  mood, text = lines.checked {
    lufs = -20,
    peak = -6,
    clipped = 0,
    target = -14,
    limiter = "mine",
    lines = {},
    adjusting = false,
    stuck = true,
  }
  t.check(text:find "cannot get closer" ~= nil, "checked: says when the limiter is at its limit")
  t.check(text:find "The target is %-14.0 LUFS" ~= nil, "checked: and still names the target")

  mood, text = lines.applied {
    inserted = 2,
    updated = 1,
    removed = 0,
    devices = 3,
    tracks = 2,
    dropped = 1,
    corrected = 0,
  }
  t.eq(mood, "happy", "applied: happy")
  t.check(
    text:find "3 devices of mine are on 2 tracks" ~= nil,
    "applied: counts devices and tracks"
  )
  t.check(text:find "1 change did not fit" ~= nil, "applied: reports dropped changes")
  t.check(text:find "Shall I check the result%?" ~= nil, "applied: offers the check")
  t.eq((lines.taken_back()), "sorry", "taken back: sorry")
  t.eq((lines.removed(0)), "asking", "removed: nothing to remove")
  mood, text = lines.removed(3)
  t.check(text:find "I removed 3 devices" ~= nil, "removed: counts the devices")
end

t.done()
