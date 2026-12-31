--[[
  Tests for the choice of the busiest stretch of a song.
]]

local t = require "tests.helper"
local window = require "src.window"

---Positions for tests. Each entry is a text with the numbers of the tracks
---that play: "1 2 5".
---@param list string[]
---@return table<integer, boolean>[]
local function positions(list)
  local out = {}
  for i, text in ipairs(list) do
    local set = {}
    for number in text:gmatch "%d+" do
      set[tonumber(number)] = true
    end
    out[i] = set
  end
  return out
end

---@param count integer
---@param each number
---@return number[]
local function lengths(count, each)
  local out = {}
  for i = 1, count do
    out[i] = each
  end
  return out
end

do -- The stretch with the most different tracks wins.
  local song = positions { "1", "1", "1 2", "1 2 3", "1 2 3 4", "1 2 3 4", "1 2", "1" }
  local first, last = window.busiest(song, lengths(8, 8), 16)
  t.eq(first, 5, "busiest: it starts where four tracks play")
  t.eq(last, 6, "busiest: and is two patterns of 8 seconds long")
end

do -- Different tracks count more than many notes of the same tracks.
  local song = positions { "1 2", "1 2", "1 2", "3 4 5", "6", "1 2", "1 2" }
  local first, last = window.busiest(song, lengths(7, 10), 20)
  t.eq(first, 3, "busiest: the stretch that reaches the most tracks")
  t.eq(last, 4, "busiest: five tracks in two patterns, where others reach four")
end

do -- With the same tracks, the fuller stretch wins, and then the earlier one.
  local song = positions { "1 2", "1", "1 2", "1 2", "1 2", "1 2" }
  local first, last = window.busiest(song, lengths(6, 10), 20)
  t.eq(first, 3, "busiest: the first stretch where both tracks play all the time")
  t.eq(last, 4, "busiest: two patterns")
end

do -- Short patterns need more of them.
  local song = positions { "1", "1", "1 2", "1 2", "1 2", "1 2", "1 2", "1", "1", "1" }
  local first, last = window.busiest(song, lengths(10, 3), 12)
  t.eq(last - first + 1, 4, "busiest: four patterns of 3 seconds make 12 seconds")
  t.eq(first, 3, "busiest: at the busy place")
end

do -- A stretch that the end of the song cuts short does not win.
  local song = positions { "1", "1", "1", "1", "1 2 3" }
  local first, last = window.busiest(song, lengths(5, 10), 20)
  t.eq(first, 4, "busiest: the last full stretch holds the busy pattern")
  t.eq(last, 5, "busiest: up to the end")
end

do -- The limit on positions holds for very short patterns.
  local song = positions { "1", "1", "1", "1", "1", "1", "1", "1" }
  local first, last = window.busiest(song, lengths(8, 1), 30, 4)
  t.eq(last - first + 1, 4, "busiest: never more positions than allowed")
  t.eq(first, 1, "busiest: the earliest of equal stretches")
end

do -- Short and empty songs.
  local first, last = window.busiest(positions { "1", "1 2" }, lengths(2, 5), 30)
  t.eq(first, 1, "busiest: a short song is taken whole")
  t.eq(last, 2, "busiest: to its end")
  first, last = window.busiest({}, {}, 30)
  t.eq(first, 0, "busiest: a song without positions gives nothing")
  t.eq(last, 0, "busiest: at both ends")
  first, last = window.busiest(positions { "", "", "" }, lengths(3, 20), 30)
  t.eq(last - first + 1, 2, "busiest: silence still gives a stretch of the wanted length")
end

t.done()
