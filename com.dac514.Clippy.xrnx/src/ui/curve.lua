--[[
  The picture of one track's plan: the measured spectrum before and after, the
  reference (on the master), and the EQ curve that the active moves add up to.

  When the user changed the EQ, the curve shows their settings, and Clippy's
  proposal stays as a thin dashed line.

  The spectrum and the EQ curve share the frequency axis and have their own
  level axes: the spectrum fills the height, and the EQ curve is drawn around
  the middle line with +/- 12 dB to the edges.
]]

local biquad = require "src.dsp.biquad"

local M = {}

M.WIDTH, M.HEIGHT = 470, 120

local LOW_HZ, HIGH_HZ = 20, 20000
local EQ_RANGE_DB = 12
local SPECTRUM_RANGE_DB = 54
local CURVE_POINTS = 120

local COLOR = {
  back = { 22, 24, 28, 255 },
  grid = { 255, 255, 255, 18 },
  grid_strong = { 255, 255, 255, 40 },
  before_fill = { 120, 134, 160, 70 },
  before_line = { 150, 164, 190, 170 },
  after_line = { 120, 220, 130, 235 },
  reference = { 240, 190, 80, 210 },
  eq_line = { 255, 150, 60, 255 },
  eq_fill = { 255, 150, 60, 45 },
  proposal = { 255, 190, 130, 150 },
  marker = { 255, 220, 180, 255 },
}
M.COLOR = COLOR

---@class CurveData
---@field before Measurement?
---@field after Measurement?
---@field reference Measurement?
---@field moves Move[] Active moves of the track.
---@field proposal Move[]? What Clippy proposes, when the user changed that.

---@class CurveView
---@field view renoise.Views.View
---@field canvas renoise.Views.Canvas
---@field data CurveData
---@field show fun(message: string?) Redraw. The legend names only what is drawn.

