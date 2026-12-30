--[[
  Draws the mascot on a canvas: a level meter with a face. The pose comes
  from src/mascot_shape.lua.
]]

local shape = require "src.mascot_shape"

local M = {}

M.WIDTH, M.HEIGHT = 132, 104

local PI = math.pi
local INK = { 30, 32, 40, 255 }
local WHITE = { 250, 250, 250, 255 }
local CREAM = { 247, 240, 219, 255 }
local DARK = { 38, 42, 50, 255 }
local RED = { 232, 78, 66, 255 }

---@param c integer[]
---@param amount number -1 (black) to 1 (white)
---@param alpha integer?
---@return integer[]
local function shade(c, amount, alpha)
  local out = {}
  for i = 1, 3 do
    if amount >= 0 then
      out[i] = math.floor(c[i] + (255 - c[i]) * amount)
    else
      out[i] = math.floor(c[i] * (1 + amount))
    end
  end
  out[4] = alpha or 255
  return out
end

---@param ctx renoise.Views.Canvas.Context
local function rounded(ctx, x, y, w, h, r)
  ctx:begin_path()
  ctx:move_to(x + r, y)
  ctx:line_to(x + w - r, y)
  ctx:quadratic_curve_to(x + w, y, x + w, y + r)
  ctx:line_to(x + w, y + h - r)
  ctx:quadratic_curve_to(x + w, y + h, x + w - r, y + h)
  ctx:line_to(x + r, y + h)
  ctx:quadratic_curve_to(x, y + h, x, y + h - r)
  ctx:line_to(x, y + r)
  ctx:quadratic_curve_to(x, y, x + r, y)
  ctx:close_path()
end

---@param ctx renoise.Views.Canvas.Context
local function circle(ctx, x, y, r)
  ctx:begin_path()
  ctx:arc(x, y, r, 0, PI * 2, false)
end

---@param ctx renoise.Views.Canvas.Context
local function line(ctx, x1, y1, x2, y2)
  ctx:begin_path()
  ctx:move_to(x1, y1)
  ctx:line_to(x2, y2)
end

---The shadow on the floor. It shrinks a little when the body jumps.
---@param ctx renoise.Views.Canvas.Context
---@param pose MascotPose
---@param half number Half of the shadow's width.
local function shadow(ctx, pose, half)
  ctx:save()
  ctx:translate(M.WIDTH / 2 + pose.shake, M.HEIGHT - 5)
  ctx:scale(1, 0.1)
  circle(ctx, 0, 0, half - math.max(0, pose.bob) * 1.5)
  ctx.fill_color = { 0, 0, 0, 70 }
  ctx:fill()
  ctx:restore()
end

---One eye. `lid` is the colour of a closed eye.
---@param ctx renoise.Views.Canvas.Context
---@param pose MascotPose
---@param lid integer[]?
local function eye(ctx, pose, x, y, r, lid)
  if pose.eyes == "closed" or pose.eyes == "happy" then
    if lid then
      circle(ctx, x, y, r)
      ctx.fill_color = lid
      ctx:fill()
    end
    ctx:begin_path()
    if pose.eyes == "happy" then
      ctx:arc(x, y + r * 0.45, r * 0.72, PI * 1.12, PI * 1.88, false)
    else
      ctx:arc(x, y - r * 0.5, r * 0.72, PI * 0.2, PI * 0.8, false)
    end
    ctx.stroke_color = INK
    ctx.line_width = 2.4
    ctx:stroke()
    return
  end
  local wide = pose.eyes == "wide"
  local radius = wide and r * 1.12 or r
  circle(ctx, x, y, radius + 1.3)
  ctx.fill_color = INK
  ctx:fill()
  circle(ctx, x, y, radius)
  ctx.fill_color = WHITE
  ctx:fill()
  local pupil = wide and r * 0.3 or r * 0.5
  local px, py = x + pose.look_x * r * 0.38, y - pose.look_y * r * 0.38
  circle(ctx, px, py, pupil)
  ctx.fill_color = INK
  ctx:fill()
  if not wide then
    circle(ctx, px - pupil * 0.35, py - pupil * 0.35, pupil * 0.32)
    ctx.fill_color = WHITE
    ctx:fill()
  end
end

---@param ctx renoise.Views.Canvas.Context
---@param pose MascotPose
local function mouth(ctx, pose, x, y, w)
  ctx.stroke_color = INK
  ctx.fill_color = INK
  ctx.line_width = 2.2
  ctx.line_cap = "circle"
  ctx:begin_path()
  if pose.mouth == "grin" then
    ctx:arc(x, y - w * 0.4, w, 0, PI, false)
    ctx:close_path()
    ctx:fill()
  elseif pose.mouth == "flat" then
    ctx:move_to(x - w * 0.7, y)
    ctx:line_to(x + w * 0.7, y)
    ctx:stroke()
  elseif pose.mouth == "frown" then
    ctx:arc(x, y + w * 0.9, w, PI * 1.22, PI * 1.78, false)
    ctx:stroke()
  elseif pose.mouth == "round" then
    ctx:arc(x, y, w * 0.55, 0, PI * 2, false)
    ctx:fill()
  else
    ctx:arc(x, y - w * 0.7, w, PI * 0.2, PI * 0.8, false)
    ctx:stroke()
  end
end

