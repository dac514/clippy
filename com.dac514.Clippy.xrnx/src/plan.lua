--[[
  The plan format and what can be asked of a plan. Pure: no `renoise.*`.

  A plan is plain data: for each track a role and a list of moves. The planner
  builds it, the dialog shows it, `src/devices.lua` turns it into devices and
  `src/apply.lua` puts those into the song. Anything that can produce this
  table (the rule engine today, another planner later) plugs in here.
]]

local biquad = require "src.dsp.biquad"
local measure = require "src.dsp.measure"

local M = {}

---@class SongDevice
---@field name string
---@field display_name string
---@field path string
---@field owned boolean Inserted by Clippy.
---@field active boolean
---@field values table<integer, number>? One of Clippy's devices: the value of each parameter.
---@field automated table<integer, boolean>? One of Clippy's devices: the parameters that are automated.

---@class SongTrack
---@field index integer
---@field name string
---@field type "sequencer"|"group"|"send"|"master"
---@field parent integer? Index of the group track that holds this track.
---@field depth integer Nesting depth, 0 for top level.
---@field instruments string[] Names of the instruments that the track plays.
---@field samples string[] Names of their samples.
---@field has_reverb boolean
---@field soloed boolean? The user soloed this track (src/solo.lua).
---@field fader_db number? Only the master: its fader, which comes after all devices.
---@field devices SongDevice[]

---@class SongInfo
---@field tracks SongTrack[]
---@field bpm number

---@class Move
---@field id string Unique inside its track.
---@field kind "fault"|"wish"|"complaint"|"book"|"match"|"yours"
---@field device "eq"|"filter"|"compressor"|"maximizer"|"gainer"|"dc"|"stereo"|"reverb"
---@field on boolean
---@field disabled string? When set, the move cannot be switched on. The text says why.
---@field wish boolean? True for a taste move. The dialog lists it under Wishes.
---@field hand boolean? The user set the values of this move in Renoise.
---@field proposal Move? With `hand`: what Clippy proposes. nil for a move that is the user's own.
---@field removed boolean? The user took this out in Renoise.
---@field yields boolean? Clippy leaves this out, because a change of the user's own does the same.
---@field raw table<integer, number>? With `hand`: the exact parameter values, by index.
---@field restore table<integer, number>? After a reset: parameter values that Apply puts back.
---@field problems string[]? Ids of the problems that the user picked and that asked for this move.
---@field label string
---@field rule string Where the rule comes from, for example "Kick drum / Mud".
---@field reason string The advice, as a sentence.
---@field evidence string? What the measurement showed.
---@field note string? A caveat, for example "Listen to confirm".
---@field shape string? eq: "bell", "low_shelf", "high_shelf"; filter: "highpass". "other" when the user turned the device into something else.
---@field freq number? Hz
---@field gain number? dB
---@field max_cut number? For a measured cut: the deepest it may get, at any strength.
---@field q number?
---@field octaves number? eq: the exact bandwidth, when it was read from the device. It wins over `q`.
---@field band integer? eq: the band that holds the move in the song.
---@field ratio number?
---@field attack_ms number?
---@field release_ms number?
---@field threshold_db number?
---@field makeup_db number?
---@field boost_db number?
---@field ceiling_db number?
---@field gain_db number?
---@field room number?
---@field wet_db number?

---@class TrackPlan
---@field track integer Track index.
---@field name string
---@field type string
---@field role string
---@field moves Move[]

---@class Plan
---@field tracks TrackPlan[]
---@field listened boolean True when the plan is based on measurements.
---@field notes string[] Things the planner wants to tell the user.

---Allowed range of every number in a move.
---@type table<string, number[]>
M.LIMITS = {
  freq = { 16, 20000 },
  gain = { -12, 12 },
  q = { 0.3, 12 },
  ratio = { 1, 20 },
  attack_ms = { 0.1, 200 },
  release_ms = { 5, 1000 },
  threshold_db = { -60, 0 },
  makeup_db = { 0, 12 },
  boost_db = { 0, 12 },
  ceiling_db = { -6, 0 },
  gain_db = { -24, 12 },
  room = { 0, 1 },
  wet_db = { -40, 0 },
}

local DEVICES = {
  eq = true,
  filter = true,
  compressor = true,
  maximizer = true,
  gainer = true,
  dc = true,
  stereo = true,
  reverb = true,
}

---Bring every number of a move into its allowed range. The user's own values
---have no range: they are in the song already.
---@param move Move
---@return boolean valid false when the move cannot be used at all
function M.clamp_move(move)
  if type(move) ~= "table" or not DEVICES[move.device] or type(move.id) ~= "string" then
    return false
  end
  for field, limits in pairs(M.LIMITS) do
    local value = move[field]
    if value ~= nil then
      if type(value) ~= "number" or value ~= value then
        return false
      end
      if not move.hand then
        move[field] = math.max(limits[1], math.min(limits[2], value))
      end
    end
  end
  if move.device == "eq" and not (move.freq and move.gain) then
    return false
  end
  if move.device == "filter" and not move.freq then
    return false
  end
  move.on = move.on == true and not move.disabled
  return true
