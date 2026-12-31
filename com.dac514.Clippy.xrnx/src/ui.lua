--[[
  The main dialog. It shows the state in src/session.lua and calls its
  functions. It holds no logic of its own.

  From top to bottom:

  * the three steps of the work, with the current one marked (src/flow.lua),
  * the mascot, what it says, one main button and a few others,
  * the plan: every track with its chain of devices (src/ui/board.lua),
  * the selected track: its spectrum, its changes and the reasons,
  * the settings, which are folded away until the user opens them.

  Lists of changing length are pools of rows with fixed ids. A row is filled
  or emptied on every update, so ids such as `move_1_on` stay valid for
  `just views` and `dev.set`.
]]

local board_view = require "src.ui.board"
local curve_view = require "src.ui.curve"
local flow = require "src.flow"
local mascot_view = require "src.ui.mascot"
local master = require "src.rules.master"
local plan_lib = require "src.plan"
local planner = require "src.planner"
local rulebook = require "src.rules.mix"
local text_lib = require "src.text"

local M = {}

M.MOVE_ROWS = 5
M.OTHER_ACTIONS = 3

local WIDTH = 760
local GAP = 6
local SIDE_WIDTH = WIDTH - curve_view.WIDTH - GAP

-- The buttons share the width of their row. With three or four buttons the
-- main one is this much wider than the others.
local MAIN_WEIGHT = 1.5
local BUTTON_GAP = 4
local RESET_WIDTH = 18
local DOT_WIDTH = 11
local PROBLEM_ROOM = 226 -- for the names of the picked problems
local ROLE_WIDTH = 170
local COMPARE_WIDTH = 146
local CHAR_WIDTH = 6.4 -- of the normal font, on average and rounded up

local COLOR_DEFAULT = { 0, 0, 0 }
local COLOR_MAIN = { 214, 128, 48 }

-- The colours of the problems that the user picked. They are light, so that they
-- show on the orange blocks, and none of them is the yellow of a question mark.
local PROBLEM_COLORS = {
  { 138, 232, 178 },
  { 255, 158, 206 },
  { 200, 176, 255 },
  { 244, 244, 238 },
  { 146, 208, 255 },
}
local DOT = "●"
M.PROBLEM_CHIPS = 4
M.DOTS = 2 -- the most dots that a line in the list of changes shows

local BOLDNESS = { "gentle", "normal", "bold" }
local BOLDNESS_LABELS = { "Gentle", "Normal", "Bold" }
local RANGES = { "busy", "song", "pattern" }
local RANGE_LABELS = { "The busiest part", "The whole song", "The current pattern" }

