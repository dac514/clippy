--[[
  Where the user is in the work, and what they can do next. Pure: no `renoise.*`.

  The work has three steps: Listen, Review and apply, Check. The dialog shows
  them as a header and offers one main action at a time, so that the next
  thing to do is always clear. The other actions are few and come after it.
]]

local M = {}

---@alias Stage "start"|"listening"|"plan"|"applied"|"checking"|"checked"

---@class FlowState
---@field busy "listening"|"checking"|nil
---@field listened boolean The song was measured.
---@field moves integer Active moves in the plan.
---@field in_song integer Clippy's devices in the song.
---@field pending boolean Apply would change the song.
---@field checked boolean The result of the last Apply was measured.
---@field history integer Applies that can be taken back.
---@field bypassed boolean All of Clippy's devices are switched off.
---@field hand boolean? The user changed some of Clippy's devices in Renoise.

---@alias FlowActionId "listen"|"stop"|"apply"|"check"|"bypass"|"take_back"|"remove"

---@class FlowAction
---@field id FlowActionId
---@field label string
---@field tooltip string

M.STEPS = { "Listen", "Review and apply", "Check" }

---@param s FlowState
---@return Stage
function M.stage(s)
  if s.busy == "listening" then
    return "listening"
  elseif s.busy == "checking" then
    return "checking"
  elseif not s.listened then
    return "start"
  elseif s.pending or s.in_song == 0 then
    return "plan"
  end
  return s.checked and "checked" or "applied"
end

---@param stage Stage
---@return integer current The step to do now, 1 to 3.
---@return integer done The number of finished steps.
function M.step(stage)
  if stage == "start" or stage == "listening" then
    return 1, 0
  elseif stage == "plan" then
    return 2, 1
  elseif stage == "checked" then
    return 3, 3
  end
  return 3, 2
end

---The line above the plan. It says what the blocks mean at this moment.
---@param s FlowState
---@return string
function M.hint(s)
  local stage = M.stage(s)
  if stage == "start" then
    return "These are your tracks and their devices. I add nothing before I have listened."
  elseif stage == "listening" or stage == "checking" then
    return "I am listening to the track that is lit."
  elseif stage == "plan" and s.in_song == 0 then
    return "Grey blocks are your devices. Orange blocks are what I would add. Click a track to see why."
  elseif stage == "plan" then
    return "Dashed blocks are changes that are not in your song yet. Press Apply the changes."
  end
  if s.hand then
    return "Orange blocks are my devices in your song. A grey picture means that you changed the settings."
  end
  return ("Orange blocks are my devices in your song. Click a track to see what %s."):format(
    stage == "checked" and "changed" or "they do"
  )
end

---The header line: one entry for each step.
---@param stage Stage
---@return { number: integer, name: string, state: "done"|"now"|"later" }[]
function M.steps(stage)
  local current, done = M.step(stage)
  local out = {}
  for i, name in ipairs(M.STEPS) do
    local state = "later"
    if i <= done then
      state = "done"
    elseif i == current then
      state = "now"
    end
    out[i] = { number = i, name = name, state = state }
  end
  return out
end

---@type table<string, FlowAction>
local ACTIONS = {
  listen = {
    id = "listen",
    label = "Listen to my song",
    tooltip = "I play the song to myself, track by track, and measure it.\n"
      .. "Renoise is busy while I do that. Nothing in your song changes.",
  },
  listen_again = {
    id = "listen",
    label = "Listen again",
    tooltip = "Measure the song again, for example after you changed it.",
  },
  stop = { id = "stop", label = "Stop", tooltip = "Stop listening." },
  apply = {
    id = "apply",
    label = "Apply the plan",
    tooltip = "Put the devices of the plan into the song. Their names start with Clippy.\n"
      .. "Your own devices stay as they are.",
  },
  apply_changes = {
    id = "apply",
    label = "Apply the changes",
    tooltip = "Bring my devices in the song up to date with the plan.",
  },
  check = {
    id = "check",
    label = "Check the result",
    tooltip = "I listen again with my devices and measure what changed.\n"
      .. "On the master I set the limiter until the loudness is on target.",
  },
  bypass = {
    id = "bypass",
    label = "Hear it without Clippy",
    tooltip = "Switch all of my devices off, so that you can compare by ear.",
  },
  bypass_off = {
    id = "bypass",
    label = "Hear it with Clippy",
    tooltip = "Switch all of my devices on again.",
  },
  take_back = {
    id = "take_back",
    label = "Take it back",
    tooltip = "Put my devices back as they were before the last Apply.",
  },
  remove = {
    id = "remove",
    label = "Remove my devices",
    tooltip = "Remove every device of mine from the song.",
  },
}

---The main action and the other actions for a state.
---@param s FlowState
---@return FlowAction primary
---@return FlowAction[] others At most three.
function M.actions(s)
  local stage = M.stage(s)
  if stage == "listening" or stage == "checking" then
    return ACTIONS.stop, {}
  end
  local undo
  if s.history > 0 then
    undo = ACTIONS.take_back
  elseif s.in_song > 0 then
    undo = ACTIONS.remove
  end
  local compare
  if s.in_song > 0 then
    compare = s.bypassed and ACTIONS.bypass_off or ACTIONS.bypass
  end
  if stage == "start" then
    return ACTIONS.listen, { compare, undo }
  end
  local others = {}
  local primary
  if stage == "plan" then
    if s.moves > 0 or s.in_song > 0 then
      primary = (s.in_song > 0) and ACTIONS.apply_changes or ACTIONS.apply
      others = { ACTIONS.listen_again }
    else
      primary = ACTIONS.listen_again
    end
    others[#others + 1] = compare
    others[#others + 1] = undo
  elseif stage == "applied" then
    primary = ACTIONS.check
    others = { compare, undo, ACTIONS.listen_again }
  else -- checked
    primary = compare or ACTIONS.listen_again
    others = { undo }
    if compare then
      others[#others + 1] = ACTIONS.listen_again
    end
  end
  -- `others` may have holes where an action was not available.
  local list = {}
  for i = 1, 3 do
    if others[i] then
      list[#list + 1] = others[i]
    end
  end
  return primary, list
end

return M