end

---Clamp all moves of a plan and drop the ones that are not valid.
---@param plan Plan
---@return Plan
function M.clamp(plan)
  for _, track in ipairs(plan.tracks) do
    local kept = {}
    for _, move in ipairs(track.moves) do
      if M.clamp_move(move) then
        kept[#kept + 1] = move
      end
    end
    track.moves = kept
  end
  return plan
end

---The moves of a track that will be applied.
---@param track TrackPlan
---@return Move[]
function M.active(track)
  local out = {}
  for _, move in ipairs(track.moves) do
    if move.on and not move.disabled then
      out[#out + 1] = move
    end
  end
  return out
end

---The moves as Clippy proposes them, when the user changed some of them in
---Renoise. nil when there is no difference.
---@param track TrackPlan
---@return Move[]?
function M.proposal(track)
  local out, differs = {}, false
  for _, move in ipairs(track.moves) do
    if move.hand or move.removed then
      differs = true
      if move.proposal then
        out[#out + 1] = move.proposal
      elseif move.kind ~= "yours" then
        out[#out + 1] = move
      end
    elseif move.yields or (move.on and not move.disabled) then
      out[#out + 1] = move
    end
  end
  return differs and out or nil
end

---@param plan Plan
---@param index integer
---@return TrackPlan?
function M.find(plan, index)
  for _, track in ipairs(plan.tracks) do
    if track.track == index then
      return track
    end
  end
  return nil
end

---@param plan Plan
---@return integer moves, integer tracks
function M.count(plan)
  local moves, tracks = 0, 0
  for _, track in ipairs(plan.tracks) do
    local active = #M.active(track)
    moves = moves + active
    if active > 0 then
      tracks = tracks + 1
    end
  end
  return moves, tracks
end

---@param freq number
---@return string
function M.hz(freq)
  if freq >= 1000 then
    local k = freq / 1000
    if math.abs(k - math.floor(k + 0.5)) < 0.05 then
      return ("%d kHz"):format(math.floor(k + 0.5))
    end
    return ("%.1f kHz"):format(k)
  end
  return ("%d Hz"):format(math.floor(freq + 0.5))
end

---@param db number
---@return string "+3.0 dB" or "-3.0 dB"
function M.db(db)
  return ("%+.1f dB"):format(db)
end

---One line that describes what a move does.
---@param move Move
---@return string
function M.describe(move)
  if move.shape == "other" then
    return "Set by you"
  elseif move.device == "eq" then
    local verb = move.gain < 0 and "Cut" or "Boost"
    if move.shape == "high_shelf" then
      return ("%s above %s, %s"):format(verb, M.hz(move.freq), M.db(move.gain))
    elseif move.shape == "low_shelf" then
      return ("%s below %s, %s"):format(verb, M.hz(move.freq), M.db(move.gain))
    end
    return ("%s %s, %s, Q %.1f"):format(verb, M.hz(move.freq), M.db(move.gain), move.q or 1.4)
  elseif move.device == "filter" then
    return ("High-pass at %s"):format(M.hz(move.freq))
  elseif move.device == "compressor" then
    if move.threshold_db then
      return ("Compress %g:1 at %.0f dB"):format(move.ratio or 4, move.threshold_db)
    end
    return ("Compress %g:1"):format(move.ratio or 4)
  elseif move.device == "maximizer" then
    return ("Limit at %.1f dB, boost %.1f dB"):format(move.ceiling_db or 0, move.boost_db or 0)
  elseif move.device == "gainer" then
    return ("Gain %s"):format(M.db(move.gain_db or 0))
  elseif move.device == "dc" then
    return "Remove DC offset"
  elseif move.device == "stereo" then
    return "Make mono"
  elseif move.device == "reverb" then
    return ("Room reverb at %.0f dB"):format(move.wet_db or -18)
  end
  return move.label
end

---A dB amount without its sign: "6" or "5.3".
---@param db number
---@return string
local function amount(db)
  local text = ("%.1f"):format(math.abs(db))
  return (text:gsub("%.0$", ""))
end

---What a move does, in a few plain words. `describe` gives every number.
---@param move Move
---@return string
function M.brief(move)
  if move.shape == "other" then
    return "set by you"
  elseif move.device == "eq" then
    local verb = move.gain < 0 and "cut" or "boost"
    local where = M.hz(move.freq)
    if move.shape == "high_shelf" then
      where = "above " .. where
    elseif move.shape == "low_shelf" then
      where = "below " .. where
    end
    return ("%s %s by %s dB"):format(verb, where, amount(move.gain))
  elseif move.device == "filter" then
    return ("remove what is below %s"):format(M.hz(move.freq))
  elseif move.device == "compressor" then
    return ("compress %g:1"):format(move.ratio or 4)
  elseif move.device == "maximizer" then
    local ceiling = ("%.1f"):format(move.ceiling_db or 0)
    if (move.boost_db or 0) < 0.05 then
      return ("keep the peaks under %s dB"):format(ceiling)
    end
    return ("limit at %s dB, boost %s dB"):format(ceiling, amount(move.boost_db or 0))
  elseif move.device == "gainer" then
    local gain = move.gain_db or 0
    return ("%s the level by %s dB"):format(gain < 0 and "lower" or "raise", amount(gain))
  elseif move.device == "dc" then
    return "remove the DC offset"
  elseif move.device == "stereo" then
    return "make it mono"
  elseif move.device == "reverb" then
    return ("add a small room at %.0f dB"):format(move.wet_db or -18)
  end
  return move.label
end

---A text that is the same for two plans exactly when Apply would build the
---same devices from them. The dialog uses it to know whether the song is up
---to date with the plan.
---@param plan Plan
---@return string
function M.signature(plan)
  local parts = {}
  for _, track in ipairs(plan.tracks) do
    for _, move in ipairs(M.active(track)) do
      parts[#parts + 1] = ("%d %s %s %.2f %.2f %.2f %.2f %.2f"):format(
        track.track,
        move.id,
        move.device,
        move.freq or 0,
        move.gain or move.gain_db or move.boost_db or move.wet_db or 0,
        move.q or move.ratio or move.room or 0,
        move.ceiling_db or move.threshold_db or 0,
        (move.attack_ms or 0) + (move.release_ms or 0) + (move.makeup_db or 0)
      )
    end
  end
  return table.concat(parts, "|")
end

-- Before and after ------------------------------------------------------------

---@type { lo: number, hi: number }[]
M.COMPARE_RANGES = {
  { lo = 20, hi = 60 },
  { lo = 60, hi = 150 },
  { lo = 150, hi = 400 },
  { lo = 400, hi = 800 },
  { lo = 800, hi = 2000 },
  { lo = 2000, hi = 4000 },
  { lo = 4000, hi = 9000 },
  { lo = 9000, hi = 20000 },
}

---@class Comparison
---@field loudness number change in LUFS
---@field peak number change of the sample peak in dB
---@field peak_after number
---@field lufs_after number
---@field clipped_after integer
---@field bands { lo: number, hi: number, delta: number }[] ranges that changed by 0.5 dB or more
---@field moves { move: Move, planned: number, measured: number }[] At the frequency of each EQ bell: what all filters of the plan do there together, and what was measured.

---Compare two measurements of the same track, taken before and after Apply.
---@param before Measurement
---@param after Measurement
---@param track TrackPlan? When given, each EQ move is checked against its plan.
---@return Comparison
function M.compare(before, after, track)
  local result = {
    loudness = after.lufs - before.lufs,
    peak = after.peak_db - before.peak_db,
    peak_after = after.peak_db,
    lufs_after = after.lufs,
    clipped_after = after.clipped,
    bands = {},
    moves = {},
  }
  for _, range in ipairs(M.COMPARE_RANGES) do
    local a, b = measure.level(before, range.lo, range.hi), measure.level(after, range.lo, range.hi)
    if a > -90 or b > -90 then
      local delta = b - a
      if math.abs(delta) >= 0.5 then
        result.bands[#result.bands + 1] = { lo = range.lo, hi = range.hi, delta = delta }
      end
    end
  end
  if track then
    local sixth = 2 ^ (1 / 6)
    -- A high-pass or a neighbouring band also changes the level at a bell's
    -- frequency, so the plan is the sum of all filters there.
    local filters = {}
    for _, move in ipairs(M.active(track)) do
      if move.device == "eq" or move.device == "filter" then
        filters[#filters + 1] = move
      end
    end
    for _, move in ipairs(filters) do
      if move.device == "eq" and move.shape == "bell" then
        local lo, hi = move.freq / sixth, move.freq * sixth
        local a, b = measure.mean_db(before, lo, hi), measure.mean_db(after, lo, hi)
        if a and b and a > -100 then
          local planned = biquad.curve(filters, { move.freq })[1]
          result.moves[#result.moves + 1] = { move = move, planned = planned, measured = b - a }
        end
      end
    end
  end
  return result
end

---Sentences that report a comparison.
---@param c Comparison
---@return string[]
function M.comparison_lines(c)
  local lines = {}
  for _, entry in ipairs(c.moves) do
    lines[#lines + 1] = ("%s: planned %s, measured %s."):format(
      M.hz(entry.move.freq),
      M.db(entry.planned),
      M.db(entry.measured)
    )
  end
  for _, band in ipairs(c.bands) do
    lines[#lines + 1] = ("%s to %s: %s %.1f dB."):format(
      M.hz(band.lo),
      M.hz(band.hi),
      band.delta < 0 and "down" or "up",
      math.abs(band.delta)
    )
  end
  if math.abs(c.loudness) >= 0.3 and c.lufs_after > -100 then
    lines[#lines + 1] = ("Loudness: %s, now %.1f LUFS."):format(M.db(c.loudness), c.lufs_after)
  end
  if math.abs(c.peak) >= 0.3 then
    lines[#lines + 1] = ("Peak: %s, now %.1f dB."):format(M.db(c.peak), c.peak_after)
  end
  return lines
end

return M
