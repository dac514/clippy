--[[
  Rules for the master track that are NOT in the gist. Pure: no `renoise.*`.

  The gist has no loudness or limiter rules, so these are this tool's own:
  a loudness target, a peak ceiling, and a check for DC offset. They are kept
  apart from `src/rules/gist.lua` so that it stays a faithful copy of the gist.
]]

local M = {}

M.section = "Flat Top's master rules"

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
---@field reference boolean? true when the target comes from a reference track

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
    ceiling_db = ceiling,
    on = true,
    label = "Loudness",
    rule = M.section,
    reason = ("Bring the mix to the loudness target and keep peaks under %g dB."):format(ceiling),
    evidence = limiter_evidence,
  }
  return moves
end

return M
