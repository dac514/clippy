--[[
  Draws the plan: one row for each track, with its chain of devices as blocks
  on a wire. The rows come from src/board.lua.

  The picture is one canvas. A canvas cannot draw text, so every label is a
  text view on top of it. The labels are a pool with fixed ids
  (`<id>_<row>_name`, `<id>_<row>_<block>_title`, ...), filled or hidden on
  every update. A text view takes the width of its text, which is how the
  blocks get their size.

  A click on a row selects its track. The S at the end of a row solos it. To
  keep the picture calm, the S only shows on the row under the mouse, on the
  selected row and on soloed tracks. The wheel scrolls when the song has more
  tracks than the board has rows.
]]

local biquad = require "src.dsp.biquad"
local text_lib = require "src.text"

local M = {}

M.ROW_HEIGHT = 34
M.MIN_ROWS = 4
M.MAX_ROWS = 10
M.MAX_BLOCKS = 9

local LABEL_WIDTH = 178
local TO_WIDTH = 98
local TO_TEXT = 54
local SOLO = 16 -- the size of the S
local SOLO_ZONE = 26 -- the part at the end of a row where a click means solo
local GAP = 12
local PICTURE = 26
local PAD = 6
local SCROLLBAR = 16

local COLOR = {
  back = { 24, 26, 31, 255 },
  line = { 255, 255, 255, 12 },
  selected = { 255, 255, 255, 24 },
  hover = { 255, 255, 255, 10 },
  busy = { 96, 164, 236 },
  solo = { fill = { 96, 164, 236, 255 }, edge = { 132, 140, 158, 255 }, text = { 16, 28, 44 } },
  wire = { 255, 255, 255, 50 },
  tree = { 255, 255, 255, 38 },
  accent = { 236, 150, 60, 255 },
  name = { 222, 226, 236 },
  name_selected = { 255, 255, 255 },
  dim = { 132, 140, 158 },
  asking = { 236, 184, 76 },
  ring = { 24, 26, 31, 255 },
  yours = { fill = { 60, 64, 74, 255 }, title = { 186, 192, 206 } },
  -- The picture of a device whose settings the user changed. Grey is the
  -- user's colour, so the block is half theirs and half Clippy's.
  hand = { 255, 184, 108, 255 },
  add = {
    fill = { 58, 44, 32, 255 },
    edge = { 236, 150, 60, 255 },
    title = { 255, 196, 128 },
    detail = { 216, 156, 98 },
    picture = { 255, 176, 96, 255 },
  },
  -- In the song, but not with the settings of the plan. The dashed edge is the
  -- same as for a new device: dashed means "not in your song yet".
  change = {
    fill = { 104, 70, 40, 255 },
    edge = { 236, 150, 60, 255 },
    title = { 255, 206, 150 },
    detail = { 230, 174, 118 },
    picture = { 255, 184, 108, 255 },
  },
  keep = {
    fill = { 226, 140, 52, 255 },
    title = { 36, 22, 8 },
    detail = { 92, 56, 20 },
    picture = { 60, 34, 10, 255 },
  },
  off = {
    fill = { 88, 78, 70, 255 },
    title = { 176, 164, 152 },
    detail = { 140, 130, 120 },
    picture = { 150, 138, 126, 255 },
  },
  remove = {
    fill = { 66, 40, 38, 255 },
    edge = { 214, 96, 84, 255 },
    title = { 232, 150, 140 },
    detail = { 190, 116, 108 },
    picture = { 214, 96, 84, 255 },
  },
}

---@class BoardState
---@field selected integer Track index.
---@field busy_track integer? The track that is rendered right now.
---@field unsure table<integer, string|false> For a track whose role is not settled: the guessed role, or false when nothing gives a hint.
---@field problem_color table<string, integer[]> The colour of each problem that the user picked.
---@field role_label fun(role: string): string

---@class BoardView
---@field view renoise.Views.View
---@field canvas renoise.Views.Canvas
---@field time number Seconds, for the pulse of the row that is rendered.
---@field set fun(rows: BoardRow[], state: BoardState)

---@class BoardOptions
---@field width integer
---@field rows integer Visible rows.
---@field scrollbar boolean True when the song has more tracks than `rows`.
---@field on_select fun(track: integer)
---@field on_solo fun(track: integer)
---@field guard fun(fn: function): function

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