---@param ctx renoise.Views.Canvas.Context
---@param pose MascotPose
local function brows(ctx, pose, left_x, right_x, y, w)
  if pose.brow == "none" then
    return
  end
  ctx.stroke_color = INK
  ctx.line_width = 2.6
  ctx.line_cap = "circle"
  if pose.brow == "raised" then
    line(ctx, left_x - w, y, left_x + w, y)
    ctx:stroke()
    line(ctx, right_x - w, y - 2, right_x + w, y - 6)
    ctx:stroke()
  else -- worried: the inner ends go up
    line(ctx, left_x - w, y + 1, left_x + w, y - 3)
    ctx:stroke()
    line(ctx, right_x - w, y - 3, right_x + w, y + 1)
    ctx:stroke()
  end
end

---The band of the headphones, over a body that spans `left` to `right`. Draw
---it before a wide body, so that the band goes behind it.
---@param ctx renoise.Views.Canvas.Context
local function headband(ctx, left, right, ear_y, top_y)
  local middle = (left + right) / 2
  ctx:begin_path()
  ctx:move_to(left - 3, ear_y)
  ctx:quadratic_curve_to(middle, 2 * top_y - ear_y, right + 3, ear_y)
  ctx.stroke_color = DARK
  ctx.line_width = 4
  ctx.line_cap = "circle"
  ctx:stroke()
end

---The two ear cups, on the sides of the body.
---@param ctx renoise.Views.Canvas.Context
local function earcups(ctx, left, right, ear_y)
  for _, x in ipairs { left - 8, right - 2 } do
    rounded(ctx, x, ear_y - 12, 10, 24, 4)
    ctx.fill_color = DARK
    ctx:fill()
    rounded(ctx, x + 3, ear_y - 7, 4, 14, 2)
    ctx.fill_color = { 96, 104, 122, 255 }
    ctx:fill()
  end
end

---A level meter. Its needle shows the level, and the last part of the scale is red.
---@param ctx renoise.Views.Canvas.Context
---@param pose MascotPose
local function draw(ctx, pose)
  local w, h = 112, 68
  local x, y = (M.WIDTH - w) / 2 + pose.shake, 26 - pose.bob
  local color = pose.color
  shadow(ctx, pose, 52)
  if pose.headphones then
    headband(ctx, x, x + w, y + 32, y - 13)
  end

  rounded(ctx, x, y, w, h, 8)
  ctx.fill_color = shade(color, 0)
  ctx:fill()
  ctx.stroke_color = shade(color, -0.5)
  ctx.line_width = 2
  ctx:stroke()

  rounded(ctx, x + 8, y + 7, w - 16, 46, 5)
  ctx.fill_color = (pose.level >= 0.99) and { 255, 224, 212, 255 } or CREAM
  ctx:fill()

  -- The scale: an arc around the needle's pivot, red at the end.
  local px, py = x + w / 2, y + 62
  local span = 44 * PI / 180
  local up = -PI / 2
  ctx.line_cap = "butt"
  ctx:begin_path()
  ctx:arc(px, py, 44, up - span, up + span * 0.4, false)
  ctx.stroke_color = { 60, 64, 74, 255 }
  ctx.line_width = 1.6
  ctx:stroke()
  ctx:begin_path()
  ctx:arc(px, py, 44, up + span * 0.4, up + span, false)
  ctx.stroke_color = RED
  ctx.line_width = 4
  ctx:stroke()
  ctx.line_width = 1.6
  for i = 0, 6 do
    local angle = up - span + 2 * span * i / 6
    ctx.stroke_color = (i >= 5) and RED or { 60, 64, 74, 255 }
    line(
      ctx,
      px + math.cos(angle) * 44,
      py + math.sin(angle) * 44,
      px + math.cos(angle) * 49,
      py + math.sin(angle) * 49
    )
    ctx:stroke()
  end

  local angle = up + (pose.level - 0.5) * 2 * span
  ctx.line_cap = "circle"
  line(
    ctx,
    px + math.cos(angle) * 10,
    py + math.sin(angle) * 10,
    px + math.cos(angle) * 46,
    py + math.sin(angle) * 46
  )
  ctx.stroke_color = { 150, 36, 28, 255 }
  ctx.line_width = 2.2
  ctx:stroke()
  ctx:begin_path()
  ctx:arc(px, y + 53, 8, PI, PI * 2, false)
  ctx:close_path()
  ctx.fill_color = shade(color, -0.45)
  ctx:fill()

  eye(ctx, pose, x + 23, y + 42, 6.5)
  eye(ctx, pose, x + w - 23, y + 42, 6.5)
  brows(ctx, pose, x + 23, x + w - 23, y + 31, 5.5)
  mouth(ctx, pose, px, y + 61.5, 5)
  if pose.headphones then
    earcups(ctx, x, x + w, y + 32)
  end
end

---@class MascotView
---@field view renoise.Views.Canvas
---@field mood Mood
---@field time number

---@param vb renoise.ViewBuilder
---@param id string
---@return MascotView
function M.new(vb, id)
  ---@type MascotView
  local self = { mood = "idle", time = 0 } ---@diagnostic disable-line: missing-fields

  ---@param ctx renoise.Views.Canvas.Context
  local function render(ctx)
    ctx:clear_rect(0, 0, M.WIDTH, M.HEIGHT)
    ctx.line_join = "rounded"
    draw(ctx, shape.pose(self.mood, self.time))
  end

  self.view = vb:canvas {
    id = id,
    width = M.WIDTH,
    height = M.HEIGHT,
    mode = "transparent",
    render = render,
  }
  return self
end

return M
