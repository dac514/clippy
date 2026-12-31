--[[
  Tests for the steps of the work and the actions that the dialog offers.
]]

local t = require "tests.helper"
local flow = require "src.flow"

---A flow state for tests. Fields that are not given describe a fresh session.
---@param fields table
---@return FlowState
local function state(fields)
  ---@type FlowState
  local s = {
    listened = false,
    moves = 0,
    in_song = 0,
    pending = false,
    checked = false,
    history = 0,
    bypassed = false,
  }
  for key, value in pairs(fields) do
    s[key] = value
  end
  return s
end

---@param list FlowAction[]
---@return string ids The ids, with a space between them.
local function ids(list)
  local out = {}
  for i, action in ipairs(list) do
    out[i] = action.id
  end
  return table.concat(out, " ")
end

do -- A fresh session: one thing to do.
  local s = state {}
  t.eq(flow.stage(s), "start", "start: nothing was measured")
  local primary, others = flow.actions(s)
  t.eq(primary.id, "listen", "start: the main action is Listen")
  t.eq(#others, 0, "start: and there is no other action")
  local current, done = flow.step "start"
  t.eq(current, 1, "start: step 1")
  t.eq(done, 0, "start: nothing is done")
end

do -- Devices from an earlier session can be compared and removed at once.
  local primary, others = flow.actions(state { in_song = 4 })
  t.eq(primary.id, "listen", "old devices: Listen comes first")
  t.eq(ids(others), "bypass remove", "old devices: compare and remove")
end

do -- While it listens or checks, only Stop is there.
  for _, busy in ipairs { "listening", "checking" } do
    local s = state { busy = busy, listened = true, moves = 3, pending = true, history = 2 }
    t.eq(flow.stage(s), busy, busy .. ": the stage is the busy state")
    local primary, others = flow.actions(s)
    t.eq(primary.id, "stop", busy .. ": the main action is Stop")
    t.eq(#others, 0, busy .. ": nothing else")
  end
  t.eq((flow.step "listening"), 1, "listening: still step 1")
  t.eq((flow.step "checking"), 3, "checking: step 3")
end

do -- A plan that is not in the song yet.
  local s = state { listened = true, moves = 5, pending = true }
  t.eq(flow.stage(s), "plan", "plan: there is something to apply")
  local primary, others = flow.actions(s)
  t.eq(primary.id, "apply", "plan: the main action is Apply")
  t.eq(primary.label, "Apply the plan", "plan: the first Apply applies the plan")
  t.eq(ids(others), "listen", "plan: Listen again is the only other action")
  local current, done = flow.step "plan"
  t.eq(current, 2, "plan: step 2")
  t.eq(done, 1, "plan: Listen is done")
end

do -- A plan without anything to apply.
  local s = state { listened = true }
  t.eq(flow.stage(s), "plan", "empty plan: still the plan stage")
  local primary, others = flow.actions(s)
  t.eq(primary.id, "listen", "empty plan: the main action is Listen again")
  t.eq(#others, 0, "empty plan: nothing else")
end

do -- The plan changed after an Apply.
  local s = state { listened = true, moves = 5, in_song = 4, pending = true, history = 1 }
  t.eq(flow.stage(s), "plan", "changed plan: back to the plan stage")
  local primary, others = flow.actions(s)
  t.eq(primary.label, "Apply the changes", "changed plan: Apply brings the song up to date")
  t.eq(ids(others), "listen bypass take_back", "changed plan: the other actions")
end

do -- Unticking everything after an Apply still needs an Apply, to remove the devices.
  local s = state { listened = true, moves = 0, in_song = 4, pending = true, history = 1 }
  t.eq((flow.actions(s)).id, "apply", "emptied plan: Apply removes the devices")
end

do -- Applied, not checked.
  local s = state { listened = true, moves = 5, in_song = 4, history = 1 }
  t.eq(flow.stage(s), "applied", "applied: the song is up to date")
  local primary, others = flow.actions(s)
  t.eq(primary.id, "check", "applied: the main action is Check")
  t.eq(ids(others), "bypass take_back listen", "applied: the other actions")
  t.eq(others[1].label, "Hear it without Clippy", "applied: compare switches the devices off")
  local current, done = flow.step "applied"
  t.eq(current, 3, "applied: step 3")
  t.eq(done, 2, "applied: two steps are done")
end

do -- Checked: compare by ear.
  local s = state { listened = true, moves = 5, in_song = 4, history = 1, checked = true }
  t.eq(flow.stage(s), "checked", "checked: all steps are done")
  local primary, others = flow.actions(s)
  t.eq(primary.id, "bypass", "checked: the main action is the comparison")
  t.eq(ids(others), "take_back listen", "checked: the other actions")
  s.bypassed = true
  t.eq((flow.actions(s)).label, "Hear it with Clippy", "checked: the label follows the state")
  local _, done = flow.step "checked"
  t.eq(done, 3, "checked: three steps are done")
end

do -- Never more than three other actions, and never a hole in the list.
  for _, s in ipairs {
    state { listened = true, moves = 5, in_song = 4, pending = true, history = 3, bypassed = true },
    state { listened = true, moves = 5, in_song = 4, history = 3, checked = true },
    state { in_song = 2, history = 1 },
  } do
    local _, others = flow.actions(s)
    t.check(#others <= 3, "actions: at most three others")
    for i = 1, #others do
      t.check(others[i] ~= nil and others[i].label ~= "", "actions: no hole in the list")
    end
  end
end

do -- The line above the plan.
  local fresh = state { listened = true, moves = 5, pending = true }
  t.check(flow.hint(fresh):find "would add" ~= nil, "hint: a first plan explains the colours")
  local again = state { listened = true, moves = 5, in_song = 4, pending = true, history = 1 }
  t.check(flow.hint(again):find "Dashed" ~= nil, "hint: a changed plan explains the dashed blocks")
  local done = state { listened = true, moves = 5, in_song = 4, history = 1 }
  t.check(flow.hint(done):find "they do" ~= nil, "hint: after Apply")
  done.checked = true
  t.check(flow.hint(done):find "changed" ~= nil, "hint: after Check")
  done.hand = true
  t.check(flow.hint(done):find "grey picture" ~= nil, "hint: the user's own settings are explained")
end

do -- The header.
  local steps = flow.steps "plan"
  t.eq(#steps, 3, "steps: three steps")
  t.eq(steps[1].state, "done", "steps: Listen is done")
  t.eq(steps[2].state, "now", "steps: Review and apply is now")
  t.eq(steps[3].state, "later", "steps: Check comes later")
  t.eq(steps[2].number, 2, "steps: a step has its number")
  t.eq(steps[2].name, "Review and apply", "steps: and its name")
  steps = flow.steps "checked"
  t.eq(steps[3].state, "done", "steps: at the end all are done")
  steps = flow.steps "start"
  t.eq(steps[1].state, "now", "steps: at the start Listen is now")
end

t.done()
