--[[
  Clippy's rules for the master track. Pure: no `renoise.*`.

  A loudness target, a peak ceiling, and a check for DC offset. The mixing
  rules for the other tracks are in `src/rules/mix.lua`.
]]

local M = {}

M.section = "Clippy's master rules"

---@class LoudnessTarget
---@field id string
---@field label string
---@field lufs number

---@type LoudnessTarget[]
M.targets = {
  { id = "streaming", label = "Streaming, -14 LUFS", lufs = -14 },
  { id = "loud", label = "Loud, -9 LUFS", lufs = -9 },
  { id = "dynamic", label = "Dynamic, -18 LUFS", lufs = -18 },
}

M.CEILING_DB = -1
M.LOWEST_CEILING_DB = -6
-- What Check lets pass before it corrects: this tool's own readings.
M.LOUDNESS_SLACK_DB = 0.5
M.PEAK_SLACK_DB = 0.3
M.MAX_BOOST_DB = 12
M.MAX_TRIM_DB = -12
M.DC_LIMIT = 0.005

---@param id string?
---@return LoudnessTarget
function M.target(id)
  for _, target in ipairs(M.targets) do
    if target.id == id then
      return target
    end
  end
  return M.targets[1]
end

---@class MasterOptions
---@field target_lufs number
---@field ceiling_db number?
---@field correction number? dB added to the boost by the before and after check
---@field fader_db number? the master's own fader. Renoise applies it after all devices.
---@field overshoot number? dB that Check still found over the ceiling
---@field reference boolean? true when the target comes from a reference track

---Where the limiter must stop, so that the peaks end under the ceiling. A fader
---above 0 dB makes the sound louder again after the limiter, and so does
---a device of the user behind it. Only Check can measure the second one.
---@param ceiling number
---@param opts MasterOptions
---@return number ceiling_db
---@return string? why Set when it is lower than the ceiling.
local function limiter_stop(ceiling, opts)
  local fader = math.max(0, opts.fader_db or 0)
  local overshoot = math.max(0, opts.overshoot or 0)
  local why = {}
  if fader >= 0.05 then
    why[#why + 1] = ("your master fader adds %.1f dB after it"):format(fader)
  end
  if overshoot >= 0.05 then
    why[#why + 1] = ("Check found the peaks %.1f dB too high"):format(overshoot)
  end
  if #why == 0 then
    return ceiling
  end
  return math.max(M.LOWEST_CEILING_DB, ceiling - fader - overshoot),
    ("I set the limiter lower, because %s."):format(table.concat(why, " and "))
end

---What the next pass of Check has to correct on the master.
---@param m Measurement The master with Clippy's devices.
---@param target_lufs number
---@param may { level: boolean, limiter: boolean } What Clippy may change. The rest is the user's.
---@return number louder dB that are missing to the target, 0 when it is close enough.
---@return number over dB that the peaks are over the ceiling, 0 when they are not.
function M.miss(m, target_lufs, may)
  if m.silent then
    return 0, 0
  end
  local louder, over = target_lufs - m.lufs, m.peak_db - M.CEILING_DB
  return (may.level and math.abs(louder) > M.LOUDNESS_SLACK_DB) and louder or 0,
    (may.limiter and over > M.PEAK_SLACK_DB) and over or 0
end

---The master moves that come from a measurement of the whole mix.
---@param m Measurement? nil before Listen
---@param opts MasterOptions
---@return table[] moves
function M.moves(m, opts)
  local moves = {}
  local ceiling = opts.ceiling_db or M.CEILING_DB
  if not m then
    moves[#moves + 1] = {
      id = "loudness",
      kind = "fault",
      device = "maximizer",
      boost_db = 0,
      ceiling_db = ceiling,
      on = false,
      label = "Loudness",
      rule = M.section,
      reason = ("Bring the mix to the loudness target and keep peaks under %g dB."):format(ceiling),
      note = "Listen first. The loudness must be measured.",
      needs_listen = true,
    }
    return moves
  end

  if math.abs(m.dc) >= M.DC_LIMIT then
    moves[#moves + 1] = {
      id = "dc",
      kind = "fault",
      device = "dc",
      on = true,
      label = "DC offset",
      rule = M.section,
      reason = "Remove the DC offset. It wastes headroom.",
      evidence = ("The signal sits %.1f%% off centre."):format(m.dc * 100),
    }
  end

  if m.silent then
    return moves
  end

  local wanted = opts.target_lufs - m.lufs + (opts.correction or 0)
  local source = opts.reference and "The reference measures" or "The target is"
  local evidence = ("The mix measures %.1f LUFS. %s %.1f LUFS."):format(
    m.lufs,
    source,
    opts.target_lufs
  )
  local limiter_evidence = evidence
  if m.clipped > 0 then
    limiter_evidence = ("The master clips: %d samples are at full scale."):format(m.clipped)
  end
  local stop, why = limiter_stop(ceiling, opts)
  if why then
    limiter_evidence = why .. " " .. limiter_evidence
  end
  if wanted < -0.5 then
    moves[#moves + 1] = {
      id = "trim",
      kind = "fault",
      device = "gainer",
      gain_db = math.max(M.MAX_TRIM_DB, wanted),
      on = true,
      label = "Trim",
      rule = M.section,
      reason = "Lower the level before the limiter, because the mix is louder than the target.",
      evidence = evidence,
    }
  end
  moves[#moves + 1] = {
    id = "loudness",
    kind = "fault",
    device = "maximizer",
    boost_db = math.max(0, math.min(M.MAX_BOOST_DB, wanted)),
    ceiling_db = stop,
    on = true,
    label = "Loudness",
    rule = M.section,
    reason = ("Bring the mix to the loudness target and keep peaks under %g dB."):format(ceiling),
    evidence = limiter_evidence,
  }
  return moves
end

return M