---The left part of a block: round on the left and straight on the right.
---@param ctx renoise.Views.Canvas.Context
local function left_part(ctx, x, y, w, h, r)
  ctx:begin_path()
  ctx:move_to(x + r, y)
  ctx:line_to(x + w, y)
  ctx:line_to(x + w, y + h)
  ctx:line_to(x + r, y + h)
  ctx:quadratic_curve_to(x, y + h, x, y + h - r)
  ctx:line_to(x, y + r)
  ctx:quadratic_curve_to(x, y, x + r, y)
  ctx:close_path()
end

local PICTURE_FREQS = {}
for i = 1, 16 do
  PICTURE_FREQS[i] = 30 * (16000 / 30) ^ ((i - 1) / 15)
end

---The small picture in one of Clippy's blocks. It shows what the device
---does: the EQ and the high-pass draw their real curve.
---@param ctx renoise.Views.Canvas.Context
---@param block BoardBlock
---@param color integer[]
local function picture(ctx, block, x, y, w, h, color)
  local key = block.key
  local first = block.moves and block.moves[1]
  local middle = y + h / 2
  ctx.stroke_color = color
  ctx.fill_color = color
  ctx.line_width = 1.7
  ctx.line_cap = "circle"
  ctx.line_join = "rounded"
  ctx:begin_path()
  if (key == "eq" or key == "hp") and block.moves then
    local gains = biquad.curve(block.moves, PICTURE_FREQS)
    for i, gain in ipairs(gains) do
      local px = x + w * (i - 1) / (#gains - 1)
      local py = middle - math.max(-12, math.min(12, gain)) / 12 * (h / 2 - 1)
      if i == 1 then
        ctx:move_to(px, py)
      else
        ctx:line_to(px, py)
      end
    end
    ctx:stroke()
    ctx:begin_path()
    ctx:move_to(x, middle)
    ctx:line_to(x + w, middle)
    ctx.stroke_color = { color[1], color[2], color[3], 70 }
    ctx.line_width = 1
    ctx:stroke()
  elseif key == "comp" then
    local ratio = first and first.ratio or 4
    ctx:move_to(x + 1, y + h - 1)
    ctx:line_to(x + w * 0.5, middle)
    ctx:line_to(x + w - 1, middle - (h / 2 - 1) / ratio)
    ctx:stroke()
  elseif key == "max" then
    ctx:move_to(x + 1, y + h - 1)
    ctx:line_to(x + w * 0.42, y + 4)
    ctx:line_to(x + w - 1, y + 4)
    ctx:stroke()
  elseif key == "trim" then
    local down = (first and first.gain_db or 0) < 0
    local tip, tail = down and (y + h - 2) or (y + 2), down and (y + 2) or (y + h - 2)
    local wing = down and -5 or 5
    ctx:move_to(x + w / 2, tail)
    ctx:line_to(x + w / 2, tip)
    ctx:move_to(x + w / 2 - 5, tip + wing)
    ctx:line_to(x + w / 2, tip)
    ctx:line_to(x + w / 2 + 5, tip + wing)
    ctx:stroke()
  elseif key == "dc" then
    for i = 0, 16 do
      local px = x + w * i / 16
      local py = middle - math.sin(i / 16 * math.pi * 2) * (h / 2 - 3)
      if i == 0 then
        ctx:move_to(px, py)
      else
        ctx:line_to(px, py)
      end
    end
    ctx:stroke()
    ctx:begin_path()
    ctx:move_to(x, middle)
    ctx:line_to(x + w, middle)
    ctx.stroke_color = { color[1], color[2], color[3], 90 }
    ctx.line_width = 1
    ctx:stroke()
  elseif key == "mono" then
    ctx:move_to(x + 1, y + 3)
    ctx:line_to(x + w * 0.55, middle)
    ctx:move_to(x + 1, y + h - 3)
    ctx:line_to(x + w * 0.55, middle)
    ctx:line_to(x + w - 1, middle)
    ctx:stroke()
  elseif key == "room" then
    for i, size in ipairs { 1, 0.62, 0.36, 0.18 } do
      local px = x + 3 + (i - 1) * (w - 6) / 3
      ctx:move_to(px, y + h - 2)
      ctx:line_to(px, y + h - 2 - size * (h - 4))
    end
    ctx:stroke()
  else
    ctx:move_to(x + w / 2 - 5, middle - 5)
    ctx:line_to(x + w / 2 + 5, middle + 5)
    ctx:move_to(x + w / 2 + 5, middle - 5)
    ctx:line_to(x + w / 2 - 5, middle + 5)
    ctx:stroke()
  end
end

---@param block BoardBlock
---@return table colors
local function colors_of(block)
  if block.kind == "keep" and block.off then
    return COLOR.off
  end
  return COLOR[block.kind]
end

---@param vb renoise.ViewBuilder
---@param id string
---@param opts BoardOptions
---@return BoardView
function M.new(vb, id, opts)
  ---@type BoardView
  local self = { time = 0 } ---@diagnostic disable-line: missing-fields
  local visible = opts.rows
  local width = opts.width - (opts.scrollbar and SCROLLBAR or 0)
  local height = visible * M.ROW_HEIGHT
  local chain_left = LABEL_WIDTH
  local chain_right = width - TO_WIDTH

  local rows = {} ---@type BoardRow[]
  ---@type BoardState
  local state = {
    selected = 0,
    unsure = {},
    problem_color = {},
    role_label = function(role)
      return role
    end,
  }
  local offset = 0
  local hover ---@type integer?
  local last_selected = 0
  local last_busy ---@type integer?
  local updating = false
  -- What is drawn in each visible row.
  ---@type table<integer, { row: BoardRow, blocks: { x: number, w: number, mode: integer, block: BoardBlock }[], starts: table<integer, boolean> }>
  local shown = {}

  -- The pool of labels.
  local children = {} ---@type renoise.Views.View[]
  ---@param text_id string
  ---@param font string?
  local function new_text(text_id, font)
    local view = vb:text {
      id = text_id,
      text = "",
      font = font or "normal",
      style = "custom",
      color = COLOR.name,
      visible = false,
    }
    children[#children + 1] = view
    return { view = view, text = "", font = font or "normal" }
  end
  ---Set the text of a label and return its width. A text view only grows,
  ---and a new font makes it grow for the text it still holds. So the view is
  ---emptied and made narrow before it gets the new text.
  ---@param text string
  ---@param font string? Default: the font that the label has.
  local function measure(label, text, font)
    font = font or label.font
    if label.text ~= text or label.font ~= font then
      label.view.visible = true
      label.view.text = ""
      if label.font ~= font then
        label.view.font = font
        label.font = font
      end
      label.view.width = 4
      label.view.text = text
      label.text = text
    end
    return label.view.width
  end
  ---Set a text that may be too long. It is cut until it fits.
  local function fit(label, text, max)
    local w = measure(label, text)
    local length = #text
    while w > max and length > 2 do
      length = math.max(2, math.min(length - 1, math.floor(length * max / w) - 1))
      w = measure(label, text_lib.cut(text, length) .. "..")
    end
    return w
  end
  local function place(label, x, y, color)
    label.view.color = color
    label.view.origin = { x = math.floor(x + 0.5), y = math.floor(y + 0.5) }
    label.view.visible = true
  end
  local function hide(label)
    if label.view.visible then
      label.view.visible = false
    end
  end

  local labels = {}
  for slot = 1, visible do
    local set = {
      name = new_text(("%s_%d_name"):format(id, slot), "bold"),
      role = new_text(("%s_%d_role"):format(id, slot)),
      to = new_text(("%s_%d_to"):format(id, slot)),
      more = new_text(("%s_%d_more"):format(id, slot)),
      solo = new_text(("%s_%d_solo"):format(id, slot), "bold"),
      blocks = {},
    }
    for b = 1, M.MAX_BLOCKS do
      set.blocks[b] = {
        title = new_text(("%s_%d_%d_title"):format(id, slot, b), "bold"),
        detail = new_text(("%s_%d_%d_detail"):format(id, slot, b)),
      }
    end
    labels[slot] = set
  end

  ---True when a row shows its S.
  ---@param slot integer
  ---@return boolean
  local function has_solo(slot)
    local row = rows[offset + slot]
    return row ~= nil
      and row.type ~= "master"
      and state.busy_track == nil
      and (row.soloed or slot == hover or row.track == state.selected)
  end
  local solo_left = width - SOLO - 6
  ---Show or hide the letter of the S. The box around it is drawn in `render`.
  local function label_solo()
    for slot = 1, visible do
      local label = labels[slot].solo
      if has_solo(slot) then
        local w = measure(label, "S")
        local x = solo_left + (SOLO - w) / 2
        local color = rows[offset + slot].soloed and COLOR.solo.text or COLOR.dim
        place(label, x, (slot - 1) * M.ROW_HEIGHT + 8, color)
      else
        hide(label)
      end
    end
  end

  ---Give every visible row its labels and every block its place.
  local function layout()
    for slot = 1, visible do
      local row = rows[offset + slot]
      local set = labels[slot]
      local top = (slot - 1) * M.ROW_HEIGHT
      if not row then
        shown[slot] = nil
        hide(set.name)
        hide(set.role)
        hide(set.to)
        hide(set.more)
        for b = 1, M.MAX_BLOCKS do
          hide(set.blocks[b].title)
          hide(set.blocks[b].detail)
        end
      else
        -- The track's name and what it is.
        local x = 14 + row.depth * 12
        local name_width = fit(set.name, row.name, LABEL_WIDTH - x - 10)
        local selected = row.track == state.selected
        place(set.name, x, top + 8, selected and COLOR.name_selected or COLOR.name)
        local guess = state.unsure[row.track]
        local asking = guess ~= nil
        local role = state.role_label(guess or row.role)
        if role:lower() == row.name:lower() and not asking then
          hide(set.role)
        else
          if asking then
            role = guess and (role .. "?") or "?"
          end
          local role_width = measure(set.role, role)
          if asking and x + name_width + 8 + role_width > LABEL_WIDTH - 6 then
            -- The question must not get lost behind a long name.
            role_width = measure(set.role, "?")
            name_width = fit(set.name, row.name, LABEL_WIDTH - x - 14 - role_width)
          end
          if x + name_width + 8 + role_width <= LABEL_WIDTH - 6 then
            place(set.role, x + name_width + 8, top + 8, asking and COLOR.asking or COLOR.dim)
          else
            hide(set.role)
          end
        end
        fit(set.to, row.to, TO_TEXT)
        place(set.to, chain_right + 16, top + 8, COLOR.dim)

        -- The blocks. When they do not fit, their second line gets short, then
        -- it goes, then the user's own blocks lose their name, then all do.
        local count = math.min(#row.blocks, M.MAX_BLOCKS)
        local sizes = {}
        for b = 1, count do
          local block = row.blocks[b]
          local pair = set.blocks[b]
          local mine = block.kind ~= "yours"
          sizes[b] = {
            title = measure(pair.title, block.title, mine and "bold" or "normal"),
            short = (mine and (block.short or "") ~= "") and measure(pair.detail, block.short) or 0,
            long = (mine and block.detail ~= "") and measure(pair.detail, block.detail) or 0,
          }
        end
        local available = chain_right - chain_left - 2 * GAP
        local mode, widths = 0, {}
        while true do
          local total = GAP * math.max(0, count - 1)
          for b = 1, count do
            local block, size = row.blocks[b], sizes[b]
            local w
            if block.kind == "yours" then
              w = (mode >= 3) and 22 or (size.title + 16)
            elseif mode >= 4 then
              w = PICTURE + 2 * PAD
            else
              local detail = (mode == 0) and size.long or (mode == 1 and size.short or 0)
              w = PAD + PICTURE + 5 + math.max(size.title, detail) + PAD + 2
            end
            widths[b] = w
            total = total + w
          end
          if total <= available or mode == 4 then
            break
          end
          mode = mode + 1
        end
        local placed = {}
        local bx = chain_left + GAP
        local full = false
        for b = 1, M.MAX_BLOCKS do
          local block = row.blocks[b]
          local pair = set.blocks[b]
          full = full or (b <= count and bx + widths[b] > chain_right - 34)
          if b > count or full then
            hide(pair.title)
            hide(pair.detail)
          else
            local colors = colors_of(block)
            if block.kind == "yours" then
              if mode >= 3 then
                hide(pair.title)
              else
                place(pair.title, bx + 8, top + 8, colors.title)
              end
              hide(pair.detail)
            elseif mode >= 4 then
              hide(pair.title)
              hide(pair.detail)
            else
              local text_x = bx + PAD + PICTURE + 5
              local detail = (mode == 0) and block.detail or (mode == 1 and block.short or "")
              if detail and detail ~= "" then
                measure(pair.detail, detail)
                place(pair.title, text_x, top + 2, colors.title)
                place(pair.detail, text_x, top + 14, colors.detail)
              else
                place(pair.title, text_x, top + 8, colors.title)
                hide(pair.detail)
              end
            end
            placed[#placed + 1] = { x = bx, w = widths[b], mode = mode, block = block }
            bx = bx + widths[b] + GAP
          end
        end

        -- Blocks that found no room are counted, so that none goes unnoticed.
        local left_out = #row.blocks - #placed
        if left_out > 0 then
          measure(set.more, ("+%d"):format(left_out))
          place(set.more, bx, top + 8, COLOR.dim)
        else
          hide(set.more)
        end

        -- The lines that tie the members of a group to it start in the middle
        -- of the first member's row.
        local starts = {}
        local previous = rows[offset + slot - 1]
        for level = 1, row.depth do
          starts[level] = previous == nil or previous.depth < level
        end
        shown[slot] = { row = row, blocks = placed, starts = starts }
      end
    end
    label_solo()
  end

  ---@param ctx renoise.Views.Canvas.Context
  local function render(ctx)
    ctx.fill_color = COLOR.back
    ctx:fill_rect(0, 0, width, height)
    for slot = 1, visible do
      local entry = shown[slot]
      local top = (slot - 1) * M.ROW_HEIGHT
      local middle = top + M.ROW_HEIGHT / 2
      ctx.fill_color = COLOR.line
      ctx:fill_rect(0, top + M.ROW_HEIGHT - 1, width, 1)
      if entry then
        local row = entry.row
        if row.track == state.busy_track then
          local pulse = 0.5 + 0.5 * math.sin(self.time * 6)
          ctx.fill_color =
            { COLOR.busy[1], COLOR.busy[2], COLOR.busy[3], math.floor(40 + 50 * pulse) }
          ctx:fill_rect(0, top, width, M.ROW_HEIGHT - 1)
        elseif row.track == state.selected then
          ctx.fill_color = COLOR.selected
          ctx:fill_rect(0, top, width, M.ROW_HEIGHT - 1)
          ctx.fill_color = COLOR.accent
          ctx:fill_rect(0, top, 3, M.ROW_HEIGHT - 1)
        elseif slot == hover then
          ctx.fill_color = COLOR.hover
          ctx:fill_rect(0, top, width, M.ROW_HEIGHT - 1)
        end

        -- Group lines.
        ctx.stroke_color = COLOR.tree
        ctx.line_width = 1
        ctx.line_cap = "butt"
        for level = 1, row.depth do
          local x = 8.5 + (level - 1) * 12
          ctx:begin_path()
          ctx:move_to(x, entry.starts[level] and middle or top)
          ctx:line_to(x, top + M.ROW_HEIGHT)
          ctx:stroke()
        end
        if row.depth > 0 then
          local x = 8.5 + (row.depth - 1) * 12
          ctx:begin_path()
          ctx:move_to(x, middle)
          ctx:line_to(x + 4, middle)
          ctx:stroke()
        end
        if row.type == "group" then
          local x = 8.5 + row.depth * 12
          ctx:begin_path()
          ctx:move_to(x, top)
          ctx:line_to(x, middle)
          ctx:line_to(x + 4, middle)
          ctx:stroke()
        end

        -- The wire, from the track to where its signal goes.
        ctx.stroke_color = COLOR.wire
        ctx.line_width = 1.5
        ctx:begin_path()
        ctx:move_to(chain_left, middle)
        ctx:line_to(chain_right + 6, middle)
        ctx:stroke()
        ctx:begin_path()
        ctx:move_to(chain_right + 2, middle - 4)
        ctx:line_to(chain_right + 7, middle)
        ctx:line_to(chain_right + 2, middle + 4)
        ctx:stroke()
        ctx.fill_color = COLOR.wire
        ctx:begin_path()
        ctx:arc(chain_left, middle, 2.5, 0, math.pi * 2, false)
        ctx:fill()

        if has_solo(slot) then
          rounded(ctx, solo_left + 0.5, middle - SOLO / 2 - 0.5, SOLO, SOLO, 3)
          if row.soloed then
            ctx.fill_color = COLOR.solo.fill
            ctx:fill()
          else
            ctx.stroke_color = COLOR.solo.edge
            ctx.line_width = 1
            ctx:stroke()
          end
        end

        for _, item in ipairs(entry.blocks) do
          local block = item.block
          local colors = colors_of(block)
          if block.kind == "yours" then
            rounded(ctx, item.x, top + 6, item.w, 22, 4)
            ctx.fill_color = colors.fill
            ctx:fill()
            if item.mode >= 3 then
              ctx.fill_color = { colors.title[1], colors.title[2], colors.title[3], 255 }
              for dot = -1, 1 do
                ctx:begin_path()
                ctx:arc(item.x + item.w / 2 + dot * 5, middle, 1.4, 0, math.pi * 2, false)
                ctx:fill()
              end
            end
          else
            rounded(ctx, item.x, top + 3, item.w, 28, 5)
            ctx.fill_color = colors.fill
            ctx:fill()
            if colors.edge then
              rounded(ctx, item.x + 0.5, top + 3.5, item.w - 1, 27, 5)
              ctx.stroke_color = colors.edge
              ctx.line_width = 1.2
              ctx:set_line_dash { 4, 3 }
              ctx:stroke()
              ctx:set_line_dash {}
            end
            if block.hand then
              left_part(ctx, item.x + 1.5, top + 4.5, PICTURE + PAD + 1, 25, 4)
              ctx.fill_color = COLOR.yours.fill
              ctx:fill()
            end
            picture(
              ctx,
              block,
              item.x + PAD,
              top + 8,
              PICTURE,
              18,
              block.hand and COLOR.hand or colors.picture
            )
            -- A dot for each problem of the user that asked for something here.
            local dot_x = item.x + item.w - 5
            for _, problem in ipairs(block.problems or {}) do
              local color = state.problem_color[problem]
              if color then
                ctx:begin_path()
                ctx:arc(dot_x, top + 5.5, 5, 0, math.pi * 2, false)
                ctx.fill_color = COLOR.ring
                ctx:fill()
                ctx:begin_path()
                ctx:arc(dot_x, top + 5.5, 3.6, 0, math.pi * 2, false)
                ctx.fill_color = { color[1], color[2], color[3], 255 }
                ctx:fill()
                dot_x = dot_x - 10
              end
            end
          end
        end
      end
    end
  end

  local function scroll_to(value)
    local max = math.max(0, #rows - visible)
    value = math.max(0, math.min(max, value))
    if value ~= offset then
      offset = value
      layout()
      self.canvas:update()
      local bar = vb.views[id .. "_scroll"] ---@type any
      if bar then
        updating = true
        bar.value = offset
        updating = false
      end
    end
  end

  self.canvas = vb:canvas {
    id = id,
    width = width,
    height = height,
    mode = "plain",
    render = render,
    mouse_events = { "down", "move", "exit", "wheel" },
    mouse_handler = opts.guard(function(event)
      local slot = math.floor(event.position.y / M.ROW_HEIGHT) + 1
      local on_solo = event.position.x >= width - SOLO_ZONE and has_solo(slot)
      if event.type == "exit" then
        if hover then
          hover = nil
          label_solo()
          self.canvas:update()
        end
      elseif event.type == "move" then
        if hover ~= slot then
          hover = slot
          label_solo()
          self.canvas:update()
        end
        local tip = on_solo and "Solo: hear only this track." or ""
        if self.canvas.tooltip ~= tip then
          self.canvas.tooltip = tip
        end
      elseif event.type == "down" then
        local row = rows[offset + slot]
        if row and event.button == "left" then
          if on_solo then
            opts.on_solo(row.track)
          else
            opts.on_select(row.track)
          end
        end
      elseif event.type == "wheel" then
        if event.direction == "up" then
          scroll_to(offset - 1)
        elseif event.direction == "down" then
          scroll_to(offset + 1)
        end
      end
      return nil
    end),
    views = children,
  }

  if opts.scrollbar then
    self.view = vb:row {
      spacing = 2,
      self.canvas,
      vb:scrollbar {
        id = id .. "_scroll",
        width = SCROLLBAR - 2,
        height = height,
        min = 0,
        max = visible,
        pagestep = visible,
        value = 0,
        step = 1,
        notifier = opts.guard(function(value)
          if not updating then
            scroll_to(math.floor(value + 0.5))
          end
        end),
      },
    }
  else
    self.view = self.canvas
  end

  function self.set(new_rows, new_state)
    rows, state = new_rows, new_state
    offset = math.max(0, math.min(offset, math.max(0, #rows - visible)))
    -- Bring the selected track into view when the selection moved, and follow
    -- the track that is rendered.
    local wanted
    if state.busy_track ~= last_busy then
      last_busy = state.busy_track
      wanted = state.busy_track
    end
    if state.selected ~= last_selected then
      last_selected = state.selected
      wanted = wanted or state.selected
    end
    if wanted then
      for position, row in ipairs(rows) do
        if row.track == wanted then
          if position <= offset then
            offset = position - 1
          elseif position > offset + visible then
            offset = position - visible
          end
        end
      end
    end
    local bar = vb.views[id .. "_scroll"] ---@type any
    if bar then
      updating = true
      bar.max = math.max(visible, #rows)
      bar.value = offset
      updating = false
    end
    layout()
    self.canvas:update()
  end

  return self
end

return M
