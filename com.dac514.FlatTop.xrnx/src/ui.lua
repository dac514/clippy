--[[
  The main dialog. It shows the state in src/session.lua and calls its
  functions. It holds no logic of its own.

  Lists of changing length (tracks, moves, wishes, chain boxes) are pools of
  rows with fixed ids. A row is filled or hidden on every update, so ids such
  as `move_1_on` stay valid for `just views` and `dev.set`.
]]

local curve_view = require "src.ui.curve"
local devices = require "src.devices"
local gist = require "src.rules.gist"
local mascot_view = require "src.ui.mascot"
local master = require "src.rules.master"
local plan_lib = require "src.plan"
local planner = require "src.planner"

local M = {}

M.TRACK_ROWS = 22
M.CHAIN_SLOTS = 8
M.MOVE_ROWS = 4
M.WISH_SLOTS = 12
M.WISH_COLUMNS = 4
M.CHIPS_PER_ROW = 6

local LEFT_WIDTH = 200
local RIGHT_WIDTH = curve_view.WIDTH
local GAP = 8
local FULL_WIDTH = LEFT_WIDTH + GAP + RIGHT_WIDTH

local COLOR_DEFAULT = { 0, 0, 0 }
local COLOR_SELECTED = { 60, 110, 170 }
local COLOR_CHIP = { 214, 120, 44 }
local COLOR_OWNED = { 196, 110, 40 }
local COLOR_NEW = { 236, 150, 60 }
local COLOR_REMOVED = { 90, 60, 50 }

local BOLDNESS = { "gentle", "book", "bold" }
local RANGES = { "song", "pattern" }

-- Roles that each kind of track can have.
local ROLE_CHOICES = {
  group = { "drums", "bus" },
  send = { "reverb", "send" },
  master = { "master" },
  sequencer = {},
}
for _, role in ipairs(gist.role_order) do
  if role ~= "master" and role ~= "send" and role ~= "reverb" and role ~= "bus" then
    table.insert(ROLE_CHOICES.sequencer, role)
  end
end

---Cut a text that is too long for its place. A text view grows with its
---text and would widen the whole dialog. The full text is in the tooltip.
---@param text string
---@param max integer Characters.
---@return string
local function fit(text, max)
  if #text <= max then
    return text
  end
  return text:sub(1, max - 3) .. "..."
end

---@param list string[]
---@param value string
---@return integer?
local function index_of(list, value)
  for i, item in ipairs(list) do
    if item == value then
      return i
    end
  end
  return nil
end

