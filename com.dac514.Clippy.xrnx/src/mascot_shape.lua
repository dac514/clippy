--[[
  The pose of the mascot. Pure: no `renoise.*`.

  The mascot is a level meter with a face. A pose says how the face and the
  needle look for a mood at a point in time. `src/ui/mascot.lua` draws it.

  The pose carries information. `level` is how hard the mix is driven, from 0
  to 1. The needle shows it, and it is at the end of the scale, in the red,
  when the master clips.
]]

local M = {}

---@class MascotPose
---@field color integer[] {r, g, b} of the body.
---@field eyes "open"|"closed"|"happy"|"wide"
---@field mouth "smile"|"flat"|"frown"|"round"|"grin"
---@field look_x number Pupil offset, -1 to 1.
---@field look_y number Up is positive.
---@field brow "none"|"raised"|"worried"
---@field headphones boolean
---@field shake number Sideways jitter, in pixels.
---@field bob number Up and down movement, in pixels. Up is positive.
---@field level number 0 to 1.

---@type table<Mood, integer[]>
local COLORS = {
  idle = { 84, 196, 164 },
  listening = { 96, 164, 236 },
  asking = { 236, 184, 76 },
  happy = { 120, 214, 110 },
  clipped = { 232, 78, 66 },
  sorry = { 146, 156, 180 },
}

---@param mood Mood
---@param time number Seconds since the dialog opened.
---@return MascotPose
function M.pose(mood, time)
  ---@type MascotPose
  local pose = {
    color = COLORS[mood] or COLORS.idle,
    eyes = "open",
    mouth = "smile",
    look_x = 0,
    look_y = 0,
    brow = "none",
    headphones = false,
    shake = 0,
    bob = 0,
    level = 0.45,
  }
  if mood == "listening" then
    pose.eyes = "closed"
    pose.headphones = true
    pose.bob = 2 * math.abs(math.sin(math.pi * 2 * time)) -- nods to the beat
    pose.level = 0.35 + 0.4 * math.abs(math.sin(time * 3))
  elseif mood == "asking" then
    pose.brow = "raised"
    pose.mouth = "flat"
    pose.look_x, pose.look_y = 0.6, 0.5
    pose.bob = 0.6 * math.sin(time * 2)
    pose.level = 0.5
  elseif mood == "happy" then
    pose.eyes = "happy"
    pose.mouth = "grin"
    pose.bob = 2.5 * math.abs(math.sin(time * 3))
    pose.level = 0.7
  elseif mood == "clipped" then
    pose.eyes = "wide"
    pose.mouth = "round"
    pose.shake = (math.floor(time * 9) % 2 == 0) and 1.2 or -1.2
    pose.level = 1
  elseif mood == "sorry" then
    pose.brow = "worried"
    pose.mouth = "frown"
    pose.look_y = -0.7
    pose.bob = -1.5
    pose.level = 0.08
  else
    pose.look_x = 0.6 * math.sin(time * 0.7)
    pose.bob = 1.2 * math.sin(time * 1.3)
    pose.level = 0.45 + 0.05 * math.sin(time)
    if time % 4.2 < 0.16 then
      pose.eyes = "closed" -- a blink
    end
  end
  return pose
end

return M
