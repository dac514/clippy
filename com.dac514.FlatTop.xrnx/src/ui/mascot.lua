--[[
  Draws Flat Top on a canvas. The shape comes from src/mascot_shape.lua.
]]

local shape = require "src.mascot_shape"

local M = {}

M.WIDTH, M.HEIGHT = 132, 96

local PI = math.pi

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
    local w, h = M.WIDTH, M.HEIGHT
    local pose = shape.pose(self.mood, self.time)
    ctx:clear_rect(0, 0, w, h)

    local pad = 16
    local amplitude = h * 0.27
    local middle = h * 0.56
    local function px(x)
      return pad + (x + pose.shake) * (w - 2 * pad)
    end
    local function py(y)
      return middle - y * amplitude
    end
    local function trace(dy)
      ctx:begin_path()
      ctx:move_to(px(pose.xs[1]), py(pose.ys[1]) + dy)
      for i = 2, #pose.xs do
        ctx:line_to(px(pose.xs[i]), py(pose.ys[i]) + dy)
      end
    end

    ctx.line_cap = "circle"
    ctx.line_join = "rounded"
    -- Shadow, outline, body, highlight.
    trace(4)
    ctx.stroke_color = { 0, 0, 0, 60 }
    ctx.line_width = 15
    ctx:stroke()
    trace(0)
    ctx.stroke_color = shade(pose.color, -0.55)
    ctx.line_width = 17
    ctx:stroke()
    trace(0)
    ctx.stroke_color = shade(pose.color, 0)
    ctx.line_width = 13
    ctx:stroke()
    trace(-3)
    ctx.stroke_color = shade(pose.color, 0.45, 150)
    ctx.line_width = 3
    ctx:stroke()

    -- Face.
    local fx, fy = px(pose.face_x), py(pose.face_y) - 1
    local gap = 8
    if pose.headphones then
      ctx:begin_path()
      ctx:arc(fx, fy + 2, 19, PI * 1.08, PI * 1.92, false)
      ctx.stroke_color = { 40, 44, 54, 255 }
      ctx.line_width = 4
      ctx:stroke()
      ctx.fill_color = { 40, 44, 54, 255 }
      ctx:begin_path()
      ctx:arc(fx - 18, fy + 3, 6, 0, PI * 2, false)
      ctx:fill()
      ctx:begin_path()
      ctx:arc(fx + 18, fy + 3, 6, 0, PI * 2, false)
      ctx:fill()
      ctx.fill_color = shade(pose.color, 0.3)
      ctx:begin_path()
      ctx:arc(fx - 18, fy + 3, 2.5, 0, PI * 2, false)
      ctx:fill()
      ctx:begin_path()
      ctx:arc(fx + 18, fy + 3, 2.5, 0, PI * 2, false)
      ctx:fill()
    end
    for side = -1, 1, 2 do
      local ex, ey = fx + side * gap, fy
      if pose.eyes == "closed" then
        ctx:begin_path()
        ctx:move_to(ex - 4, ey)
        ctx:line_to(ex + 4, ey)
        ctx.stroke_color = { 30, 32, 40, 255 }
        ctx.line_width = 2.2
        ctx:stroke()
      elseif pose.eyes == "happy" then
        ctx.fill_color = { 250, 250, 250, 255 }
        ctx:begin_path()
        ctx:arc(ex, ey, 6, 0, PI * 2, false)
        ctx:fill()
        ctx:begin_path()
        ctx:arc(ex, ey + 2.5, 4, PI * 1.08, PI * 1.92, false)
        ctx.stroke_color = { 30, 32, 40, 255 }
        ctx.line_width = 2.4
        ctx:stroke()
      else
        local radius = (pose.eyes == "wide") and 7.2 or 6
        ctx.fill_color = { 30, 32, 40, 255 }
        ctx:begin_path()
        ctx:arc(ex, ey, radius + 1.2, 0, PI * 2, false)
        ctx:fill()
        ctx.fill_color = { 250, 250, 250, 255 }
        ctx:begin_path()
        ctx:arc(ex, ey, radius, 0, PI * 2, false)
        ctx:fill()
        ctx.fill_color = { 24, 26, 34, 255 }
        ctx:begin_path()
        local pupil = (pose.eyes == "wide") and 2.2 or 2.9
        ctx:arc(ex + pose.look_x * 2.4, ey - pose.look_y * 2.4, pupil, 0, PI * 2, false)
        ctx:fill()
      end
    end
    if pose.mouth ~= "none" then
      local my = fy + 11
      ctx.stroke_color = { 30, 32, 40, 255 }
      ctx.fill_color = { 30, 32, 40, 255 }
      ctx.line_width = 2
      ctx:begin_path()
      if pose.mouth == "smile" then
        ctx:arc(fx, my - 3, 4.5, PI * 0.15, PI * 0.85, false)
        ctx:stroke()
      elseif pose.mouth == "frown" then
        ctx:arc(fx, my + 3, 4.5, PI * 1.15, PI * 1.85, false)
        ctx:stroke()
      else
        ctx:arc(fx, my, 2.6, 0, PI * 2, false)
        ctx:fill()
      end
    end
    if pose.brow then
      ctx:begin_path()
      ctx:move_to(fx + gap - 6, fy - 10)
      ctx:line_to(fx + gap + 6, fy - 14)
      ctx.stroke_color = { 30, 32, 40, 255 }
      ctx.line_width = 2.4
      ctx:stroke()
    end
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