---The moves that have a curve.
---@param moves Move[]
---@return Move[]
local function filters_of(moves)
  local filters = {}
  for _, move in ipairs(moves) do
    if (move.device == "eq" or move.device == "filter") and move.shape ~= "other" then
      filters[#filters + 1] = move
    end
  end
  return filters
end

---@param freq number
---@return number x
local function x_of(freq)
  local t = math.log(freq / LOW_HZ) / math.log(HIGH_HZ / LOW_HZ)
  return math.max(0, math.min(1, t)) * M.WIDTH
end

---@param vb renoise.ViewBuilder
---@param id string
---@return CurveView
function M.new(vb, id)
  ---@type CurveView
  local self = { data = { moves = {} } } ---@diagnostic disable-line: missing-fields

  ---@param ctx renoise.Views.Canvas.Context
  local function render(ctx)
    local w, h = M.WIDTH, M.HEIGHT
    local data = self.data
    ctx.fill_color = COLOR.back
    ctx:fill_rect(0, 0, w, h)

    -- Grid.
    ctx.line_width = 1
    for _, freq in ipairs { 50, 100, 200, 500, 1000, 2000, 5000, 10000 } do
      local strong = freq == 100 or freq == 1000 or freq == 10000
      ctx.stroke_color = strong and COLOR.grid_strong or COLOR.grid
      ctx:begin_path()
      ctx:move_to(math.floor(x_of(freq)) + 0.5, 0)
      ctx:line_to(math.floor(x_of(freq)) + 0.5, h)
      ctx:stroke()
    end
    local middle = math.floor(h / 2) + 0.5
    ctx.stroke_color = COLOR.grid_strong
    ctx:begin_path()
    ctx:move_to(0, middle)
    ctx:line_to(w, middle)
    ctx:stroke()

    -- Spectra share one level axis: the loudest band of any of them is near the top.
    local top = -math.huge
    local shown = { data.before, data.after }
    for _, m in ipairs(shown) do
      for i = 1, #m.db do
        top = math.max(top, m.db[i])
      end
    end
    top = top + 5
    local function y_level(db)
      return math.max(0, math.min(h, h * (top - db) / SPECTRUM_RANGE_DB))
    end
    ---@param m Measurement
    ---@param offset number
    ---@param close boolean
    local function trace(m, offset, close)
      ctx:begin_path()
      local started = false
      for i = 1, #m.freqs do
        local freq = m.freqs[i]
        if freq >= LOW_HZ and freq <= HIGH_HZ then
          local x, y = x_of(freq), y_level(m.db[i] + offset)
          if started then
            ctx:line_to(x, y)
          else
            if close then
              ctx:move_to(x, h)
              ctx:line_to(x, y)
            else
              ctx:move_to(x, y)
            end
            started = true
          end
        end
      end
      if close and started then
        ctx:line_to(w, h)
        ctx:close_path()
      end
      return started
    end
    if data.before and not data.before.silent then
      if trace(data.before, 0, true) then
        ctx.fill_color = COLOR.before_fill
        ctx:fill()
      end
      trace(data.before, 0, false)
      ctx.stroke_color = COLOR.before_line
      ctx.line_width = 1
      ctx:stroke()
      if data.reference and not data.reference.silent then
        -- The reference is shifted to the level of the mix: only its tone matters.
        local offset = data.before.total_db - data.reference.total_db
        trace(data.reference, offset, false)
        ctx.stroke_color = COLOR.reference
        ctx.line_width = 1.2
        ctx:set_line_dash { 4, 3 }
        ctx:stroke()
        ctx:set_line_dash {}
      end
    end
    if data.after and not data.after.silent then
      trace(data.after, 0, false)
      ctx.stroke_color = COLOR.after_line
      ctx.line_width = 1.5
      ctx:stroke()
    end

    -- The EQ curve of the active moves.
    local filters = filters_of(data.moves)
    local freqs = {}
    for i = 1, CURVE_POINTS do
      freqs[i] = LOW_HZ * (HIGH_HZ / LOW_HZ) ^ ((i - 1) / (CURVE_POINTS - 1))
    end
    local half = h / 2 - 6
    local function y_gain(db)
      return middle - math.max(-EQ_RANGE_DB, math.min(EQ_RANGE_DB, db)) / EQ_RANGE_DB * half
    end
    if data.proposal then
      local gains = biquad.curve(filters_of(data.proposal), freqs)
      ctx:begin_path()
      ctx:move_to(x_of(freqs[1]), y_gain(gains[1]))
      for i = 2, CURVE_POINTS do
        ctx:line_to(x_of(freqs[i]), y_gain(gains[i]))
      end
      ctx.stroke_color = COLOR.proposal
      ctx.line_width = 1.2
      ctx:set_line_dash { 4, 3 }
      ctx:stroke()
      ctx:set_line_dash {}
    end
    if #filters > 0 then
      local gains = biquad.curve(filters, freqs)
      ctx:begin_path()
      ctx:move_to(0, middle)
      for i = 1, CURVE_POINTS do
        ctx:line_to(x_of(freqs[i]), y_gain(gains[i]))
      end
      ctx:line_to(w, middle)
      ctx:close_path()
      ctx.fill_color = COLOR.eq_fill
      ctx:fill()
      ctx:begin_path()
      ctx:move_to(x_of(freqs[1]), y_gain(gains[1]))
      for i = 2, CURVE_POINTS do
        ctx:line_to(x_of(freqs[i]), y_gain(gains[i]))
      end
      ctx.stroke_color = COLOR.eq_line
      ctx.line_width = 2
      ctx.line_join = "rounded"
      ctx:stroke()
      ctx.fill_color = COLOR.marker
      for _, move in ipairs(filters) do
        local gain = (move.device == "eq") and move.gain or 0
        ctx:begin_path()
        ctx:arc(x_of(move.freq), y_gain(gain), 3.2, 0, math.pi * 2, false)
        ctx:fill()
      end
    end
  end

  self.canvas = vb:canvas {
    id = id,
    width = M.WIDTH,
    height = M.HEIGHT,
    mode = "plain",
    render = render,
  }
  -- Frequency labels sit on top of the canvas.
  local labels = {}
  for _, entry in ipairs { { 100, "100" }, { 1000, "1k" }, { 10000, "10k" } } do
    labels[#labels + 1] = vb:text {
      text = entry[2],
      font = "mono",
      style = "disabled",
      origin = { x = math.floor(x_of(entry[1])) + 3, y = M.HEIGHT - 16 },
    }
  end
  -- The legend: each word has the colour of its line.
  local legend = {}
  for i, entry in ipairs {
    { "before", COLOR.before_line },
    { "after", COLOR.after_line },
    { "reference", COLOR.reference },
    { "my proposal", COLOR.proposal },
    { "my EQ", COLOR.eq_line },
  } do
    legend[i] = vb:text {
      id = id .. "_legend_" .. i,
      text = entry[1],
      style = "custom",
      color = { entry[2][1], entry[2][2], entry[2][3] },
      visible = false,
    }
  end
  local message = vb:text {
    id = id .. "_message",
    text = "",
    style = "custom",
    color = { 150, 158, 176 },
    origin = { x = 14, y = math.floor(M.HEIGHT / 2) - 22 },
    visible = false,
  }
  self.view = vb:stack {
    autosize = false,
    width = M.WIDTH,
    height = M.HEIGHT,
    views = {
      self.canvas,
      labels[1],
      labels[2],
      labels[3],
      legend[1],
      legend[2],
      legend[3],
      legend[4],
      legend[5],
      message,
    },
  }

  function self.show(text)
    local data = self.data
    local has_filter = #filters_of(data.moves) > 0
    local name = data.proposal and "your EQ" or "my EQ"
    if legend[5].text ~= name then
      legend[5].width = 4 -- a text view only grows
      legend[5].text = name
    end
    local wanted = {
      data.before ~= nil and not data.before.silent,
      data.after ~= nil and not data.after.silent,
      data.reference ~= nil and data.before ~= nil,
      data.proposal ~= nil,
      has_filter,
    }
    -- The words sit in the top right corner, the last one at the edge.
    local x = M.WIDTH - 8
    for i = #legend, 1, -1 do
      local view = legend[i]
      view.visible = wanted[i]
      if wanted[i] then
        x = x - view.width
        view.origin = { x = x, y = 2 }
        x = x - 12
      end
    end
    message.visible = text ~= nil
    if text then
      message.text = text
    end
    self.canvas:update()
  end
  return self
end

return M
