--[[
  The rule engine. Pure: no `renoise.*`.

  `build` takes what is known about the song (tracks, roles, measurements,
  the user's switches and complaints) and returns a plan.

  Faults are measured, wishes are picked:
  * A fault rule becomes a move that is ON when the measurement proves it.
  * A wish rule becomes a move that is OFF until the user switches it on.
  * A complaint switches on the rules that the rule book lists for that problem.

  Without measurements the plan holds only filters (on, as the rule book says) and
  cuts (off, to be confirmed by Listen), because the rule book says to boost only
  what is already in the sound.
]]

local rulebook = require "src.rules.mix"
local master = require "src.rules.master"
local measure = require "src.dsp.measure"
local match = require "src.dsp.match"
local plan_lib = require "src.plan"
local roles_lib = require "src.roles"

local M = {}

M.BOLDNESS = { gentle = 0.6, normal = 1.0, bold = 1.4 }

-- The deepest cut that a measurement may ask for, unless the rule sets `max_cut`.
local MAX_CUT_DB = 6
-- A narrow peak must stand this far above its surroundings to count as a resonance.
local RESONANCE_DB = 8
-- On pitched sounds the spectrum is smoothed before peaks are looked for, so a
-- peak is lower there and the bar is lower too.
local PITCHED_SMOOTH = 2
local PITCHED_PEAK_DB = 5
-- At most this many tracks may boost below 150 Hz ("do not boost the bass on too many tracks").
local LOW_BOOST_TRACKS = 2
local LOW_BOOST_BELOW_HZ = 150

---What the user said sounds wrong.
---@class Complaint
---@field problem string Problem id from `rulebook.problems`.
---@field roles string[]? Only tracks with one of these roles. nil means every track.
---@field track integer? Only this track (for problems with scope "track").
---@field color integer? The number of its colour in the dialog.

---@class PlannerOptions
---@field roles table<integer, string> Role of each track, by track index.
---@field measurements table<integer, Measurement>? From Listen. nil before it.
---@field boldness number? Scale for gains. Default 1.
---@field switches table<integer, table<string, boolean>>? The user's on/off choices per move id.
---@field complaints Complaint[]?
---@field edits HandEdits? What the user changed about Clippy's devices in Renoise.
---@field target_lufs number? Default: the first target of `src/rules/master.lua`.
---@field correction number? Loudness correction from the before and after check.
---@field overshoot number? How far the last checks found the peaks over the ceiling, in dB.
---@field reference Measurement? A reference track to match the master to.

local hz = plan_lib.hz

---@param value number
---@param lo number
---@param hi number
---@return number
local function clamp(value, lo, hi)
  return math.max(lo, math.min(hi, value))
end

---The range in which a rule looks, even when it names a single frequency.
---@param rule Rule
---@return number lo, number hi
local function span(rule)
  if rule.range then
    return rule.range[1], rule.range[2]
  end
  local third = 2 ^ (1 / 3)
  return rule.freq / third, rule.freq * third
end

---A move with the rule's default values and no measurement applied yet.
---@param rule Rule
---@param section string
---@return Move
local function base_move(rule, section)
  ---@type Move
  local move = {
    id = rule.id,
    kind = rule.kind,
    device = "eq",
    on = false,
    label = rule.label,
    rule = (rule.section or section) .. " / " .. rule.label,
    reason = rule.text,
    wish = rule.kind == "wish",
  }
  if rule.shape == "highpass" then
    move.device, move.shape, move.freq = "filter", "highpass", rule.freq
  elseif rule.shape == "compressor" then
    move.device = "compressor"
    move.ratio, move.attack_ms, move.release_ms = rule.ratio, rule.attack_ms, rule.release_ms
  elseif rule.shape == "reverb" then
    move.device, move.room, move.wet_db = "reverb", rule.room, rule.wet_db
  elseif rule.shape == "mono" then
    move.device = "stereo"
  else
    move.shape, move.freq, move.gain, move.q = rule.shape, rule.freq, rule.gain, rule.q
  end
  return move
end

---Set the values of a move that depend on the measurement (or on its absence).
---Returns false when a boost has nothing to boost.
---@param move Move
---@param rule Rule
---@param m Measurement?
---@param pitched boolean On a pitched sound the loudest region counts, not one note.
---@return boolean usable
local function fit_to_measurement(move, rule, m, pitched)
  local smooth = pitched and PITCHED_SMOOTH or 0
  if move.device == "compressor" then
    if not m or m.silent then
      move.disabled = "Listen first. The threshold depends on the level of the track."
      return false
    end
    -- About 4.5 dB of gain reduction on the loudest peaks.
    local reduction = 4.5
    local over = reduction / (1 - 1 / move.ratio)
    move.threshold_db = clamp(m.peak_db - over, -60, 0)
    move.makeup_db = reduction / 2
    move.evidence = ("Peaks reach %.1f dB."):format(m.peak_db)
    return true
  end
  if move.device ~= "eq" then
    return true
  end
  local lo, hi = span(rule)
  if move.gain > 0 then
    if not m or m.silent then
      move.disabled = "I have not listened yet. I boost only what is already in the sound."
      return false
    end
    if not measure.has_energy(m, lo, hi) then
      move.disabled = ("There is almost nothing around %s to boost."):format(hz(move.freq))
      return false
    end
    if rule.range and move.shape == "bell" then
      move.freq = measure.strongest(m, lo, hi, smooth) or move.freq
    end
    return true
  end
  -- A cut: aim at what stands out in the range. When nothing does, the
  -- rule's own frequency is the best starting point.
  if m and not m.silent and rule.range and move.shape == "bell" then
    local peak_freq, prominence = measure.peak(m, lo, hi, smooth)
    if peak_freq and prominence >= 3 then
      move.freq = peak_freq
    end
  end
  return true
end

---Decide whether a fault rule applies. Returns the move, or nil when the
---measurement shows no fault.
---
---`pitched` is true for everything but drums. On a pitched sound, a narrow
---line in the spectrum is usually a note that was played, not a resonance.
---So a rule about a broad excess never turns into a narrow cut there, and
---peak rules look at a smoothed spectrum.
---@param rule Rule
---@param section string
---@param m Measurement?
---@param pitched boolean
---@return Move?
local function evaluate_fault(rule, section, m, pitched)
  local move = base_move(rule, section)
  if not m then
    if rule.book then
      move.on, move.kind = true, "book"
      move.note = "A standard filter for this kind of track."
    else
      move.note = "Not measured yet. Listen to confirm."
    end
    return move
  end
  if m.silent then
    return nil
  end
  local detect = rule.detect
  if detect == "excess" or detect == "peak" then
    local lo, hi = span(rule)
    local peak_freq, prominence = measure.peak(m, lo, hi, pitched and PITCHED_SMOOTH or 0)
    local bump = (detect == "excess") and measure.bump(m, lo, hi) or -math.huge
    local narrow = (detect == "peak") and rule.threshold or RESONANCE_DB
    if pitched then
      narrow = (detect == "peak") and math.min(narrow, PITCHED_PEAK_DB) or math.huge
    end
    local deepest = rule.max_cut or MAX_CUT_DB
    move.max_cut = deepest
    if peak_freq and prominence >= narrow and prominence >= bump + 3 then
      move.freq = peak_freq
      move.gain = -clamp(prominence * (pitched and 0.6 or 0.4), math.min(2, deepest), deepest)
      move.q = math.max(rule.q or 1.4, pitched and 2 or 3)
      move.evidence = ("A peak at %s stands %.0f dB above its surroundings."):format(
        hz(peak_freq),
        prominence
      )
    elseif detect == "excess" and bump >= rule.threshold then
      move.freq = measure.strongest(m, lo, hi) or rule.freq
      move.gain = -clamp(bump * 0.75, math.min(1.5, deepest), deepest)
      move.evidence = ("%s to %s is %.1f dB above its neighbours."):format(hz(lo), hz(hi), bump)
    else
      return nil
    end
    move.on = true
    return move
  elseif detect == "low" then
    local below = measure.level(m, measure.FIRST_BAND_HZ, rule.freq * 0.9) - m.total_db
    if below < rule.threshold then
      return nil
    end
    move.on = true
    move.evidence = ("Sound below %s is only %.0f dB under the level of the track."):format(
      hz(rule.freq),
      -below
    )
    return move
  elseif detect == "stereo" then
    if m.corr_low >= rule.threshold then
      return nil
    end
    move.on = true
    move.evidence = ("Left and right agree only %.0f%% below 150 Hz."):format(
      math.max(0, m.corr_low) * 100
    )
    return move
  end
  return nil
end

---@param moves Move[]
---@param id string
---@return Move?
local function find_move(moves, id)
  for _, move in ipairs(moves) do
    if move.id == id then
      return move
    end
  end
  return nil
end

---Remember that a problem which the user picked is behind a move.
---@param move Move
---@param id string Problem id.
local function blame(move, id)
  move.problems = move.problems or {}
  for _, known in ipairs(move.problems) do
    if known == id then
      return
    end
  end
  move.problems[#move.problems + 1] = id
end

---Switch a rule on because the user complained. Adds the move when the
---measurement did not already produce it.
---@param track TrackPlan
---@param rule Rule
---@param section string
---@param m Measurement?
---@param problem Problem
---@return Move
local function force_rule(track, rule, section, m, problem)
  local move = find_move(track.moves, rule.id)
  if not move then
    move = base_move(rule, section)
    fit_to_measurement(move, rule, m, not roles_lib.is_drum(track.role))
    track.moves[#track.moves + 1] = move
  end
  move.kind = "complaint"
  blame(move, problem.id)
  local said = {}
  for i, id in ipairs(move.problems) do
    local known = rulebook.problem(id)
    said[i] = ('"%s"'):format(known and known.label or id)
  end
  move.note = ("You said %s."):format(table.concat(said, " and "))
  if not move.disabled then
    move.on = true
  end
  return move
end

-- The fields of a move that the user can change through a device.
local HAND_FIELDS = {
  "shape",
  "freq",
  "gain",
  "q",
  "octaves",
  "ratio",
  "attack_ms",
  "release_ms",
  "threshold_db",
  "makeup_db",
  "boost_db",
  "ceiling_db",
  "gain_db",
  "room",
  "wet_db",
}

---Put the user's own values into the plan of a track. A change that no rule
---asks for any more stays, as a move of the user's own.
---@param track TrackPlan
---@param edits table<string, HandEdit>
local function take_edits(track, edits)
  local ids = {}
  for id in pairs(edits) do
    ids[#ids + 1] = id
  end
  table.sort(ids)
  for _, id in ipairs(ids) do
    local edit = edits[id]
    local move = find_move(track.moves, id)
    if move and edit.restore then
      move.restore = edit.restore
    end
    if edit.fields then
      if move then
        local proposal = {}
        for key, value in pairs(move) do
          proposal[key] = value
        end
        move.proposal = proposal
        move.disabled = nil
      else
        ---@type Move
        move = {
          id = id,
          kind = "yours",
          device = edit.device,
          on = true,
          label = edit.label or "Yours",
          rule = "Your own setting",
          reason = "You set this in Renoise.",
        }
        track.moves[#track.moves + 1] = move
      end
      for _, field in ipairs(HAND_FIELDS) do
        if edit.fields[field] ~= nil then
          move[field] = edit.fields[field]
        end
      end
      move.hand, move.on, move.raw = true, true, edit.raw
    end
  end
end

---A change by the user's own hand does the job already, so an automatic change
---for the same place goes off. Otherwise the two would add up.
---@param track TrackPlan
---@param by_hand table<string, boolean> The moves that the user switched.
local function yield_to_hand(track, by_hand)
  for _, move in ipairs(track.moves) do
    if move.on and not move.hand and by_hand[move.id] == nil then
      for _, own in ipairs(track.moves) do
        local same_job = false
        if own.on and own.hand and own.device == move.device then
          if move.device ~= "eq" then
            same_job = true -- the device does one job, and the user set it
          elseif own.kind == "yours" and own.gain * move.gain > 0 then
            same_job = math.abs(math.log(own.freq / move.freq)) < math.log(2) / 3
          end
        end
        if same_job then
          move.on, move.yields = false, true
          move.note = "Your own change already does this."
          break
        end
      end
    end
  end
end

---True when a complaint applies to this track.
---@param complaint Complaint
---@param problem Problem
---@param track SongTrack
---@param role string
---@return boolean
local function in_scope(complaint, problem, track, role)
  if complaint.track then
    return complaint.track == track.index
  end
  if complaint.roles then
    for _, wanted in ipairs(complaint.roles) do
      if wanted == role then
        return true
      end
    end
    return false
  end
  return problem.scope == "mix"
end

---True when `track` is a member of the group `group_index`, at any depth.
---@param info SongInfo
---@param track SongTrack
---@param group_index integer
---@return boolean
function M.is_inside(info, track, group_index)
  local parent = track.parent
  while parent do
    if parent == group_index then
      return true
    end
    parent = info.tracks[parent] and info.tracks[parent].parent
  end
  return false
end

---Build a plan.
---@param info SongInfo
---@param opts PlannerOptions
---@return Plan
function M.build(info, opts)
  local measurements = opts.measurements
  local boldness = opts.boldness or 1
  local complaints = opts.complaints or {}
  ---@type Plan
  local plan = { tracks = {}, listened = measurements ~= nil, notes = {} }
  local by_index = {} ---@type table<integer, TrackPlan>

  -- 1. Each track on its own: faults and wishes of its role.
  for _, track in ipairs(info.tracks) do
    local role = opts.roles[track.index] or "other"
    local entry = rulebook.roles[role] or rulebook.roles.other
    local m = measurements and measurements[track.index]
    ---@type TrackPlan
    local track_plan =
      { track = track.index, name = track.name, type = track.type, role = role, moves = {} }
    for _, rule in ipairs(entry.rules) do
      if rule.kind == "fault" then
        local move = evaluate_fault(rule, entry.section, m, not roles_lib.is_drum(role))
        if move then
          track_plan.moves[#track_plan.moves + 1] = move
        end
      else
        local move = base_move(rule, entry.section)
        fit_to_measurement(move, rule, m, not roles_lib.is_drum(role))
        track_plan.moves[#track_plan.moves + 1] = move
      end
    end
    if role == "master" then
      local m_master = m
      local target = opts.target_lufs or master.targets[1].lufs
      if opts.reference and not opts.reference.silent then
        target = opts.reference.lufs
        if m_master and not m_master.silent then
          for _, move in ipairs(match.moves(m_master, opts.reference, 6 * boldness)) do
            track_plan.moves[#track_plan.moves + 1] = move
          end
        end
      end
      for _, move in
        ipairs(master.moves(m_master, {
          target_lufs = target,
          correction = opts.correction,
          fader_db = track.fader_db,
          overshoot = opts.overshoot,
          reference = opts.reference ~= nil,
        }))
      do
        track_plan.moves[#track_plan.moves + 1] = move
      end
    end
    plan.tracks[#plan.tracks + 1] = track_plan
    by_index[track.index] = track_plan
  end

  -- 2. Between tracks: an instrument that is as loud as the vocal in 1 to 5 kHz.
  -- Where the vocal is strongest in that range is where others make room.
  local vocal ---@type Measurement?
  local vocal_presence ---@type number?
  for _, track in ipairs(info.tracks) do
    local m = measurements and measurements[track.index]
    if opts.roles[track.index] == "vocal" and m and not m.silent then
      vocal = m
      vocal_presence = measure.strongest(m, 1000, 5000, PITCHED_SMOOTH)
      break
    end
  end
  if measurements then
    if vocal then
      local rule = rulebook.generic.vocal_room
      local vocal_level = measure.level(vocal, 1000, 5000)
      local competing =
        { guitar = true, acoustic = true, piano = true, synth = true, pad = true, strings = true }
      for _, track in ipairs(info.tracks) do
        local m = measurements[track.index]
        if competing[opts.roles[track.index]] and m and not m.silent then
          local level = measure.level(m, 1000, 5000)
          if level >= vocal_level - 3 then
            local move = base_move(rule, "Whole mix")
            move.kind, move.on = "fault", true
            move.freq = vocal_presence or move.freq
            move.evidence = ("In 1 to 5 kHz this track is at %.0f dB and the vocal is at %.0f dB."):format(
              level,
              vocal_level
            )
            local moves = by_index[track.index].moves
            moves[#moves + 1] = move
          end
        end
      end
    end
  end

  -- 3. Complaints.
  local low_boost_tracks = LOW_BOOST_TRACKS
  local no_hiss_boosts = false
  local special = {} ---@type table<string, string> The problem behind each rule about the whole plan.
  for _, complaint in ipairs(complaints) do
    local problem = rulebook.problem(complaint.problem)
    if problem then
      local touched = false
      if problem.special then
        special[problem.special] = problem.id
      end
      if problem.special == "fewer_low_boosts" then
        low_boost_tracks, touched = 1, true
      elseif problem.special == "no_hiss_boosts" then
        no_hiss_boosts, touched = true, true
      end
      if problem.scope == "track" and not complaint.track and not complaint.roles then
        plan.notes[#plan.notes + 1] = ('"%s" is about one track. Select the track first.'):format(
          problem.label
        )
        touched = true
      end
      for _, track in ipairs(info.tracks) do
        local track_plan = by_index[track.index]
        local role = track_plan.role
        if in_scope(complaint, problem, track, role) then
          local entry = rulebook.roles[role] or rulebook.roles.other
          local m = measurements and measurements[track.index]
          for _, id in ipairs((problem.remedies or {})[role] or {}) do
            local rule = rulebook.rule(role, id)
            if rule then
              force_rule(track_plan, rule, entry.section, m, problem)
              touched = true
            end
          end
          local skip = (problem.generic_except or {})[role]
          local audio_track = track.type == "sequencer" or track.type == "group"
          if problem.generic and not skip and audio_track then
            for _, id in ipairs(problem.generic) do
              local rule = rulebook.generic[id]
              local wanted = true
              if m and not m.silent and problem.scope == "mix" then
                -- With a measurement, a mix-wide cut goes only where there is something to cut.
                local lo, hi = span(rule)
                if rule.detect == "excess" then
                  wanted = measure.bump(m, lo, hi) >= 1.5
                else
                  wanted = measure.has_energy(m, lo, hi, 25)
                end
              elseif m and m.silent then
                wanted = false
              end
              if wanted then
                local move = force_rule(track_plan, rule, "Whole mix", m, problem)
                if id == "vocal_room" and vocal_presence then
                  move.freq = vocal_presence
                end
                touched = true
              end
            end
          end
        end
      end
      if not touched then
        plan.notes[#plan.notes + 1] = ('I have no "%s" rule for these tracks.'):format(
          problem.label
        )
      end
    end
  end

  -- 4. What the user changed in Renoise, then the user's switches.
  for index, edits in pairs(opts.edits or {}) do
    if by_index[index] then
      take_edits(by_index[index], edits)
    end
  end
  for index, switches in pairs(opts.switches or {}) do
    local track_plan = by_index[index]
    if track_plan then
      for id, on in pairs(switches) do
        local move = find_move(track_plan.moves, id)
        if move and not move.disabled then
          move.on = on
        end
      end
    end
  end

  for index, edits in pairs(opts.edits or {}) do
    if by_index[index] then
      for id, edit in pairs(edits) do
        local move = edit.off and find_move(by_index[index].moves, id)
        if move then
          move.on, move.removed = false, true
        end
      end
      yield_to_hand(by_index[index], (opts.switches or {})[index] or {})
    end
  end

  -- A group or the master hears the faults of its members. When a member
  -- already gets a cut, the same cut one level up would count twice. This
  -- comes after the user's switches: a member's cut that the user took out
  -- does not count, and a cut that the user switched by hand is left alone.
  for _, track in ipairs(info.tracks) do
    if track.type == "group" or track.type == "master" then
      local by_hand = (opts.switches or {})[track.index] or {}
      for _, move in ipairs(by_index[track.index].moves) do
        local automatic = (move.kind == "fault" or move.kind == "complaint")
          and by_hand[move.id] == nil
          and not move.hand
        if move.on and automatic and move.device == "eq" and move.gain < 0 then
          for _, other in ipairs(info.tracks) do
            local inside = other.index ~= track.index
              and (track.type == "master" or M.is_inside(info, other, track.index))
            if inside and move.on then
              for _, theirs in ipairs(by_index[other.index].moves) do
                local same_place = theirs.on
                  and theirs.device == "eq"
                  and theirs.gain < 0
                  and math.abs(math.log(theirs.freq / move.freq)) < math.log(2) / 3
                if same_place then
                  move.on = false
                  move.note = ("%s already gets this cut."):format(other.name)
                  break
                end
              end
            end
          end
        end
      end
    end
  end

  -- 5. Rules about the whole plan.
  if no_hiss_boosts then
    for _, track_plan in ipairs(plan.tracks) do
      for _, move in ipairs(track_plan.moves) do
        local hiss = move.device == "eq"
          and not move.hand
          and move.gain > 0
          and move.freq >= 8000
          and move.freq <= 12000
        if hiss then
          if move.on then
            blame(move, special.no_hiss_boosts)
          end
          move.on = false
          move.disabled = "Boosts in 8 to 12 kHz add hiss."
        end
      end
    end
  end
  -- Low boosts: kick and bass come first, then the other tracks in song order.
  local order = {}
  for _, track_plan in ipairs(plan.tracks) do
    order[#order + 1] = track_plan
  end
  local function priority(track_plan)
    if track_plan.role == "kick" then
      return 1
    elseif track_plan.role == "bass" then
      return 2
    end
    return 3
  end
  table.sort(order, function(a, b)
    local pa, pb = priority(a), priority(b)
    if pa ~= pb then
      return pa < pb
    end
    return a.track < b.track
  end)
  local boosted = 0
  for _, track_plan in ipairs(order) do
    local has_low_boost = false
    for _, move in ipairs(track_plan.moves) do
      local low_boost = move.device == "eq"
        and move.on
        and move.gain > 0
        and move.freq < LOW_BOOST_BELOW_HZ
      if low_boost and track_plan.role ~= "master" then
        if boosted >= low_boost_tracks and not move.hand then
          if special.fewer_low_boosts then
            blame(move, special.fewer_low_boosts)
          end
          move.on = false
          move.disabled =
            "Enough tracks boost the bass already. Low boosts on many tracks can cancel each other."
        else
          has_low_boost = true
        end
      end
    end
    if has_low_boost then
      boosted = boosted + 1
    end
  end

  -- 6. Boldness, then the limits.
  ---@param move Move
  local function scale(move)
    if move.device == "eq" and move.kind ~= "match" then
      move.gain = move.gain * boldness
      -- A measured cut has a limit, and Bold does not go past it.
      if move.max_cut and move.gain < -move.max_cut then
        move.gain = -move.max_cut
      end
    end
  end
  for _, track_plan in ipairs(plan.tracks) do
    for _, move in ipairs(track_plan.moves) do
      -- The user's own values stay as they are. Only the proposal behind them
      -- follows the strength.
      if not move.hand then
        scale(move)
      elseif move.proposal then
        scale(move.proposal)
        plan_lib.clamp_move(move.proposal)
      end
    end
  end
  return plan_lib.clamp(plan)
end

---@class Finding
---@field key string? The track index and the id of the move: "3 mud".
---@field track string
---@field label string
---@field text string

---Problems that the measurements show, as a short list for the mascot.
---@param plan Plan
---@return Finding[]
function M.findings(plan)
  local out = {}
  for _, track in ipairs(plan.tracks) do
    for _, move in ipairs(track.moves) do
      if move.on and (move.kind == "fault" or move.kind == "match") and move.evidence then
        out[#out + 1] = {
          key = track.track .. " " .. move.id,
          track = track.name,
          label = move.label,
          text = move.evidence,
        }
      end
    end
  end
  return out
end

---@param role string
---@return string
function M.role_label(role)
  local entry = rulebook.roles[role]
  return entry and entry.label or role
end

M.is_drum = roles_lib.is_drum

return M
