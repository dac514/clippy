--[[
  Tests for which tracks count as soloed on purpose (src/solo.lua). Renoise
  reports a solo for more tracks than the one that was picked.
]]

local t = require "tests.helper"
local fake = require "tests.fake"
local solo = require "src.solo"

---Drums (4) holds Kick, Snare and HH. Solo group (6) holds one track.
---@param soloed integer[] What Renoise reports.
---@param last integer?
---@return string chosen
local function chosen(soloed, last)
  local tracks = {
    fake.track(1, "Kick", { parent = 4 }),
    fake.track(2, "Snare", { parent = 4 }),
    fake.track(3, "HH", { parent = 4 }),
    fake.track(4, "Drums", { type = "group" }),
    fake.track(5, "Lead", { parent = 6 }),
    fake.track(6, "Single", { type = "group" }),
    fake.track(7, "Mst", { type = "master" }),
    fake.track(8, "Reverb", { type = "send" }),
  }
  for _, index in ipairs(soloed) do
    tracks[index].soloed = true
  end
  local out = {}
  for index in ipairs(tracks) do
    if solo.chosen(tracks, last)[index] then
      out[#out + 1] = tracks[index].name
    end
  end
  return table.concat(out, " ")
end

t.eq(chosen {}, "", "solo: none")
t.eq(chosen { 3, 4, 8 }, "HH", "solo: a member, not its group and its send")
t.eq(chosen { 1, 2, 3, 4, 8 }, "Drums", "solo: a whole group, not its members")
t.eq(chosen { 1, 2, 4 }, "Kick Snare", "solo: two members")
t.eq(chosen { 8 }, "Reverb", "solo: a send on its own")
t.eq(chosen { 5, 6 }, "Single", "solo: a group with one member is not clear")
t.eq(chosen({ 5, 6 }, 5), "Lead", "solo: what Clippy soloed last settles it")
t.eq(chosen({ 1, 2, 3, 4 }, 3), "Drums", "solo: unless Renoise says otherwise by now")
t.eq(chosen({ 1, 2, 3, 4 }, 4), "Drums", "solo: the last one is the group")
t.eq(chosen({ 2, 8 }, 8), "Reverb", "solo: a send, not the track that feeds it")
t.eq(chosen({ 2, 8 }, 2), "Snare", "solo: a track, not the send that it feeds")
t.eq(chosen({}, 3), "", "solo: the last one is not soloed any more")

t.done()
