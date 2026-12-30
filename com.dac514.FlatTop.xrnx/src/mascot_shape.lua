--[[
  The shape of Flat Top, the mascot. Pure: no `renoise.*`.

  Flat Top is a sine wave whose peaks are clipped. `pose` returns the wave and
  the face for a mood at a point in time, in unit coordinates: x from 0 to 1,
  y from -1 to 1 with up as positive. `src/ui/mascot.lua` draws it.

  The shape carries information: the flat top is the mascot's haircut when all
  is well, the wave is a smooth sine when it is happy, and it is clipped to a
  square, in red, when the master clips.
]]

local M = {}

---@class MascotPose
---@field xs number[] 0 to 1
---@field ys number[] -1 to 1
---@field color integer[] {r, g, b}
---@field face_x number Where the face sits on the wave.
---@field face_y number
---@field eyes "open"|"closed"|"happy"|"wide"
---@field mouth "none"|"smile"|"frown"|"round"
---@field look_x number Pupil offset, -1 to 1.
---@field look_y number
---@field brow boolean One raised eyebrow.
---@field headphones boolean
---@field shake number Sideways jitter, in units of the width.

M.POINTS = 56
M.CYCLES = 1.6

---@type table<Mood, { color: integer[], top: number, bottom: number }>
local LOOKS = {
  idle = { color = { 84, 196, 164 }, top = 0.58, bottom = 1 },
  listening = { color = { 96, 164, 236 }, top = 0.58, bottom = 1 },
  asking = { color = { 236, 184, 76 }, top = 0.58, bottom = 1 },
  happy = { color = { 120, 214, 110 }, top = 1, bottom = 1 },
  clipped = { color = { 232, 78, 66 }, top = 0.3, bottom = 0.3 },
  sorry = { color = { 146, 156, 180 }, top = 0.58, bottom = 1 },
}

---@param mood Mood
---@param time number Seconds since the dialog opened.
---@return MascotPose
function M.pose(mood, time)
  local look = LOOKS[mood] or LOOKS.idle
  local phase = 0
  local gain = 1
  local droop = 0
  ---@type MascotPose
  local pose = {
    xs = {},
    ys = {},
    color = look.color,
    face_x = 0,
    face_y = 0,
    eyes = "open",
    mouth = "none",
    look_x = 0,
    look_y = 0,
    brow = false,
    headphones = false,
    shake = 0,
  }
  if mood == "listening" then
    gain = 0.86 + 0.14 * math.abs(math.sin(math.pi * 2 * time)) -- nods to the beat
    pose.eyes = "closed"
    pose.headphones = true
  elseif mood == "asking" then
    phase = 0.3 + 0.05 * math.sin(time * 2)
    pose.brow = true
    pose.look_x, pose.look_y = 0.6, 0.5
  elseif mood == "happy" then
    phase = 0.25 * math.sin(time * 3)
    gain = 0.92 + 0.08 * math.sin(time * 6)
    pose.eyes = "happy"
    pose.mouth = "smile"
  elseif mood == "clipped" then
    pose.eyes = "wide"
    pose.mouth = "round"
    pose.shake = (math.floor(time * 9) % 2 == 0) and 0.012 or -0.012
  elseif mood == "sorry" then
    droop = 1
    phase = 0.08 * math.sin(time * 1.2)
    pose.look_y = -0.7
    pose.mouth = "frown"
  else
    phase = 0.2 * math.sin(time * 1.3)
    pose.look_x = 0.5 * math.sin(time * 0.7)
    if time % 4.2 < 0.16 then
      pose.eyes = "closed" -- a blink
    end
  end

  -- A wave that is clipped on both sides is scaled back up, so that hard
  -- clipping gives a square. A flat top alone stays flat.
  local scale = 1 / look.bottom
  local function wave(t)
    local v = math.sin(2 * math.pi * M.CYCLES * t + phase)
    v = math.max(-look.bottom, math.min(look.top, v)) * scale
    local envelope = gain * (1 - 0.55 * droop * t)
    return v * envelope - 0.3 * droop * t
  end
  for i = 1, M.POINTS do
    local t = (i - 1) / (M.POINTS - 1)
    pose.xs[i] = t
    pose.ys[i] = wave(t)
  end
  -- The face rides on the first crest.
  local crest = (math.pi / 2 - phase) / (2 * math.pi * M.CYCLES)
  pose.face_x = crest
  pose.face_y = wave(crest)
  return pose
end

return M