---The boxes of the chain row: the track's devices as they will be after Apply.
---@param track SongTrack
---@param track_plan TrackPlan
---@return { text: string, color: integer[], tooltip: string }[]
local function chain_boxes(track, track_plan)
  local specs = devices.build(track_plan)
  local wanted, present = {}, {}
  for _, spec in ipairs(specs) do
    wanted[spec.name] = spec
  end
  local boxes, sends, removed = {}, {}, {}
  for _, device in ipairs(track.devices) do
    if device.owned then
      present[device.display_name] = true
      if not wanted[device.display_name] then
        removed[#removed + 1] = {
          text = "- " .. device.display_name,
          color = COLOR_REMOVED,
          tooltip = "Apply removes this device.",
        }
      end
    else
      local box = {
        text = device.display_name,
        color = COLOR_DEFAULT,
        tooltip = "Your device. Flat Top leaves it alone.",
      }
      if device.name:sub(1, 1) == "#" and device.name:find("Send", 1, true) then
        sends[#sends + 1] = box
      else
        -- A send in the middle of the chain is not at the end.
        for _, send in ipairs(sends) do
          boxes[#boxes + 1] = send
        end
        sends = {}
        boxes[#boxes + 1] = box
      end
    end
  end
  for _, spec in ipairs(specs) do
    local lines = {}
    for _, move in ipairs(spec.moves) do
      lines[#lines + 1] = move.label .. ": " .. plan_lib.describe(move)
    end
    local is_new = not present[spec.name]
    boxes[#boxes + 1] = {
      text = (is_new and "+ " or "") .. spec.name,
      color = is_new and COLOR_NEW or COLOR_OWNED,
      tooltip = (is_new and "Apply adds this device.\n" or "This device is in the song.\n")
        .. table.concat(lines, "\n"),
    }
  end
  for _, box in ipairs(removed) do
    boxes[#boxes + 1] = box
  end
  for _, send in ipairs(sends) do
    boxes[#boxes + 1] = send
  end
  return boxes
end

---@param app table The application module (`src/app.lua`).
---@return renoise.ViewBuilder vb, renoise.Views.View root
function M.build(app)
  local vb = renoise.ViewBuilder()
  -- Views by id. Typed loosely, because each id is a different kind of view.
  local views = vb.views ---@type table<string, any>
  local session = app.session
  local S = session.state ---@type Session
  local prefs = app.prefs()
  local updating = false
  local scroll = 0
  local move_scroll = 0
  local shown_track = 0
  local move_ids = {} ---@type string[]
  local wish_ids = {} ---@type string[]
  local role_choices = ROLE_CHOICES.sequencer ---@type string[]
  local update ---@type fun()

  ---Wrap a notifier: errors reach the dev log, and it is silent while the
  ---dialog itself sets values.
  ---@param fn function
  ---@return function
  local function act(fn)
    return app.guard(function(...)
      if not updating then
        fn(...)
      end
    end)
  end

  local face = mascot_view.new(vb, "mascot")
  local curve = curve_view.new(vb, "curve")

  -- Header: the mascot, what it says, and the text field.
  local bubble_width = FULL_WIDTH - mascot_view.WIDTH - GAP
  local header = vb:row {
    spacing = GAP,
    face.view,
    vb:column {
      spacing = 4,
      vb:multiline_text {
        id = "speech",
        width = bubble_width,
        height = mascot_view.HEIGHT - 26,
        style = "border",
        text = S.speech,
      },
      vb:row {
        spacing = 4,
        vb:textfield {
          id = "tell",
          width = bubble_width - 104,
          text = "",
          tooltip = 'Tell Flat Top what is wrong, for example "the kick is muddy". Then press Enter.',
          notifier = act(function(text)
            if text ~= "" then
              session.tell(text)
              updating = true
              views.tell.text = ""
              updating = false
            end
          end),
        },
        vb:button {
          id = "tell_button",
          text = "Tell Flat Top",
          width = 100,
          tooltip = "Type what is wrong in the field and press Enter.",
          notifier = act(function()
            local text = views.tell.text
            if text ~= "" then
              session.tell(text)
              updating = true
              views.tell.text = ""
              updating = false
            end
          end),
        },
      },
    },
  }

  -- Chips: one button for each row of the gist's problem table.
  local chips = vb:column { spacing = 2 }
  local chip_width = math.floor((FULL_WIDTH - (M.CHIPS_PER_ROW - 1) * 2) / M.CHIPS_PER_ROW)
  local chip_row
  for i, problem in ipairs(gist.problems) do
    if (i - 1) % M.CHIPS_PER_ROW == 0 then
      chip_row = vb:row { spacing = 2 }
      chips:add_view(chip_row)
    end
    local scope = (problem.scope == "track") and "\nThis one is about the selected track." or ""
    chip_row:add_view(vb:button {
      id = "chip_" .. problem.id,
      text = problem.label,
      width = chip_width,
      tooltip = problem.text .. scope,
      notifier = act(function()
        session.toggle_complaint(problem.id)
      end),
    })
  end

  -- Left: the tracks.
  local track_list = vb:column { spacing = 1 }
  for row = 1, M.TRACK_ROWS do
    track_list:add_view(vb:button {
      id = "track_" .. row,
      width = LEFT_WIDTH - 16,
      height = 19,
      align = "left",
      text = "",
      notifier = act(function()
        session.select(scroll + row)
      end),
    })
  end
  local left = vb:row {
    spacing = 2,
    track_list,
    vb:scrollbar {
      id = "track_scroll",
      width = 14,
      height = M.TRACK_ROWS * 20,
      min = 0,
      max = M.TRACK_ROWS,
      pagestep = M.TRACK_ROWS,
      value = 0,
      step = 1,
      notifier = act(function(value)
        scroll = math.floor(value + 0.5)
        update()
      end),
    },
  }

  -- Right: the selected track.
  local chain_row =
    vb:row { spacing = 2, vb:text { text = "Chain", width = 40, style = "disabled" } }
  for slot = 1, M.CHAIN_SLOTS do
    chain_row:add_view(vb:button { id = "chain_" .. slot, text = "", height = 18, active = true })
  end
  chain_row:add_view(vb:text { id = "chain_empty", text = "No devices", style = "disabled" })

  -- Each move takes two lines: what it does, and why. Unused rows stay in
  -- place and are left empty, so that the dialog keeps its size.
  local row_height = 18
  local move_width = RIGHT_WIDTH - 18
  local move_list = vb:column { spacing = 0 }
  for row = 1, M.MOVE_ROWS do
    move_list:add_view(vb:column {
      id = "move_" .. row,
      vb:row {
        spacing = 4,
        height = row_height,
        vb:checkbox {
          id = "move_" .. row .. "_on",
          value = false,
          width = row_height,
          height = row_height,
          notifier = act(function(value)
            if move_ids[row] then
              session.switch(S.selected, move_ids[row], value)
            end
          end),
        },
        vb:text {
          id = "move_" .. row .. "_text",
          text = "",
          width = move_width - 26,
          height = row_height,
          font = "bold",
        },
      },
      vb:row {
        height = row_height,
        vb:space { width = 22 },
        vb:text {
          id = "move_" .. row .. "_note",
          text = "",
          width = move_width - 26,
          height = row_height,
          style = "disabled",
        },
      },
    })
  end
  local moves = vb:row {
    spacing = 2,
    move_list,
    vb:scrollbar {
      id = "move_scroll",
      width = 14,
      height = M.MOVE_ROWS * row_height * 2,
      min = 0,
      max = M.MOVE_ROWS,
      pagestep = M.MOVE_ROWS,
      value = 0,
      step = 1,
      notifier = act(function(value)
        move_scroll = math.floor(value + 0.5)
        update()
      end),
    },
  }

  local wish_columns = M.WISH_COLUMNS
  local wish_width = math.floor(RIGHT_WIDTH / wish_columns)
  local wishes = vb:column { spacing = 1 }
  local wish_row
  for slot = 1, M.WISH_SLOTS do
    if (slot - 1) % wish_columns == 0 then
      wish_row = vb:row {}
      wishes:add_view(wish_row)
    end
    wish_row:add_view(vb:row {
      id = "wish_" .. slot,
      width = wish_width,
      height = row_height,
      spacing = 4,
      vb:checkbox {
        id = "wish_" .. slot .. "_on",
        value = false,
        width = row_height,
        height = row_height,
        notifier = act(function(value)
          if wish_ids[slot] then
            session.switch(S.selected, wish_ids[slot], value)
          end
        end),
      },
      vb:text {
        id = "wish_" .. slot .. "_text",
        text = "",
        width = wish_width - 26,
        height = row_height,
      },
    })
  end

  local right = vb:column {
    spacing = 4,
    vb:row {
      spacing = 6,
      vb:text { id = "title", text = "", font = "big", width = 150 },
      vb:popup {
        id = "role",
        width = 130,
        items = { "-" },
        value = 1,
        tooltip = "What this track is. The rules depend on it.",
        notifier = act(function(value)
          if role_choices[value] then
            session.set_role(S.selected, role_choices[value])
          end
        end),
      },
      vb:text { id = "why", text = "", width = RIGHT_WIDTH - 150 - 130 - 12, style = "disabled" },
    },
    chain_row,
    curve.view,
    vb:text {
      id = "legend",
      text = "",
      width = RIGHT_WIDTH,
      style = "disabled",
    },
    vb:text { id = "moves_title", text = "Faults and fixes", font = "bold" },
    moves,
    vb:text { id = "wishes_title", text = "Wishes", font = "bold" },
    wishes,
  }

  -- Footer: settings and actions.
  local target_items = {}
  for _, target in ipairs(master.targets) do
    target_items[#target_items + 1] = target.label
  end
  local footer = vb:column {
    spacing = 6,
    vb:row {
      spacing = 6,
      vb:text { text = "How bold", width = 54 },
      vb:switch {
        id = "boldness",
        width = 230,
        items = { "Gentle", "By the book", "Bold" },
        value = index_of(BOLDNESS, S.boldness) or 2,
        tooltip = "Scales every cut and boost: 60%, 100% or 140% of the gist's values.",
        notifier = act(function(value)
          prefs.boldness.value = BOLDNESS[value]
          session.set_boldness(BOLDNESS[value])
        end),
      },
      vb:text { text = "Loudness", width = 54 },
      vb:popup {
        id = "target",
        width = 150,
        items = target_items,
        value = 1,
        tooltip = "The loudness that the master is brought to. A reference track replaces it.",
        notifier = act(function(value)
          local target = master.targets[value]
          prefs.target.value = target.id
          session.set_target(target.id)
        end),
      },
      vb:popup {
        id = "reference",
        width = FULL_WIDTH - 54 - 230 - 54 - 150 - 24,
        items = { "No reference track" },
        value = 1,
        tooltip = "A finished song that you like. Flat Top matches the master's tone and loudness to it.",
        notifier = act(function(value)
          if value == 2 then
            local path =
              renoise.app():prompt_for_filename_to_read({ "wav" }, "Choose a reference track (WAV)")
            if path ~= "" then
              session.set_reference_file(path)
            end
          elseif value == 3 then
            session.set_reference_sample()
          elseif value == 4 then
            session.clear_reference()
          end
          update()
        end),
      },
    },
    vb:row {
      spacing = 6,
      vb:popup {
        id = "range",
        width = 130,
        items = { "Whole song", "Current pattern" },
        value = index_of(RANGES, S.range) or 1,
        tooltip = "What Listen and Check render.",
        notifier = act(function(value)
          prefs.range.value = RANGES[value]
          session.set_range(RANGES[value])
        end),
      },
      vb:button {
        id = "listen",
        text = "Listen",
        width = 100,
        height = renoise.ViewBuilder.DEFAULT_DIALOG_BUTTON_HEIGHT,
        tooltip = "Render the song and every track, and measure them. Renoise is busy while it renders.",
        notifier = app.guard(function()
          if S.busy then
            session.cancel()
          else
            session.listen()
          end
        end),
      },
      vb:button {
        id = "apply",
        text = "Apply",
        width = 100,
        height = renoise.ViewBuilder.DEFAULT_DIALOG_BUTTON_HEIGHT,
        tooltip = "Put the ticked moves into the song as devices named FT.",
        notifier = act(function()
          session.apply()
        end),
      },
      vb:button {
        id = "check",
        text = "Check",
        width = 100,
        height = renoise.ViewBuilder.DEFAULT_DIALOG_BUTTON_HEIGHT,
        tooltip = "Render again and show the measured change. Sets the limiter until the loudness is on target.",
        notifier = act(function()
          session.check()
        end),
      },
      vb:button {
        id = "ab",
        text = "A/B",
        width = 100,
        height = renoise.ViewBuilder.DEFAULT_DIALOG_BUTTON_HEIGHT,
        tooltip = "Bypass all of Flat Top's devices, or switch them on again, to compare by ear.",
        notifier = act(function()
          session.toggle_bypass()
        end),
      },
      vb:button {
        id = "take_back",
        text = "Take it back",
        width = FULL_WIDTH - 130 - 400 - 30,
        height = renoise.ViewBuilder.DEFAULT_DIALOG_BUTTON_HEIGHT,
        tooltip = "Put Flat Top's devices back as they were before the last Apply.",
        notifier = act(function()
          session.take_back()
        end),
      },
    },
  }

  local root = vb:column {
    id = "root",
    margin = renoise.ViewBuilder.DEFAULT_DIALOG_MARGIN,
    spacing = GAP,
    header,
    chips,
    vb:row { spacing = GAP, left, right },
    footer,
  }

  ---Fill every view from the session state.
  function update()
    local info, plan = S.info, S.plan
    if not info or not plan then
      return
    end
    updating = true
    local busy = S.busy ~= nil

    views.speech.text = S.speech
    face.mood = S.mood

    for _, problem in ipairs(gist.problems) do
      views["chip_" .. problem.id].color = session.has_complaint(problem.id) and COLOR_CHIP
        or COLOR_DEFAULT
    end

    -- Tracks.
    local count = #info.tracks
    scroll = math.max(0, math.min(scroll, math.max(0, count - M.TRACK_ROWS)))
    if S.selected <= scroll then
      scroll = S.selected - 1
    elseif S.selected > scroll + M.TRACK_ROWS then
      scroll = S.selected - M.TRACK_ROWS
    end
    for row = 1, M.TRACK_ROWS do
      local button = views["track_" .. row]
      local track = info.tracks[scroll + row]
      if track then
        local track_plan = plan_lib.find(plan, track.index)
        local active = track_plan and #plan_lib.active(track_plan) or 0
        local mark = "○  "
        if session.is_asking(track.index) then
          mark = "?  "
        elseif active > 0 then
          mark = "●  "
        end
        button.visible = true
        button.text = ("%s%s%s  ·  %s"):format(
          ("      "):rep(track.depth),
          mark,
          track.name,
          planner.role_label(session.role(track.index))
        )
        button.color = (track.index == S.selected) and COLOR_SELECTED or COLOR_DEFAULT
        button.tooltip = (active > 0) and ("%d active moves"):format(active) or "No active moves"
      else
        button.visible = false
      end
    end
    local bar = views.track_scroll
    bar.visible = count > M.TRACK_ROWS
    bar.max = math.max(M.TRACK_ROWS, count)
    bar.value = scroll

    -- The selected track.
    local track = info.tracks[S.selected]
    local track_plan = plan_lib.find(plan, S.selected)
    if track and track_plan then
      local role = session.role(track.index)
      views.title.text = fit(track.name, 18)
      views.title.tooltip = track.name
      role_choices = ROLE_CHOICES[track.type] or ROLE_CHOICES.sequencer
      local labels = {}
      for i, id in ipairs(role_choices) do
        labels[i] = planner.role_label(id)
      end
      views.role.items = labels
      views.role.value = index_of(role_choices, role) or 1
      views.role.active = #role_choices > 1 and not busy
      local guess = S.guesses[track.index]
      local why = guess and guess.why or ""
      if S.chosen[track.index] then
        why = "You set this role."
      end
      views.why.text = fit(why, 32)
      views.why.tooltip = why

      local boxes = chain_boxes(track, track_plan)
      for slot = 1, M.CHAIN_SLOTS do
        local button = views["chain_" .. slot]
        local box = boxes[slot]
        if box and slot == M.CHAIN_SLOTS and #boxes > M.CHAIN_SLOTS then
          box = {
            text = ("+%d more"):format(#boxes - M.CHAIN_SLOTS + 1),
            color = COLOR_DEFAULT,
            tooltip = "",
          }
        end
        if box then
          button.visible = true
          button.text = box.text
          button.color = box.color
          button.tooltip = box.tooltip
        else
          button.visible = false
        end
      end
      views.chain_empty.visible = #boxes == 0

      local before = S.measurements and S.measurements[track.index]
      local after = S.after and S.after[track.index]
      curve.data = {
        before = before,
        after = after,
        reference = (track.type == "master") and S.reference or nil,
        moves = plan_lib.active(track_plan),
      }
      curve.canvas:update()
      local comparison = S.comparisons[track.index]
      local legend = {}
      if before then
        legend[#legend + 1] = "grey: before"
      end
      if after then
        legend[#legend + 1] = "green: after"
      end
      if curve.data.reference then
        legend[#legend + 1] = "dashed: reference"
      end
      legend[#legend + 1] = "orange: EQ of the ticked moves"
      if comparison and comparison.lufs_after > -100 then
        legend[#legend + 1] = ("Check: loudness %s, peak %s"):format(
          plan_lib.db(comparison.loudness),
          plan_lib.db(comparison.peak)
        )
      end
      if track.type == "send" then
        legend = { "Send tracks are not measured. They get rules by the book." }
      elseif not before and plan.listened then
        legend = { "This track was muted or silent, so there is nothing to show." }
      elseif not before then
        legend[#legend + 1] = "Press Listen to see the spectrum."
      end
      views.legend.text = table.concat(legend, "   ")

      -- Moves that are not wishes, then the wishes.
      move_ids, wish_ids = {}, {}
      local listed, wished = {}, {}
      for _, move in ipairs(track_plan.moves) do
        if move.wish then
          wished[#wished + 1] = move
        else
          listed[#listed + 1] = move
        end
      end
      -- What Check measured for each move, by move id.
      local measured = {} ---@type table<string, number>
      for _, entry in ipairs(comparison and comparison.moves or {}) do
        measured[entry.move.id] = entry.measured
      end
      if shown_track ~= track.index then
        shown_track, move_scroll = track.index, 0
      end
      move_scroll = math.max(0, math.min(move_scroll, math.max(0, #listed - M.MOVE_ROWS)))
      for row = 1, M.MOVE_ROWS do
        local move = listed[move_scroll + row]
        local box = views["move_" .. row .. "_on"]
        local text, note_view = views["move_" .. row .. "_text"], views["move_" .. row .. "_note"]
        box.visible = move ~= nil
        if move then
          move_ids[row] = move.id
          box.value = move.on
          box.active = not move.disabled and not busy
          local what = ("%s: %s"):format(move.label, plan_lib.describe(move))
          local note = move.disabled or move.evidence or move.note or move.reason
          if not move.disabled and move.evidence and move.note then
            note = move.note .. " " .. move.evidence
          end
          if measured[move.id] and move.on then
            note = ("Check: measured %s. %s"):format(plan_lib.db(measured[move.id]), note)
          end
          text.text = fit(what, 62)
          note_view.text = fit(note, 76)
          local tip = table.concat({ what, note, move.rule, move.reason }, "\n")
          text.tooltip, note_view.tooltip = tip, tip
        else
          text.text, note_view.text = "", ""
          text.tooltip, note_view.tooltip = "", ""
        end
      end
      if #listed == 0 then
        local empty
        if track.type == "send" then
          empty = "The gist has no rule for this send."
        elseif plan.listened and before then
          empty = "No faults were measured on this track."
        elseif plan.listened then
          empty = "Nothing was measured on this track."
        else
          empty = "Press Listen to look for faults."
        end
        views.move_1_note.text = empty
      end
      local move_bar = views.move_scroll
      move_bar.visible = #listed > M.MOVE_ROWS
      move_bar.max = math.max(M.MOVE_ROWS, #listed)
      move_bar.value = move_scroll

      for slot = 1, M.WISH_SLOTS do
        local move = wished[slot]
        local box, text = views["wish_" .. slot .. "_on"], views["wish_" .. slot .. "_text"]
        box.visible = move ~= nil
        if move then
          wish_ids[slot] = move.id
          box.value = move.on
          box.active = not move.disabled and not busy
          text.text = fit(move.label, 16)
          text.style = move.disabled and "disabled" or "normal"
          local tip = { move.label, plan_lib.describe(move), move.reason }
          if move.disabled then
            tip[#tip + 1] = move.disabled
          elseif move.evidence then
            tip[#tip + 1] = move.evidence
          end
          text.tooltip = table.concat(tip, "\n")
          box.tooltip = text.tooltip
        else
          text.text, text.tooltip = "", ""
        end
      end
      views.wishes_title.text = (#wished > 0) and "Wishes" or ""
    end

    -- Footer.
    views.boldness.value = index_of(BOLDNESS, S.boldness) or 2
    local targets = {}
    for i, target in ipairs(master.targets) do
      targets[i] = target.id
    end
    views.target.value = index_of(targets, S.target) or 1
    views.target.active = S.reference == nil and not busy
    views.range.value = index_of(RANGES, S.range) or 1
    views.range.active = not busy
    if S.reference then
      views.reference.items = {
        "Reference: " .. (S.reference_name or "loaded"),
        "Load another WAV file...",
        "Use the selected sample",
        "Remove the reference",
      }
    else
      views.reference.items =
        { "No reference track", "Load a WAV file...", "Use the selected sample" }
    end
    views.reference.value = 1
    views.reference.active = not busy
    views.listen.text = busy and "Stop" or "Listen"
    views.apply.active = not busy
    views.check.active = not busy and S.measurements ~= nil
    views.take_back.active = not busy
    views.ab.active = not busy
    views.ab.text = session.is_bypassed() and "A/B: off" or "A/B"
    views.ab.color = session.is_bypassed() and COLOR_CHIP or COLOR_DEFAULT
    views.tell.active = not busy
    for _, problem in ipairs(gist.problems) do
      views["chip_" .. problem.id].active = not busy
    end
    updating = false
  end

  session.on_change = app.guard(update)
  update()

  -- The mascot moves a little. The timer stops when the dialog is gone.
  local ticks = 0
  local function animate()
    ticks = ticks + 1
    local entry = app.dialogs.main
    local mine = entry and rawequal(entry.vb, vb)
    if
      (entry and not mine)
      or (mine and not entry.dialog.visible)
      or (not entry and ticks > 20)
    then
      app.reg.stop_timer(animate)
      return
    end
    face.time = face.time + 0.11
    face.view:update()
  end
  app.reg.timer(animate, 110)

  return vb, root
end

return M
