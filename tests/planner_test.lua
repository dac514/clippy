--[[
  Tests for the rule engine: role guesses, the planner, the
  plan helpers, the device adapters and reference matching. All of them are
  pure, so fixed measurements go in and the moves are checked.
]]

local t = require "tests.helper"
local fake = require "tests.fake"
local rulebook = require "src.rules.mix"
local master = require "src.rules.master"
local roles = require "src.roles"
local planner = require "src.planner"
local plan_lib = require "src.plan"
local devices = require "src.devices"
local measure = require "src.dsp.measure"
local match = require "src.dsp.match"
local biquad = require "src.dsp.biquad"

---@param got number
---@param want number
---@param tolerance number
---@param msg string
local function near(got, want, tolerance, msg)
  t.check(
    math.abs(got - want) <= tolerance,
    ("%s: got %.3f, want %.3f +/- %.3f"):format(msg, got, want, tolerance)
  )
end

---The move with this id, or nil.
---@param moves Move[]
---@param id string
---@return Move?
local function maybe(moves, id)
  for _, move in ipairs(moves) do
    if move.id == id then
      return move
    end
  end
  return nil
end

---The move with this id. A missing move is a failed check, and a stand-in is
---returned so that the checks after it can still run.
---@param moves Move[]
---@param id string
---@return Move
local function find(moves, id)
  local move = maybe(moves, id)
  if not move then
    t.check(false, "move " .. id .. " is missing")
    ---@type Move
    move =
      { id = id, kind = "fault", device = "eq", on = false, label = "", rule = "", reason = "" }
  end
  return move
end

---A move for tests, with the required fields filled in.
---@param fields table
---@return Move
local function mv(fields)
  local move = { kind = "fault", on = true, label = "Test", rule = "Test", reason = "Test" }
  for key, value in pairs(fields) do
    move[key] = value
  end
  return move
end

---The track plan of a track, which must exist.
---@param plan Plan
---@param index integer
---@return TrackPlan
local function tp(plan, index)
  return assert(plan_lib.find(plan, index), "no plan for track " .. index)
end

---@param index integer
---@param name string
---@param kind string?
---@param extra table?
---@return SongTrack
local function track(index, name, kind, extra)
  local out = {
    index = index,
    name = name,
    type = kind or "sequencer",
    depth = 0,
    instruments = {},
    samples = {},
    has_reverb = false,
    devices = {},
  }
  for key, value in pairs(extra or {}) do
    out[key] = value
  end
  return out
end

-- A smooth spectrum that falls 3 dB per octave, with optional humps.
---@param humps { [1]: number, [2]: number, [3]: number }[]? {lo, hi, dB}
---@param fields table?
---@return Measurement
local function spectrum(humps, fields)
  return measure.from_curve(function(freq)
    local level = -24 - 3 * math.log(freq / 100) / math.log(2)
    for _, hump in ipairs(humps or {}) do
      if freq >= hump[1] and freq <= hump[2] then
        level = level + hump[3]
      end
    end
    return level
  end, fields)
end

-- Role guesses ----------------------------------------------------------------