-- Roles that each kind of track can have. A group is a plain group or a drum
-- group by itself. It can also be any instrument, because a group of layers
-- of one instrument, such as two basses, sounds like that instrument.
local ROLE_CHOICES = {
  group = { "bus" },
  send = { "reverb", "send" },
  master = { "master" },
  sequencer = {},
}
for _, role in ipairs(rulebook.role_order) do
  if role ~= "master" and role ~= "send" and role ~= "reverb" and role ~= "bus" then
    table.insert(ROLE_CHOICES.sequencer, role)
    if role ~= "other" then
      table.insert(ROLE_CHOICES.group, role == "drums" and 2 or #ROLE_CHOICES.group + 1, role)
    end
  end
end

-- A problem is about the whole mix or about one track. The two kinds are
-- offered in different places, so that it is clear what a choice applies to.
local MIX_PROBLEMS, TRACK_PROBLEMS = {}, {} ---@type Problem[], Problem[]
for _, problem in ipairs(rulebook.problems) do
  if problem.scope == "track" then
    TRACK_PROBLEMS[#TRACK_PROBLEMS + 1] = problem
  else
    MIX_PROBLEMS[#MIX_PROBLEMS + 1] = problem
  end
end

-- Marks a choice of a popup that is on. Choosing it again takes it out.
local TICK = "✓ "

-- A text view grows with its text and would widen the whole dialog, so long
-- texts are cut. The full text is in the tooltip.
local fit = text_lib.fit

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
  local move_scroll = 0
  local shown_track = 0
  local move_ids = {} ---@type string[]
  -- What each entry of the "Add to this track" popup does.
  local add_actions = {} ---@type { problem: string?, wish: string? }[]
  local role_choices = ROLE_CHOICES.sequencer ---@type string[]
  local primary_id = "listen" ---@type FlowActionId
  local other_ids = {} ---@type FlowActionId[]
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

  ---@param id FlowActionId?
  local function run(id)
    if id == "listen" then
      session.listen()
    elseif id == "stop" then
      session.cancel()
    elseif id == "apply" then
      session.apply()
    elseif id == "check" then
      session.check()
    elseif id == "bypass" then
      session.toggle_bypass()
    elseif id == "take_back" then
      session.take_back()
    elseif id == "remove" then
      session.remove_all()
    end
  end

  local face = mascot_view.new(vb, "mascot")
  local curve = curve_view.new(vb, "curve")
  local track_count = S.info and #S.info.tracks or board_view.MIN_ROWS
  ---The track is also selected in Renoise, so that its devices show there.
  ---@param track integer
  local function select_in_renoise(track)
    local song = renoise.song()
    if song and track <= #song.tracks and song.selected_track_index ~= track then
      song.selected_track_index = track
    end
  end
  local board = board_view.new(vb, "board", {
    width = WIDTH,
    rows = math.max(board_view.MIN_ROWS, math.min(board_view.MAX_ROWS, track_count)),
    scrollbar = track_count > board_view.MAX_ROWS,
    guard = app.guard,
    on_select = function(track)
      select_in_renoise(track)
      session.select(track)
    end,
    on_solo = function(track)
      select_in_renoise(track)
      session.toggle_solo(track)
    end,
  })

  -- The steps.
  local steps = vb:row { spacing = 8 }
  for i = 1, #flow.STEPS do
    if i > 1 then
      steps:add_view(vb:text { text = ">", style = "disabled" })
    end
    steps:add_view(vb:text { id = "step_" .. i, text = "", font = "bold" })
  end

  -- The mascot, what it says, and what the user can do.
  local bubble_width = WIDTH - mascot_view.WIDTH - GAP
  local actions = vb:row {
    spacing = BUTTON_GAP,
    vb:button {
      id = "primary",
      text = "",
      width = 190,
      height = 26,
      color = COLOR_MAIN,
      notifier = app.guard(function()
        run(primary_id)
      end),
    },
  }
  for slot = 1, M.OTHER_ACTIONS do
    actions:add_view(vb:button {
      id = "other_" .. slot,
      text = "",
      width = 138,
      height = 26,
      visible = false,
      notifier = act(function()
        run(other_ids[slot])
      end),
    })
  end
  -- The problems that the user picked: a dot in the colour that also marks the
  -- blocks, and the name. A click on the name goes to the next track.
  local problem_ids = {} ---@type string[]
  local problem_row = vb:row { spacing = 8 }
  for slot = 1, M.PROBLEM_CHIPS do
    problem_row:add_view(vb:row {
      id = "problem_" .. slot .. "_chip",
      spacing = -2,
      visible = false,
      vb:text {
        id = "problem_" .. slot .. "_dot",
        text = DOT,
        style = "custom",
        color = PROBLEM_COLORS[1],
      },
      vb:link {
        id = "problem_" .. slot,
        text = "",
        notifier = act(function()
          local track = problem_ids[slot] and session.next_track(problem_ids[slot])
          if track then
            select_in_renoise(track)
          end
        end),
      },
    })
  end
  problem_row:add_view(vb:text { id = "problem_more", text = "", style = "disabled" })
  local header = vb:row {
    spacing = GAP,
    face.view,
    vb:column {
      spacing = 4,
      vb:multiline_text {
        id = "speech",
        width = bubble_width,
        height = 58,
        style = "border",
        text = S.speech,
      },
      actions,
      vb:row {
        spacing = 6,
        vb:text { text = "Something sounds wrong in the mix?" },
        vb:popup {
          id = "problem",
          width = 170,
          items = { "Pick a problem..." },
          value = 1,
          tooltip = "Tell me what you hear in the whole mix. I add the usual fixes to the plan.\n"
            .. "Pick the same problem again to take it out.\n"
            .. "For a problem with one track, click the track and use the list under its changes.",
          notifier = act(function(value)
            local problem = MIX_PROBLEMS[value - 1]
            if problem then
              session.toggle_complaint(problem.id)
            else
              update()
            end
          end),
        },
        problem_row,
      },
    },
  }

  -- The selected track: its changes, each with a tick box.
  local row_height = 18
  local move_list = vb:column { spacing = 0 }
  for row = 1, M.MOVE_ROWS do
    move_list:add_view(vb:row {
      id = "move_" .. row,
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
      vb:row {
        id = "move_" .. row .. "_dots",
        visible = false,
        vb:text {
          id = "move_" .. row .. "_dot_1",
          text = DOT,
          style = "custom",
          color = COLOR_DEFAULT,
        },
        vb:text {
          id = "move_" .. row .. "_dot_2",
          text = DOT,
          style = "custom",
          color = COLOR_DEFAULT,
        },
      },
      vb:text {
        id = "move_" .. row .. "_text",
        text = "",
        width = SIDE_WIDTH - row_height - 22,
        height = row_height,
      },
      vb:bitmap {
        id = "move_" .. row .. "_reset",
        bitmap = "Icons/ClippyUndo.png",
        mode = "body_color",
        width = RESET_WIDTH,
        height = row_height,
        visible = false,
        notifier = act(function()
          if move_ids[row] then
            session.reset_move(S.selected, move_ids[row])
          end
        end),
      },
    })
  end
  local side = vb:column {
    spacing = 4,
    vb:row {
      spacing = 4,
      vb:text {
        id = "moves_title",
        text = "Changes on this track",
        font = "bold",
        width = 140,
        height = 20,
      },
      vb:popup {
        id = "wish",
        width = SIDE_WIDTH - 144,
        height = 20,
        items = { "Add to this track..." },
        value = 1,
        visible = false,
        tooltip = "What you want for this track. These are a matter of taste, "
          .. "so I never add them by myself.",
        notifier = act(function(value)
          local action = add_actions[value - 1]
          if action and action.problem then
            session.toggle_complaint(action.problem, S.selected)
          elseif action and action.wish then
            session.switch(S.selected, action.wish, true)
          else
            update()
          end
        end),
      },
    },
    vb:row {
      spacing = 2,
      move_list,
      vb:scrollbar {
        id = "move_scroll",
        width = 14,
        height = M.MOVE_ROWS * row_height,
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
    },
  }

  -- The settings, folded away.
  local target_items = {}
  for _, target in ipairs(master.targets) do
    target_items[#target_items + 1] = target.label
  end
  local settings = vb:row {
    id = "settings",
    visible = false,
    spacing = 6,
    vb:text { text = "Strength" },
    vb:switch {
      id = "boldness",
      width = 150,
      items = BOLDNESS_LABELS,
      value = index_of(BOLDNESS, S.boldness) or 2,
      tooltip = "How strong my cuts and boosts are: 60%, 100% or 140% of the usual amount.",
      notifier = act(function(value)
        prefs.boldness.value = BOLDNESS[value]
        session.set_boldness(BOLDNESS[value])
      end),
    },
    vb:text { text = "Loudness" },
    vb:popup {
      id = "target",
      width = 130,
      items = target_items,
      value = 1,
      tooltip = "How loud the master becomes. A reference track replaces this.",
      notifier = act(function(value)
        local target = master.targets[value]
        prefs.target.value = target.id
        session.set_target(target.id)
      end),
    },
    vb:text { text = "Listen to" },
    vb:popup {
      id = "range",
      width = 125,
      items = RANGE_LABELS,
      value = index_of(RANGES, S.range) or 1,
      tooltip = "What I play when I listen.\n"
        .. "The busiest part is about 30 seconds in which the most tracks play. I mark it in the sequencer.\n"
        .. "The whole song is the most complete and takes the longest.\n"
        .. "The current pattern is the fastest. Pick a full one.",
      notifier = act(function(value)
        prefs.range.value = RANGES[value]
        session.set_range(RANGES[value])
      end),
    },
    vb:popup {
      id = "reference",
      width = 150,
      items = { "No reference track" },
      value = 1,
      tooltip = "A finished song that you like. I match the tone and the loudness of the master to it.",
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
  }

  -- What the selected track is, and the comparison for this track. A stack holds
  -- the button at the right edge, whatever the length of the texts.
  local title_row = vb:stack {
    autosize = false,
    width = WIDTH,
    height = 22,
    views = {
      vb:row {
        spacing = 8,
        vb:text { id = "title", text = "", font = "big" },
        vb:text { id = "is_a", text = "is a" },
        vb:popup {
          id = "role",
          width = ROLE_WIDTH,
          items = { "-" },
          value = 1,
          tooltip = "What this track is. My rules depend on it.\n"
            .. "The first entry is my own choice. Pick it to undo yours.",
          notifier = act(function(value)
            if value == 1 and #role_choices > 1 then
              session.reset_role(S.selected)
              update()
            elseif role_choices[value - 1] then
              session.set_role(S.selected, role_choices[value - 1])
            end
          end),
        },
        vb:text { id = "role_why", text = "", style = "disabled" },
      },
      vb:button {
        id = "track_bypass",
        text = "",
        width = COMPARE_WIDTH,
        height = 20,
        origin = { x = WIDTH - COMPARE_WIDTH, y = 0 },
        visible = false,
        notifier = act(function()
          session.toggle_bypass(S.selected)
        end),
      },
    },
  }

  local root = vb:column {
    id = "root",
    margin = renoise.ViewBuilder.DEFAULT_DIALOG_MARGIN,
    spacing = GAP,
    steps,
    header,
    vb:row {
      spacing = 10,
      vb:text { text = "The plan", font = "big" },
      vb:text { id = "plan_hint", text = "", style = "disabled" },
    },
    board.view,
    title_row,
    vb:row { spacing = GAP, curve.view, side },
    vb:multiline_text {
      id = "reasons",
      width = WIDTH,
      height = 46,
      style = "border",
      text = "",
    },
    vb:row {
      spacing = 8,
      vb:button {
        id = "settings_toggle",
        text = "Settings",
        width = 80,
        notifier = act(function()
          views.settings.visible = not views.settings.visible
          update()
        end),
      },
      vb:text { id = "settings_summary", text = "", style = "disabled" },
    },
    settings,
  }

  ---Fill every view from the session state.
  function update()
    local info, plan = S.info, S.plan
    if not info or not plan then
      return
    end
    updating = true
    local state, rows = session.flow() ---@type FlowState, BoardRow[]
    local stage = flow.stage(state)
    local busy = state.busy ~= nil
    local listened = state.listened

    for i, step in ipairs(flow.steps(stage)) do
      local view = views["step_" .. i]
      -- A text view only grows, so it is made narrow before it gets its text.
      -- Otherwise the gaps between the steps would differ.
      view.width = 4
      view.text = (step.state == "done") and (TICK .. step.name)
        or ("%d %s"):format(step.number, step.name)
      view.style = (step.state == "now") and "strong"
        or (step.state == "done" and "normal" or "disabled")
    end

    views.speech.text = S.speech
    face.mood = S.mood

    local primary, others = flow.actions(state)
    primary_id = primary.id
    views.primary.text = primary.label
    views.primary.tooltip = primary.tooltip
    views.primary.color = busy and COLOR_DEFAULT or COLOR_MAIN
    -- The buttons fill the row, whatever their number. Two buttons share it
    -- half and half. With more, the main one is wider.
    local weight = (#others == 1) and 1 or MAIN_WEIGHT
    local unit = (bubble_width - BUTTON_GAP * #others) / (#others + weight)
    views.primary.width = bubble_width - #others * (math.floor(unit) + BUTTON_GAP)
    other_ids = {}
    for slot = 1, M.OTHER_ACTIONS do
      local button, action = views["other_" .. slot], others[slot]
      button.visible = action ~= nil
      if action then
        other_ids[slot] = action.id
        button.text = action.label
        button.tooltip = action.tooltip
        button.width = math.floor(unit)
      end
    end

    -- What the user said is wrong with the mix.
    local items = { "Pick a problem..." }
    for _, problem in ipairs(MIX_PROBLEMS) do
      local on = session.has_complaint(problem.id)
      items[#items + 1] = (on and TICK or "") .. problem.label
    end
    views.problem.items = items
    views.problem.value = 1
    views.problem.active = listened and not busy
    local problem_color = {} ---@type table<string, integer[]>
    problem_ids = {}
    local picked = session.problems(rows)
    local room, hidden = PROBLEM_ROOM, {}
    for slot = 1, math.max(M.PROBLEM_CHIPS, #picked) do
      local problem = picked[slot]
      local link = views["problem_" .. slot]
      if problem then
        problem_color[problem.id] = PROBLEM_COLORS[problem.color]
      end
      if problem and link and #hidden == 0 then
        link.width = 4 -- it only grows
        link.text = problem.label
        room = room - link.width - 20
      end
      if problem and (not link or #hidden > 0 or room < 0) then
        hidden[#hidden + 1] = problem.label
        problem = nil
      end
      if link then
        views["problem_" .. slot .. "_chip"].visible = problem ~= nil
        if problem then
          problem_ids[slot] = problem.id
          views["problem_" .. slot .. "_dot"].color = PROBLEM_COLORS[problem.color]
          link.tooltip = (#problem.tracks > 0)
              and ("I changed something for this on: %s.\nClick to go to the next one."):format(
                table.concat(problem.tracks, ", ")
              )
            or "I found no track where this applies."
        end
      end
    end
    views.problem_more.text = ""
    views.problem_more.width = 4
    views.problem_more.text = (#hidden > 0) and ("+%d"):format(#hidden) or ""
    views.problem_more.tooltip = table.concat(hidden, ", ")

    -- The plan.
    views.plan_hint.text = flow.hint(state)
    local unsure = session.unsure()
    board.set(rows, {
      selected = S.selected,
      busy_track = S.progress and S.progress.track or nil,
      unsure = unsure,
      problem_color = problem_color,
      role_label = planner.role_label,
    })

    -- The selected track.
    local track = info.tracks[S.selected]
    local track_plan = plan_lib.find(plan, S.selected)
    if track and track_plan then
      local role = session.role(track.index)
      views.title.width = 4 -- a text view only grows, so it is reset first
      views.title.text = fit(track.name, 24)
      views.title.tooltip = track.name
      role_choices = ROLE_CHOICES[track.type] or ROLE_CHOICES.sequencer
      -- The first entry is Clippy's own choice. Picking it undoes the user's.
      local labels = { planner.role_label(session.automatic_role(track.index)) .. " (automatic)" }
      for i, id in ipairs(role_choices) do
        labels[i + 1] = planner.role_label(id)
      end
      local chosen = S.chosen[track.index]
      if #role_choices == 1 then
        labels = { planner.role_label(role) }
      end
      views.role.items = labels
      views.role.value = (chosen and #role_choices > 1)
          and ((index_of(role_choices, chosen) or 0) + 1)
        or 1
      views.role.active = #role_choices > 1 and not busy
      views.is_a.text = (track.type == "master") and "is the" or "is a"
      local guess = S.guesses[track.index]
      local why = guess and guess.why or ""
      if S.chosen[track.index] then
        why = "You set this. Pick the first entry of the list to let me decide again."
      elseif unsure[track.index] then
        why = ('My guess is "%s". %s'):format(planner.role_label(unsure[track.index]), why)
      elseif unsure[track.index] == false then
        why = "I cannot tell, so it gets my general rules. Set it here."
      end
      -- With and without Clippy, for this track only.
      local mine, off = 0, 0
      for _, device in ipairs(track.devices) do
        if device.owned then
          mine = mine + 1
          off = off + (device.active and 0 or 1)
        end
      end
      views.track_bypass.visible = mine > 0
      views.track_bypass.active = not busy
      views.track_bypass.text = (mine == off) and "Hear it with Clippy" or "Hear it without Clippy"
      views.track_bypass.tooltip = "Switch my devices on this track off and on, to compare by ear.\n"
        .. "The button at the top does the same for the whole song."
      local room = WIDTH - ROLE_WIDTH - views.title.width - views.is_a.width - 4 * 8
      if mine > 0 then
        room = room - COMPARE_WIDTH
      end
      views.role_why.width = 4 -- it only grows, too
      views.role_why.text = fit(why, math.max(8, math.floor(room / CHAR_WIDTH)))
      views.role_why.tooltip = why

      local before = S.measurements and S.measurements[track.index]
      local after = S.after and S.after[track.index]
      local active = listened and plan_lib.active(track_plan) or {}
      curve.data = {
        before = before,
        after = after,
        reference = (track.type == "master") and S.reference or nil,
        moves = active,
        proposal = listened and plan_lib.proposal(track_plan) or nil,
      }
      local nothing
      if not listened then
        nothing = "I have not listened to this track yet."
      elseif track.type == "send" then
        nothing = "I do not measure send tracks. They only get standard filters."
      elseif not before or before.silent then
        nothing = "This track was muted or silent when I listened."
      end
      curve.show(nothing)

      -- The changes: what was measured or asked for, then the wishes that
      -- are on. The other wishes wait in the popup.
      move_ids, add_actions = {}, {}
      local listed, wishes = {}, {}
      for _, move in ipairs(listened and track_plan.moves or {}) do
        if not move.wish or move.on or move.hand or move.removed then
          listed[#listed + 1] = move
        elseif not move.disabled then
          wishes[#wishes + 1] = move
        end
      end
      local comparison = S.comparisons[track.index]
      -- What Check measured for each move, by move id.
      local measured = {} ---@type table<string, number>
      for _, entry in ipairs(comparison and comparison.moves or {}) do
        measured[entry.move.id] = entry.measured
      end
      if shown_track ~= track.index then
        shown_track, move_scroll = track.index, 0
      end
      move_scroll = math.max(0, math.min(move_scroll, math.max(0, #listed - M.MOVE_ROWS)))
      -- When one line has a dot, all lines leave room for it, so that the texts
      -- start at the same place.
      local dots_of, most_dots = {}, 0 ---@type table<Move, integer[][]>, integer
      for _, move in ipairs(listed) do
        local colors = {}
        for _, problem in ipairs(move.problems or {}) do
          colors[#colors + 1] = problem_color[problem]
        end
        dots_of[move] = colors
        most_dots = math.max(most_dots, math.min(#colors, M.DOTS))
      end
      for row = 1, M.MOVE_ROWS do
        local move = listed[move_scroll + row]
        local box, text = views["move_" .. row .. "_on"], views["move_" .. row .. "_text"]
        local reset = views["move_" .. row .. "_reset"]
        local touched = move ~= nil and (move.hand or move.removed) or false
        box.visible = move ~= nil
        reset.visible = touched
        reset.active = not busy
        local colors = move and dots_of[move] or {}
        for i = 1, M.DOTS do
          local dot = views["move_" .. row .. "_dot_" .. i]
          dot.visible = i <= most_dots
          dot.text = colors[i] and DOT or ""
          dot.color = colors[i] or COLOR_DEFAULT
        end
        views["move_" .. row .. "_dots"].visible = move ~= nil and most_dots > 0
        -- A text view only grows, so it is emptied before it gets its width.
        text.text = ""
        text.width = SIDE_WIDTH
          - row_height
          - 22
          - (touched and RESET_WIDTH + 4 or 0)
          - (most_dots > 0 and most_dots * DOT_WIDTH + 4 or 0)
        if move then
          move_ids[row] = move.id
          box.value = move.on
          box.active = not move.disabled and not busy
          local what = ("%s: %s"):format(move.label, plan_lib.brief(move))
          text.text = fit(what, 44 - (touched and 4 or 0) - 2 * most_dots)
          text.style = move.on and "normal" or "disabled"
          text.tooltip =
            table.concat({ plan_lib.describe(move), move.reason, move.rule, move.note }, "\n")
          if move.proposal then
            reset.tooltip = "Go back to what I proposed: "
              .. plan_lib.brief(move.proposal)
              .. ".\nThe song changes when you press Apply."
          elseif move.kind == "yours" then
            reset.tooltip = "Take this out. It is not a part of my proposal.\n"
              .. "The song changes when you press Apply."
          else
            reset.tooltip = "Go back to what I proposed.\nThe song changes when you press Apply."
          end
        else
          text.tooltip = ""
        end
      end
      local move_bar = views.move_scroll
      move_bar.visible = #listed > M.MOVE_ROWS
      move_bar.max = math.max(M.MOVE_ROWS, #listed)
      move_bar.value = move_scroll

      -- What can be added: a problem with this track, then the wishes.
      local add_items = {}
      if listened and (track.type == "sequencer" or track.type == "group") then
        for _, problem in ipairs(TRACK_PROBLEMS) do
          local on = session.has_complaint(problem.id, track.index)
          add_items[#add_items + 1] = (on and TICK or "")
            .. "This track is "
            .. problem.label:lower()
          add_actions[#add_actions + 1] = { problem = problem.id }
        end
      end
      for _, move in ipairs(wishes) do
        add_items[#add_items + 1] = fit(("%s: %s"):format(move.label, plan_lib.brief(move)), 46)
        add_actions[#add_actions + 1] = { wish = move.id }
      end
      -- With nothing to add, the list is not shown at all.
      views.wish.visible = #add_items > 0
      table.insert(add_items, 1, "Add to this track...")
      views.wish.items = add_items
      views.wish.value = 1
      views.wish.active = not busy

      -- The reasons, as sentences.
      local reasons = {}
      if nothing then
        reasons[#reasons + 1] = nothing
      end
      for _, move in ipairs(listed) do
        if move.removed then
          reasons[#reasons + 1] = ("%s: You removed this in Renoise. Tick it to put it back."):format(
            move.label
          )
        elseif move.on then
          local why_move = move.evidence or move.reason
          if move.kind == "yours" then
            why_move = move.reason
          elseif move.hand and move.proposal then
            why_move = ("You set this in Renoise. My proposal was to %s."):format(
              plan_lib.brief(move.proposal)
            )
          elseif move.evidence and move.note then
            why_move = move.note .. " " .. move.evidence
          elseif move.note then
            why_move = move.reason .. " " .. move.note
          end
          if measured[move.id] then
            why_move = ("%s Check: I measured %s."):format(why_move, plan_lib.db(measured[move.id]))
          end
          reasons[#reasons + 1] = ("%s: %s"):format(move.label, why_move)
        end
      end
      if comparison and comparison.lufs_after > -100 then
        reasons[#reasons + 1] = ("Check: the loudness changed by %s and the peak by %s."):format(
          plan_lib.db(comparison.loudness),
          plan_lib.db(comparison.peak)
        )
      end
      if #reasons == 0 then
        reasons[1] = (#listed > 0) and "No change is ticked on this track."
          or "I found no faults on this track."
      end
      views.reasons.text = table.concat(reasons, "\n")
    end

    -- Settings.
    views.boldness.value = index_of(BOLDNESS, S.boldness) or 2
    local targets = {}
    for i, target in ipairs(master.targets) do
      targets[i] = target.id
    end
    local target_index = index_of(targets, S.target) or 1
    views.target.value = target_index
    views.target.active = S.reference == nil and not busy
    views.range.value = index_of(RANGES, S.range) or 1
    views.range.active = not busy
    if S.reference then
      views.reference.items = {
        fit("Reference: " .. (S.reference_name or "loaded"), 28),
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
    views.boldness.active = not busy
    views.settings_toggle.text = views.settings.visible and "Hide settings" or "Settings"
    views.settings_summary.text = ("%s strength.   Loudness: %s.   I listen to %s.   %s"):format(
      BOLDNESS_LABELS[index_of(BOLDNESS, S.boldness) or 2],
      S.reference and "as the reference" or master.targets[target_index].label,
      RANGE_LABELS[index_of(RANGES, S.range) or 1]:lower(),
      S.reference and fit("Reference: " .. (S.reference_name or "loaded") .. ".", 40)
        or "No reference track."
    )
    updating = false
  end

  session.on_change = app.guard(update)
  update()

  -- The mascot moves a little, and the track that is rendered pulses. The
  -- timer stops when the dialog is gone.
  --
  -- Renoise freezes its whole window around every render, while it stops and
  -- starts the audio device, and no timer runs then. So while Clippy listens,
  -- every tick between two renders draws a frame. At rest every second tick
  -- is enough.
  local TICK_MS = 55
  local ticks = 0
  -- About twice a second, look for changes that the user made in Renoise.
  local SYNC_TICKS = 9
  local can_sync = true
  local animate ---@type fun()
  ---@return boolean go_on
  local function frame()
    ticks = ticks + 1
    local entry = app.dialogs.main
    local mine = entry and rawequal(entry.vb, vb)
    if
      (entry and not mine)
      or (mine and not entry.dialog.visible)
      or (not entry and ticks > 40)
    then
      return false
    end
    face.time = face.time + TICK_MS / 1000
    if can_sync and mine and not S.busy and ticks % SYNC_TICKS == 0 then
      local ok, problem = pcall(session.sync)
      if not ok then
        can_sync = false -- an error on every tick helps nobody
        app.log_sink("error", "looking at the song failed: " .. tostring(problem))
      end
    end
    if S.busy then
      face.view:update()
      board.time = face.time
      board.canvas:update()
    elseif ticks % 2 == 0 then
      face.view:update()
    end
    return true
  end
  -- An error in a timer would show a popup on every tick, so the animation
  -- stops for good at the first one.
  function animate()
    local ok, result = pcall(frame)
    if not ok then
      app.log_sink("error", "the animation stopped: " .. tostring(result))
    end
    if not ok or not result then
      app.reg.stop_timer(animate)
    end
  end
  app.reg.timer(animate, TICK_MS)

  return vb, root
end

return M
