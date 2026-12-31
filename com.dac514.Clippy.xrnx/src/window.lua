--[[
  Picks the part of a song that Clippy listens to when it should not render
  everything: the busiest stretch of patterns. Pure: no `renoise.*`.

  The stretch is one run of positions in the pattern sequence, because every
  separate render makes Renoise stall. "Busy" means that many different tracks
  play in it. That gives each track a chance to be heard and shows the mix at
  its fullest, which is where mud, masking and clipping happen.
]]

local M = {}

---About how long the stretch is, in seconds.
M.SECONDS = 30
---The most positions that a stretch can have.
M.MAX_POSITIONS = 16

---The busiest stretch.
---@param playing table<integer, boolean>[] For each position: the tracks that play there.
---@param seconds number[] For each position: its length.
---@param want number? Wanted length in seconds. Default `M.SECONDS`.
---@param max integer? Most positions. Default `M.MAX_POSITIONS`.
---@return integer first, integer last Positions. 0, 0 for a song without positions.
function M.busiest(playing, seconds, want, max)
  want, max = want or M.SECONDS, max or M.MAX_POSITIONS
  local count = #playing
  if count == 0 then
    return 0, 0
  end
  local best_first, best_last, best_score, best_full = 1, 1, -1, false
  for first = 1, count do
    local last = first
    local length, tracks, density = 0, 0, 0
    local seen = {} ---@type table<integer, boolean>
    for position = first, math.min(count, first + max - 1) do
      last = position
      length = length + (seconds[position] or 0)
      for track, on in pairs(playing[position]) do
        if on then
          density = density + 1
          if not seen[track] then
            seen[track] = true
            tracks = tracks + 1
          end
        end
      end
      if length >= want then
        break
      end
    end
    -- A stretch that reaches the wanted length beats one that the end of the
    -- song cut short. Then the number of different tracks decides, then how
    -- many tracks play on average. The earliest stretch wins a tie.
    local full = length >= want or last - first + 1 >= max
    local score = tracks * 1000 + density / (last - first + 1)
    if (full and not best_full) or (full == best_full and score > best_score) then
      best_first, best_last, best_score, best_full = first, last, score, full
    end
  end
  if not best_full then
    return 1, count -- the whole song is shorter than a stretch
  end
  return best_first, best_last
end

return M