do
  t.eq(roles.from_name "Kick", "kick", "name: Kick")
  t.eq(roles.from_name "Bass Drum 2", "kick", "name: a bass drum is a kick, not a bass")
  t.eq(roles.from_name "sub bass", "bass", "name: sub bass")
  t.eq(roles.from_name "HiHat_closed02", "hats", "name: camel case and digits are split")
  t.eq(roles.from_name "lead vox take 3", "vocal", "name: vox wins over lead")
  t.eq(roles.from_name "saw bass", "bass", "name: bass wins over saw")
  t.eq(roles.from_name "mykickdrum", "kick", "name: glued words are found")
  t.eq(roles.from_name "Track 07", nil, "name: a default name gives nothing")
  t.eq(roles.from_name "", nil, "name: an empty name gives nothing")

  local info = {
    bpm = 120,
    tracks = {
      track(1, "Kick", nil, { parent = 3 }),
      track(2, "Track 02", nil, { parent = 3, instruments = { "closed hh" } }),
      track(3, "Group 01", "group"),
      track(4, "Track 04", nil, { samples = { "Piano C3" } }),
      track(5, "Track 05"),
      track(6, "Track 06"),
      track(7, "Mst", "master"),
      track(8, "S01", "send", { has_reverb = true }),
      track(9, "S02", "send"),
    },
  }
  local low = measure.from_curve(function(freq)
    return freq < 150 and -20 or -70
  end, { crest_db = 8 })
  local guesses = roles.guess_all(info, { [5] = low })
  t.eq(guesses[1].role, "kick", "guess: by track name")
  t.eq(guesses[1].confidence, 0.9, "guess: a track name is trusted most")
  t.eq(guesses[2].role, "hats", "guess: by instrument name")
  t.eq(guesses[3].role, "drums", "guess: a group of drums is a drum group")
  t.eq(guesses[4].role, "piano", "guess: by sample name")
  t.eq(guesses[5].role, "bass", "guess: by spectrum when no name helps")
  t.check(guesses[5].confidence < roles.ASK_BELOW, "guess: a spectrum guess must be confirmed")
  t.eq(guesses[6].role, "other", "guess: nothing to go on")
  t.eq(guesses[7].role, "master", "guess: master")
  t.eq(guesses[8].role, "reverb", "guess: a send with a reverb")
  t.eq(guesses[9].role, "send", "guess: a plain send")

  -- What Clippy asks about: only tracks that it heard and that nobody settled.
  local unsure = roles.unsure(info, guesses, {}, { [5] = low, [6] = low })
  t.eq(#unsure, 2, "unsure: the guess and the unknown track")
  t.eq(unsure[1].guess, "bass", "unsure: the first has a guess")
  t.eq(unsure[2].guess, nil, "unsure: the second has none")
  t.eq(
    #roles.unsure(info, guesses, { [6] = "other" }, { [5] = low, [6] = low }),
    1,
    "unsure: settled"
  )
  t.eq(
    #roles.unsure(info, guesses, {}, { [5] = low, [6] = measure.silence() }),
    1,
    "unsure: silent"
  )
  t.eq(#roles.unsure(info, guesses, {}, nil), 0, "unsure: nothing before Listen")

  -- A group of tracks without names: the spectrum only gives weak guesses,
  -- and weak guesses must not turn the group into a drum group.
  local unnamed = {
    bpm = 120,
    tracks = {
      track(1, "Track 01", nil, { parent = 3 }),
      track(2, "Track 02", nil, { parent = 3 }),
      track(3, "Group 01", "group"),
      track(4, "Mst", "master"),
    },
  }
  local thump = measure.from_curve(function(freq)
    return freq < 150 and -20 or -70
  end, { crest_db = 22 })
  local weak = roles.guess_all(unnamed, { thump, thump })
  t.check(roles.is_drum(weak[1].role), "guess: short low hits look like a drum")
  t.check(weak[1].confidence < roles.ASK_BELOW, "guess: but that is a weak guess")
  t.eq(weak[3].role, "bus", "guess: a group of weak guesses stays a plain group")
end

-- The planner -----------------------------------------------------------------

local info = {
  bpm = 120,
  tracks = {
    track(1, "Kick"),
    track(2, "Bass"),
    track(3, "Vox"),
    track(4, "Gtr"),
    track(5, "Snare"),
    track(6, "Mst", "master"),
    track(7, "Reverb", "send", { has_reverb = true }),
  },
}
local role_map = { "kick", "bass", "vocal", "guitar", "snare", "master", "reverb" }

do -- Before Listen: standard filters on, cuts off, boosts disabled.
  local plan = planner.build(info, { roles = role_map })
  t.check(not plan.listened, "no listen: the plan says so")
  local vocal = tp(plan, 3)
  local cleanup = find(vocal.moves, "cleanup")
  t.check(
    cleanup and cleanup.on and cleanup.kind == "book",
    "no listen: the vocal high-pass is on as a standard filter"
  )
  local mud = find(tp(plan, 1).moves, "mud")
  t.check(mud and not mud.on and mud.note ~= nil, "no listen: a cut waits for Listen")
  local fuller = find(tp(plan, 1).moves, "fuller")
  t.check(fuller and fuller.disabled ~= nil, "no listen: boosts are disabled")
  local lowcut = find(tp(plan, 7).moves, "lowcut")
  t.check(lowcut and lowcut.on, "no listen: the reverb send gets its low cut")
  local loudness = find(tp(plan, 6).moves, "loudness")
  t.check(loudness and not loudness.on, "no listen: loudness waits for Listen")
  for _, track_plan in ipairs(plan.tracks) do
    for _, move in ipairs(plan_lib.active(track_plan)) do
      t.check(
        move.device == "filter" or (move.gain or 0) <= 0,
        "no listen: only filters and cuts are active (" .. move.id .. ")"
      )
    end
  end
end

do -- After Listen: faults are found where they are, and only there.
  local measurements = {
    spectrum { { 200, 500, 6 } }, -- muddy kick
    spectrum(nil, { corr_low = 0.2 }), -- clean bass, but wide
    spectrum { { 16, 50, 30 } }, -- vocal with rumble
    spectrum(), -- clean guitar
    spectrum { { 16, 90, -50 } }, -- a snare with nothing below 90 Hz
    spectrum(nil, { lufs = -20 }),
  }
  local plan = planner.build(info, { roles = role_map, measurements = measurements })
  t.check(plan.listened, "listen: the plan says so")
  local kick = tp(plan, 1)
  local mud = find(kick.moves, "mud")
  t.check(mud and mud.on and mud.kind == "fault", "listen: the muddy kick gets a cut")
  t.check(mud.gain < -2 and mud.gain >= -6, "listen: the cut follows the size of the hump")
  t.check(mud.freq >= 200 and mud.freq <= 500, "listen: the cut is inside the range")
  t.check(mud.evidence ~= nil, "listen: the move says what was measured")
  t.eq(maybe(tp(plan, 2).moves, "mud"), nil, "listen: a clean bass gets no mud cut")
  local centre = find(tp(plan, 2).moves, "centre")
  t.check(centre and centre.on and centre.device == "stereo", "listen: a wide bass is centred")
  local cleanup = find(tp(plan, 3).moves, "cleanup")
  t.check(
    cleanup and cleanup.on and cleanup.freq == 60,
    "listen: vocal rumble gets the 60 Hz high-pass"
  )
  t.eq(maybe(tp(plan, 5).moves, "rumble"), nil, "listen: a snare without rumble gets no filter")
  local fuller = find(kick.moves, "fuller")
  t.check(fuller and not fuller.on and not fuller.disabled, "listen: a wish is offered, off")
  local loudness = find(tp(plan, 6).moves, "loudness")
  near(loudness.boost_db, 6, 0.01, "listen: the master is boosted to the target")
  near(loudness.ceiling_db, master.CEILING_DB, 0.01, "listen: with the peak ceiling")
  local moves, tracks = plan_lib.count(plan)
  t.check(moves >= 4 and tracks >= 4, "count: active moves and tracks")
end

do -- A wish on an empty band is refused.
  local dark = measure.from_curve(function(freq)
    return freq < 2000 and -20 or -115
  end)
  local plan = planner.build(info, { roles = role_map, measurements = { [1] = dark } })
  local attack = find(tp(plan, 1).moves, "attack")
  t.check(attack and attack.disabled ~= nil, "wish: nothing to boost means disabled")
  local switched = planner.build(info, {
    roles = role_map,
    measurements = { [1] = dark },
    switches = { [1] = { attack = true, fuller = true } },
  })
  local kick = tp(switched, 1)
  t.check(not find(kick.moves, "attack").on, "wish: a disabled wish cannot be switched on")
  t.check(find(kick.moves, "fuller").on, "wish: a possible wish can")
end

do -- Switches, boldness and the limit on low boosts.
  local measurements = { spectrum(), spectrum(), spectrum(), spectrum(), spectrum(), spectrum() }
  local switches = {
    [1] = { fuller = true },
    [2] = { body = true },
    [3] = { fuller = true },
    [5] = { fuller = true },
  }
  local plan =
    planner.build(info, { roles = role_map, measurements = measurements, switches = switches })
  t.check(find(tp(plan, 1).moves, "fuller").on, "low boosts: the kick keeps its boost")
  t.check(find(tp(plan, 2).moves, "body").on, "low boosts: the bass keeps its boost")
  local snare = find(tp(plan, 5).moves, "fuller")
  t.check(not snare.on and snare.disabled ~= nil, "low boosts: a third track is refused")
  local weak = planner.build(info, {
    roles = role_map,
    measurements = measurements,
    switches = switches,
    complaints = { { problem = "bass_weak" } },
  })
  t.check(
    not find(tp(weak, 2).moves, "body").on,
    "bass gets weaker: only one track may boost the lows"
  )

  local normal =
    planner.build(info, { roles = role_map, measurements = measurements, switches = switches })
  local bold = planner.build(info, {
    roles = role_map,
    measurements = measurements,
    switches = switches,
    boldness = planner.BOLDNESS.bold,
  })
  local a = find(tp(normal, 1).moves, "fuller").gain
  local b = find(tp(bold, 1).moves, "fuller").gain
  near(b / a, 1.4, 0.001, "boldness: scales the gains")
  local off = planner.build(info, {
    roles = role_map,
    measurements = { spectrum { { 200, 500, 6 } } },
    switches = { [1] = { mud = false } },
  })
  t.check(not find(tp(off, 1).moves, "mud").on, "switches: a fault can be switched off")
end

do -- Complaints.
  local measurements = { spectrum(), spectrum(), spectrum(), spectrum(), spectrum(), spectrum() }
  local plan = planner.build(info, {
    roles = role_map,
    measurements = measurements,
    complaints = { { problem = "muddy" } },
  })
  local mud = find(tp(plan, 1).moves, "mud")
  t.check(
    mud and mud.on and mud.kind == "complaint",
    "complaint: muddy cuts the kick, measured or not"
  )
  t.check(find(tp(plan, 2).moves, "mud").on, "complaint: and the bass")

  local scoped = planner.build(info, {
    roles = role_map,
    measurements = measurements,
    complaints = { { problem = "muddy", roles = { "bass" } } },
  })
  t.eq(maybe(tp(scoped, 1).moves, "mud"), nil, "complaint: a named instrument limits it")
  t.check(find(tp(scoped, 2).moves, "mud").on, "complaint: to that instrument")

  local hidden = planner.build(info, {
    roles = role_map,
    measurements = measurements,
    complaints = { { problem = "vocals_hidden" } },
  })
  local room = find(tp(hidden, 4).moves, "vocal_room")
  t.check(
    room and room.on and room.gain < 0,
    "complaint: buried vocals cut the guitar in 1 to 5 kHz"
  )
  t.eq(maybe(tp(hidden, 1).moves, "vocal_room"), nil, "complaint: but not the kick")
  t.check(find(tp(hidden, 3).moves, "clarity").on, "complaint: and lift the vocal a little")

  local buried = planner.build(info, { roles = role_map, complaints = { { problem = "buried" } } })
  t.check(#buried.notes > 0, "complaint: a track problem without a track asks for one")
  local one = planner.build(info, {
    roles = role_map,
    measurements = measurements,
    complaints = { { problem = "too_bright", track = 4 } },
  })
  t.check(find(tp(one, 4).moves, "duller").on, "complaint: a track problem acts on that track")
  t.eq(maybe(tp(one, 3).moves, "duller"), nil, "complaint: and on no other")

  local tiring = planner.build(info, {
    roles = role_map,
    measurements = measurements,
    complaints = { { problem = "tiring" } },
  })
  local notch = find(tp(tiring, 6).moves, "tiring")
  t.check(
    notch and notch.on and math.abs(notch.freq - 4500) < 600,
    "complaint: tiring notches the master near 4.5 kHz"
  )

  local hiss = planner.build(info, {
    roles = { "hats" },
    measurements = { spectrum() },
    switches = { [1] = { brighter = true } },
    complaints = { { problem = "hissy" } },
  })
  local brighter = find(tp(hiss, 1).moves, "brighter")
  t.check(
    not brighter.on and brighter.disabled ~= nil,
    "complaint: hissy refuses boosts in 8 to 12 kHz"
  )
end

do -- A guitar that is as loud as the vocal in 1 to 5 kHz.
  local loud = spectrum { { 1000, 5000, 4 } }
  local plan =
    planner.build(info, { roles = role_map, measurements = { [3] = spectrum(), [4] = loud } })
  local room = find(tp(plan, 4).moves, "vocal_room")
  t.check(room and room.on and room.kind == "fault", "masking: the guitar makes room for the vocal")
  local quiet = measure.from_curve(function(freq)
    return -60 - 3 * math.log(freq / 100) / math.log(2)
  end)
  local none =
    planner.build(info, { roles = role_map, measurements = { [3] = spectrum(), [4] = quiet } })
  t.eq(maybe(tp(none, 4).moves, "vocal_room"), nil, "masking: a quiet guitar is left alone")
end

do -- A narrow resonance is cut narrow, at its own frequency.
  local ringing = measure.from_curve(function(freq)
    local level = -30
    if math.abs(freq - 322) < 10 then
      level = -14
    end
    return level
  end)
  local plan = planner.build(info, { roles = role_map, measurements = { ringing } })
  local mud = find(tp(plan, 1).moves, "mud")
  t.check(mud and mud.on, "resonance: found")
  near(mud.freq, 322, 12, "resonance: the cut sits on the peak")
  t.check(mud.q >= 3, "resonance: the cut is narrow")
end

do -- On a pitched sound, a single narrow line is a played note, not a fault.
  local note = measure.from_curve(function(freq)
    return (math.abs(freq - 431) < 12) and -10 or -30
  end)
  local plan = planner.build(info, { roles = role_map, measurements = { [4] = note } })
  t.eq(maybe(tp(plan, 4).moves, "mud"), nil, "pitched: one loud note in the mud range is not mud")

  -- A resonance is wider than one note: it still shows after smoothing.
  local formant = measure.from_curve(function(freq)
    local distance = math.abs(math.log(freq / 3000) / math.log(2))
    return -30 + 14 * math.exp(-(distance / 0.16) ^ 2)
  end)
  local harsh = planner.build(info, { roles = role_map, measurements = { [3] = formant } })
  local cut = find(tp(harsh, 3).moves, "harsh")
  t.check(cut.on and cut.gain < 0, "pitched: a wide peak at 3 kHz on a vocal is harshness")
  near(cut.freq, 3000, 300, "pitched: the cut sits on it")
  local line = measure.from_curve(function(freq)
    return (math.abs(freq - 3044) < 60) and -16 or -30
  end)
  local none = planner.build(info, { roles = role_map, measurements = { [3] = line } })
  t.eq(
    maybe(tp(none, 3).moves, "harsh"),
    nil,
    "pitched: a single harmonic at 3 kHz is not harshness"
  )
end

do -- A group does not repeat the cut that a member already gets.
  local grouped = {
    bpm = 120,
    tracks = {
      track(1, "Kick", nil, { parent = 2, depth = 1 }),
      track(2, "Drums", "group"),
      track(3, "Mst", "master"),
    },
  }
  local ringing = measure.from_curve(function(freq)
    return (math.abs(freq - 322) < 10) and -14 or -30
  end)
  local plan = planner.build(grouped, {
    roles = { "kick", "drums", "master" },
    measurements = { ringing, ringing, spectrum() },
  })
  t.check(find(tp(plan, 1).moves, "mud").on, "group: the kick gets its cut")
  local repeated = find(tp(plan, 2).moves, "mud")
  t.check(not repeated.on and repeated.note ~= nil, "group: the drum group does not cut again")

  -- The user takes the kick's cut out: now the group must make the cut.
  local unticked = planner.build(grouped, {
    roles = { "kick", "drums", "master" },
    measurements = { ringing, ringing, spectrum() },
    switches = { [1] = { mud = false } },
  })
  t.check(not find(tp(unticked, 1).moves, "mud").on, "group: the user took the kick's cut out")
  t.check(find(tp(unticked, 2).moves, "mud").on, "group: so the group makes the cut")

  -- The user switches the group's cut on by hand: it stays, beside the kick's.
  local by_hand = planner.build(grouped, {
    roles = { "kick", "drums", "master" },
    measurements = { ringing, ringing, spectrum() },
    switches = { [2] = { mud = true } },
  })
  t.check(find(tp(by_hand, 1).moves, "mud").on, "group: the kick keeps its cut")
  t.check(find(tp(by_hand, 2).moves, "mud").on, "group: a cut that the user switched on stays")
  t.check(planner.is_inside(grouped, grouped.tracks[1], 2), "is_inside: a member")
  t.check(not planner.is_inside(grouped, grouped.tracks[3], 2), "is_inside: not a member")
end

do -- A group of layers of one instrument can take that instrument's rules.
  local layered = {
    bpm = 120,
    tracks = {
      track(1, "Vox take 1", nil, { parent = 3, depth = 1 }),
      track(2, "Vox take 2", nil, { parent = 3, depth = 1 }),
      track(3, "Vocals", "group"),
      track(4, "Mst", "master"),
    },
  }
  local as_group = planner.build(layered, { roles = { "vocal", "vocal", "bus", "master" } })
  t.check(
    maybe(tp(as_group, 3).moves, "cleanup") == nil,
    "group role: a plain group has no vocal rules"
  )
  local as_vocal = planner.build(layered, { roles = { "vocal", "vocal", "vocal", "master" } })
  local cleanup = find(tp(as_vocal, 3).moves, "cleanup")
  t.check(
    cleanup.on and cleanup.device == "filter",
    "group role: a vocal group gets the vocal high-pass"
  )
  t.eq(tp(as_vocal, 3).role, "vocal", "group role: the plan keeps the role")
  t.eq(tp(as_vocal, 3).type, "group", "group role: and the track is still a group")
end

do -- A complaint does not make a group repeat a member's cut either.
  local grouped = {
    bpm = 120,
    tracks = {
      track(1, "Kick", nil, { parent = 2, depth = 1 }),
      track(2, "Drums", "group"),
      track(3, "Mst", "master"),
    },
  }
  local plan = planner.build(grouped, {
    roles = { "kick", "drums", "master" },
    measurements = { spectrum(), spectrum(), spectrum() },
    complaints = { { problem = "muddy" } },
  })
  t.check(find(tp(plan, 1).moves, "mud").on, "complaint and group: the kick is cut")
  t.check(not find(tp(plan, 2).moves, "mud").on, "complaint and group: the group is not cut again")
  near(
    find(tp(plan, 1).moves, "mud").freq,
    300,
    1,
    "cut: with nothing standing out, the rule's own frequency is used"
  )
  local again = planner.build(grouped, {
    roles = { "kick", "drums", "master" },
    measurements = { spectrum(), spectrum(), spectrum() },
    complaints = { { problem = "muddy" } },
    switches = { [2] = { mud = true } },
  })
  t.check(
    find(tp(again, 2).moves, "mud").on,
    "complaint and group: the user can still switch it on"
  )
end

do -- Others make room where the vocal is strongest, not where they are.
  local vocal = measure.from_curve(function(freq)
    local distance = math.abs(math.log(freq / 2400) / math.log(2))
    return -30 + 10 * math.exp(-(distance / 0.4) ^ 2)
  end)
  local guitar = measure.from_curve(function(freq)
    local distance = math.abs(math.log(freq / 1200) / math.log(2))
    return -30 + 10 * math.exp(-(distance / 0.4) ^ 2)
  end)
  local plan = planner.build(info, {
    roles = role_map,
    measurements = { [3] = vocal, [4] = guitar },
    complaints = { { problem = "vocals_hidden" } },
  })
  near(
    find(tp(plan, 4).moves, "vocal_room").freq,
    2400,
    250,
    "vocal room: the cut sits on the vocal's presence"
  )
end

-- Master rules ----------------------------------------------------------------

do
  local quiet = spectrum(nil, { lufs = -30 })
  local moves = master.moves(quiet, { target_lufs = -14 })
  near(find(moves, "loudness").boost_db, master.MAX_BOOST_DB, 0.01, "master: the boost has a limit")
  local loud = spectrum(nil, { lufs = -8, clipped = 120, dc = 0.02 })
  moves = master.moves(loud, { target_lufs = -14 })
  near(find(moves, "trim").gain_db, -6, 0.01, "master: a mix that is too loud is trimmed")
  near(find(moves, "loudness").boost_db, 0, 0.01, "master: and not boosted")
  t.check(find(moves, "loudness").evidence:find "clips" ~= nil, "master: clipping is reported")
  t.check(maybe(moves, "dc") ~= nil, "master: DC offset is removed")
  moves = master.moves(spectrum(nil, { lufs = -20 }), { target_lufs = -14, correction = 1.5 })
  near(find(moves, "loudness").boost_db, 7.5, 0.01, "master: the check can correct the boost")

  -- The master fader comes after the limiter.
  local plain = spectrum(nil, { lufs = -16 })
  local function limiter(opts)
    opts.target_lufs = -14
    return find(master.moves(plain, opts), "loudness")
  end
  near(limiter({}).ceiling_db, -1, 0.001, "fader: at 0 dB the limiter stops at the ceiling")
  local lower = limiter { fader_db = 0.931 }
  near(lower.ceiling_db, -1.931, 0.001, "fader: above 0 dB the limiter stops lower")
  t.check(lower.evidence:find "fader adds 0.9 dB" ~= nil, "fader: and the plan says why")
  near(limiter({ fader_db = -4 }).ceiling_db, -1, 0.001, "fader: below 0 dB nothing changes")
  lower = limiter { fader_db = 0.5, overshoot = 1.2 }
  near(lower.ceiling_db, -2.7, 0.001, "fader: what Check found comes on top")
  t.check(lower.evidence:find "1.2 dB too high" ~= nil, "fader: and is named")
  near(limiter({ overshoot = 40 }).ceiling_db, -6, 0.001, "fader: the limiter has a lowest stop")
  local info = { bpm = 120, tracks = { track(1, "Mst", "master") } }
  info.tracks[1].fader_db = 2
  local built = planner.build(info, { roles = { "master" }, measurements = { plain } })
  near(find(tp(built, 1).moves, "loudness").ceiling_db, -3, 0.001, "fader: the planner reads it")

  -- What Check corrects.
  local all = { level = true, limiter = true }
  local function miss(lufs, peak, may)
    local louder, over =
      master.miss(spectrum(nil, { lufs = lufs, peak_db = peak }), -14, may or all)
    return ("%.1f %.1f"):format(louder, over)
  end
  t.eq(miss(-14.3, -0.9), "0.0 0.0", "check: close enough is left alone")
  t.eq(miss(-14.0, -0.1), "0.0 0.9", "check: peaks over the ceiling are corrected")
  t.eq(miss(-16.0, -3.0), "2.0 0.0", "check: so is the loudness")
  t.eq(miss(-10.0, 0), "-4.0 1.0", "check: and both at once")
  t.eq(miss(-10, 0, { level = false, limiter = false }), "0.0 0.0", "check: not what the user set")
  t.eq(miss(-10, 0, { level = false, limiter = true }), "0.0 1.0", "check: each on its own")
  local silent = spectrum(nil, { lufs = -120, silent = true })
  t.eq((master.miss(silent, -14, all)), 0, "check: silence has no level to correct")

  -- What Check found stays for as long as the mix is the same.
  local function mix(lufs, bass)
    return {
      spectrum(nil, { lufs = bass }),
      measure.silence(),
      spectrum(nil, { lufs = lufs }),
    }
  end
  local level = master.correct(nil, 2, 0.4, -14, mix(-12.6, -20), 3)
  level = master.correct(level, 0.5, 0, -14, mix(-12.6, -20), 3)
  near(level.correction, 2.5, 0.001, "level: the passes add up")
  near(level.overshoot, 0.4, 0.001, "level: for the peaks too")
  local kept = assert(master.keep(level, -14, mix(-12.6, -20), 3))
  near(kept.correction, 2.5, 0.001, "level: it stays for the same mix")
  near(kept.overshoot, 0.4, 0.001, "level: with what it knows about the peaks")
  kept = assert(master.keep(level, -14, mix(-12.4, -20.1), 3))
  near(-14 + 12.4 + kept.correction, 1.1, 0.001, "level: a small difference moves no device")
  t.eq(master.keep(level, -14, mix(-11.6, -20), 3), nil, "level: another mix needs another one")
  t.eq(master.keep(level, -14, mix(-12.6, -18), 3), nil, "level: so does another track level")
  t.eq(master.keep(level, -9, mix(-12.6, -20), 3), nil, "level: and another target")
  t.eq(master.keep(nil, -14, mix(-12.6, -20), 3), nil, "level: there may be none")
  local more, fewer = mix(-12.6, -20), mix(-12.6, -20)
  more[2] = spectrum(nil, { lufs = -30 })
  t.eq(master.keep(level, -14, more, 3), nil, "level: a track that makes a sound now")
  fewer[1] = measure.silence()
  t.eq(master.keep(level, -14, fewer, 3), nil, "level: a track that is silent now")
  level = master.correct(nil, 40, 40, -14, mix(-12.6, -20), 3)
  near(-14 + 12.6 + level.correction, master.MAX_BOOST_DB, 0.001, "level: no more than the boost")
  near(level.overshoot, 5, 0.001, "level: no lower than the lowest limiter")
  level = { correction = -900, overshoot = -900, target = -14, heard = { [1] = -20, [3] = -12.6 } }
  kept = assert(master.keep(level, -14, mix(-12.6, -20), 3))
  near(-14 + 12.6 + kept.correction, master.MAX_TRIM_DB, 0.001, "level: odd notes are cut to size")
  near(kept.overshoot, 0, 0.001, "level: and so is what they say about the peaks")
  moves = master.moves(spectrum(nil, { lufs = -12.6 }), { target_lufs = -14, correction = 2.5 })
  t.check(
    find(moves, "loudness").evidence:find "Check found the mix 2.5 dB too quiet" ~= nil,
    "level: the plan says why it boosts a loud mix"
  )

  t.eq(master.target("loud").lufs, -9, "master: targets by id")
  t.eq(master.target("nonsense").lufs, -14, "master: an unknown target is the default")
end

-- Plan helpers ----------------------------------------------------------------

do
  t.eq(plan_lib.hz(300), "300 Hz", "hz: below 1 kHz")
  t.eq(plan_lib.hz(4500), "4.5 kHz", "hz: kHz with a decimal")
  t.eq(plan_lib.hz(5000), "5 kHz", "hz: whole kHz")
  t.eq(
    plan_lib.describe(
      mv { id = "x", device = "eq", shape = "bell", freq = 300, gain = -3, q = 1.4 }
    ),
    "Cut 300 Hz, -3.0 dB, Q 1.4",
    "describe: a bell"
  )
  local move = mv { id = "x", device = "eq", shape = "bell", freq = 5, gain = 40, q = 99 }
  t.check(plan_lib.clamp_move(move), "clamp: a valid move stays")
  t.eq(move.freq, 16, "clamp: frequency")
  t.eq(move.gain, 12, "clamp: gain")
  t.eq(move.q, 12, "clamp: Q")
  t.check(
    not plan_lib.clamp_move(mv { id = "x", device = "laser" }),
    "clamp: an unknown device is refused"
  )
  t.check(
    not plan_lib.clamp_move(mv { id = "x", device = "eq", freq = 0 / 0, gain = 1 }),
    "clamp: a number that is not a number is refused"
  )
  local disabled = mv { id = "x", device = "filter", freq = 60, disabled = "no" }
  plan_lib.clamp_move(disabled)
  t.check(not disabled.on, "clamp: a disabled move is never on")

  local before = spectrum { { 250, 400, 6 } }
  local after = spectrum(nil, { lufs = before.lufs - 1 })
  local track_plan = {
    track = 1,
    name = "Kick",
    type = "sequencer",
    role = "kick",
    moves = {
      { id = "mud", device = "eq", shape = "bell", freq = 315, gain = -6, q = 1.4, on = true },
    },
  }
  local c = plan_lib.compare(before, after, track_plan)
  near(c.moves[1].measured, -6, 0.5, "compare: the cut is measured at its frequency")
  t.check(#c.bands >= 1 and c.bands[1].delta < 0, "compare: the range went down")
  near(c.loudness, -1, 0.01, "compare: loudness change")
  t.check(#plan_lib.comparison_lines(c) >= 2, "compare: the report has lines")
  near(c.moves[1].planned, -6, 0.1, "compare: a single cut plans its own gain")

  -- A high-pass above the cut also lowers the level there. The plan at that
  -- frequency is what both filters do together.
  track_plan.moves[2] =
    { id = "rumble", device = "filter", shape = "highpass", freq = 600, on = true }
  c = plan_lib.compare(before, after, track_plan)
  local together = biquad.curve(track_plan.moves, { 315 })[1]
  near(c.moves[1].planned, together, 0.01, "compare: the plan includes the high-pass")
  t.check(c.moves[1].planned < -12, "compare: which is far more than the cut alone")
  t.eq(#c.moves, 1, "compare: only the bell is reported")
end

-- Device adapters -------------------------------------------------------------

do
  local track_plan = {
    track = 1,
    name = "Vox",
    type = "sequencer",
    role = "vocal",
    moves = {
      mv { id = "a", device = "eq", shape = "bell", freq = 3000, gain = -3, q = 4, on = true },
      mv { id = "b", device = "eq", shape = "bell", freq = 300, gain = -2, q = 1.4, on = true },
      mv { id = "c", device = "eq", shape = "high_shelf", freq = 6000, gain = 2, on = true },
      mv { id = "d", device = "filter", shape = "highpass", freq = 60, on = true },
      mv { id = "e", device = "eq", shape = "bell", freq = 900, gain = 2, q = 1.4, on = false },
      mv {
        id = "f",
        device = "compressor",
        ratio = 4,
        attack_ms = 30,
        release_ms = 150,
        threshold_db = -18,
        on = true,
      },
    },
  }
  local specs, dropped = devices.build(track_plan)
  t.eq(#specs, 3, "devices: one filter, one EQ, one compressor")
  t.eq(#dropped, 0, "devices: nothing dropped")
  t.eq(specs[1].key, "hp", "devices: the high-pass comes first")
  t.eq(specs[2].key, "eq", "devices: then the EQ")
  t.eq(specs[3].key, "comp", "devices: then the compressor")
  t.check(devices.is_owned(specs[2].name), "devices: names carry the mark")
  t.check(not devices.is_owned "EQ 10", "devices: other names do not")

  local function param(spec, index)
    for _, p in ipairs(spec.params) do
      if p.index == index then
        return p
      end
    end
    return nil
  end
  local eq = specs[2]
  near(param(eq, 2).value, -2, 1e-9, "eq: the lowest bell is band 2")
  near(param(eq, 12).value, 300, 1e-9, "eq: with its frequency")
  near(param(eq, 22).value, biquad.q_to_octaves(1.4), 1e-9, "eq: and its bandwidth in octaves")
  near(param(eq, 3).value, -3, 1e-9, "eq: the next bell is band 3")
  near(param(eq, 4).value, 0, 1e-9, "eq: unused bands are set flat")
  near(param(eq, 10).value, 2, 1e-9, "eq: the high shelf is band 10")
  near(param(eq, 20).value, 6000, 1e-9, "eq: with its frequency")
  near(param(eq, 1).value, 0, 1e-9, "eq: no low shelf means band 1 is flat")
  near(param(specs[1], 1).value, 3, 1e-9, "filter: type is high-pass")
  near(param(specs[1], 2).display, 60, 1e-9, "filter: the cutoff is checked against the display")
  near(param(specs[1], 3).value, 0.125, 1e-9, "filter: the resonance that measures flat")
  near(devices.filter_cutoff(20), 0, 1e-9, "filter: 20 Hz is the bottom of the curve")
  near(devices.filter_cutoff(20000), 1, 1e-9, "filter: 20 kHz is the top")
  near(devices.filter_cutoff(1840), 0.5, 0.01, "filter: the curve matches the dump at its middle")
  near(param(specs[3], 2).value, 0.75 / 0.95, 1e-9, "compressor: 4:1 on the ratio curve")
  near(param(specs[3], 3).value, 0.1729, 0.001, "compressor: 30 ms on the attack curve")

  local many = { track = 1, name = "M", type = "master", role = "master", moves = {} }
  for i = 1, 10 do
    many.moves[i] = mv {
      id = "m" .. i,
      device = "eq",
      shape = "bell",
      freq = 100 * i,
      gain = i,
      q = 1,
      on = true,
    }
  end
  local _, extra = devices.build(many)
  t.eq(#extra, 2, "eq: the two weakest of ten bells are dropped")
  t.eq(extra[1].id == "m1" or extra[2].id == "m1", true, "eq: the weakest is among them")

  t.eq(devices.parse_display "0.46 kHz", 460, "display: kHz")
  t.eq(devices.parse_display "-12.04 dB", -12.04, "display: dB")
  t.eq(devices.parse_display "1.311 :1", 1.311, "display: ratio")
  t.eq(devices.parse_display "-INF dB", -math.huge, "display: minus infinity")
  t.eq(devices.parse_display "Mono", nil, "display: text has no number")
  t.check(devices.display_matches(61, 60), "display: close enough")
  t.check(not devices.display_matches(80, 60), "display: too far")
end

-- Reference matching ----------------------------------------------------------

do
  local flat = measure.from_curve(function()
    return -30
  end)
  local tilted = measure.from_curve(function(freq)
    return -30 + 1 * math.log(freq / 1000) / math.log(2)
  end)
  local freqs, difference, usable = match.difference(tilted, flat)
  local bands = match.fit(freqs, difference, usable, 6)
  t.check(#bands >= 2 and #bands <= #match.LAYOUT, "match: a tilt needs a few bands")
  -- After the fit, what is left must be much smaller than what there was.
  local moves = match.moves(tilted, flat, 6)
  local curve = biquad.curve(moves, freqs)
  local before, after, count = 0, 0, 0
  for i = 1, #freqs do
    if freqs[i] >= 100 and freqs[i] <= 8000 then
      before = before + math.abs(difference[i])
      after = after + math.abs(difference[i] - curve[i])
      count = count + 1
    end
  end
  t.check(
    after / count < 1.5,
    ("match: the fit comes within 1.5 dB on average (%.2f)"):format(after / count)
  )
  t.check(after < before / 2, "match: and removes most of the difference")
  t.eq(#match.moves(flat, flat, 6), 0, "match: equal tone needs no moves")
  local louder = measure.from_curve(function()
    return -20
  end)
  t.eq(#match.moves(flat, louder, 6), 0, "match: a level difference alone needs no moves")

  local plan = planner.build(
    { bpm = 120, tracks = { track(1, "Mst", "master") } },
    { roles = { "master" }, measurements = { tilted }, reference = louder }
  )
  local master_plan = tp(plan, 1)
  t.check(
    maybe(master_plan.moves, "match1") ~= nil,
    "match: the planner adds the moves to the master"
  )
  local loudness = find(master_plan.moves, "loudness")
  t.check(
    loudness.evidence:find "reference" ~= nil,
    "match: the loudness target comes from the reference"
  )
end

-- Reading a device back -------------------------------------------------------

do
  ---@param move Move
  ---@return DeviceSpec spec, table<integer, number> values
  local function built(move)
    local specs = devices.build {
      track = 1,
      name = "T",
      type = "sequencer",
      role = "other",
      moves = { move },
    }
    t.eq(#specs, 1, "read: one move gives one device")
    return specs[1], assert(fake.applied(specs[1]).values)
  end
  local cases = {
    mv { id = "a", device = "filter", shape = "highpass", freq = 80 },
    mv {
      id = "b",
      device = "compressor",
      ratio = 4,
      attack_ms = 30,
      release_ms = 150,
      threshold_db = -18,
      makeup_db = 2.25,
    },
    mv { id = "c", device = "reverb", room = 0.15, wet_db = -18 },
    mv { id = "d", device = "gainer", gain_db = -4 },
    mv { id = "e", device = "maximizer", boost_db = 3.2, ceiling_db = -1 },
    mv { id = "f", device = "stereo" },
    mv { id = "g", device = "dc" },
  }
  for _, move in ipairs(cases) do
    local spec, values = built(move)
    t.eq(devices.MOVE_DEVICE[spec.key], move.device, "read: the key names the kind of move")
    t.eq(devices.key_of(spec.name), spec.key, "read: the name gives the key")
    local fields = devices.read(spec.key, values)
    for field, value in pairs(fields) do
      if type(value) == "number" then
        near(value, move[field], 0.01, "read: " .. move.device .. " " .. field)
      else
        t.eq(value, move[field], "read: " .. move.device .. " " .. field)
      end
    end
  end
  local spec, values = built(cases[1])
  values[1] = 0
  t.eq(devices.read(spec.key, values).shape, "other", "read: a high-pass that became a low-pass")

  local bell = mv { id = "h", device = "eq", shape = "bell", freq = 323, gain = -6, q = 3 }
  _, values = built(bell)
  local band = devices.read_band(values, 2)
  t.eq(band.shape, "bell", "read: a bell")
  near(band.freq, 323, 0.01, "read: its frequency")
  near(band.gain, -6, 0.01, "read: its gain")
  near(band.q, 3, 0.01, "read: its Q")
  t.eq(devices.read_band(values, 1).shape, "low_shelf", "read: band 1 is a low shelf")
  t.eq(devices.read_band(values, 10).shape, "high_shelf", "read: band 10 is a high shelf")
end

do -- Bands stay where they are.
  local function gains(moves)
    local spec = devices.build({
      track = 1,
      name = "T",
      type = "sequencer",
      role = "other",
      moves = moves,
    })[1]
    local out = {}
    for _, param in ipairs(spec.params) do
      if param.index <= 10 then
        out[#out + 1] = ("%g"):format(param.value)
      end
    end
    return table.concat(out, " ")
  end
  local function bell(freq, gain, band)
    return mv {
      id = "b" .. freq,
      device = "eq",
      shape = "bell",
      freq = freq,
      gain = gain,
      q = 1,
      band = band,
    }
  end
  t.eq(
    gains { bell(900, 3), bell(200, -2) },
    "0 -2 3 0 0 0 0 0 0 0",
    "bands: in order of frequency"
  )
  t.eq(
    gains { bell(900, 3, 2), bell(200, -2) },
    "0 3 -2 0 0 0 0 0 0 0",
    "bands: a move in the song keeps its band"
  )
  t.eq(
    gains { bell(900, 3, 4), bell(200, -2, 4), bell(100, 1) },
    "0 1 3 -2 0 0 0 0 0 0",
    "bands: a band holds one move, and the other takes a free one"
  )
end

do -- Which devices are Clippy's.
  t.check(devices.is_owned "Clippy EQ", "owned: a name that Clippy gives")
  t.check(not devices.is_owned "Clippy EQ (2)", "owned: a copy is the user's")
  t.check(not devices.is_owned "Clippy", "owned: the mark alone is not enough")
  local owned = devices.owned_in { "EQ 10", "Clippy EQ", "Clippy EQ", "Clippy Trim" }
  t.check(not owned[1] and owned[2] and owned[4], "owned: Clippy's devices in a chain")
  t.check(not owned[3], "owned: the second device with the same name is a copy")
end

t.done()
