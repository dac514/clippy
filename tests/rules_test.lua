--[[
  Checks the rule book itself: every rule is complete, and every reference
  points at something that exists. A mistake in a rule shows here with a
  sentence that says what to fix. See docs/rules.md.
]]

local t = require "tests.helper"
local rulebook = require "src.rules.mix"
local master = require "src.rules.master"
local roles = require "src.roles"
local planner = require "src.planner"
local measure = require "src.dsp.measure"

local SHAPES = {
  bell = true,
  highpass = true,
  low_shelf = true,
  high_shelf = true,
  compressor = true,
  reverb = true,
  mono = true,
}
local DETECTS = { excess = true, peak = true, low = true, stereo = true }

---Check one rule. `where` names it in the messages.
---@param where string
---@param rule Rule
local function check_rule(where, rule)
  t.check(type(rule.id) == "string" and rule.id ~= "", where .. " has an id")
  t.check(type(rule.label) == "string" and rule.label ~= "", where .. " has a label")
  t.check(#(rule.label or "") <= 20, where .. " has a label of at most 20 letters")
  t.check(rule.kind == "fault" or rule.kind == "wish", where .. ' is a "fault" or a "wish"')
  t.check(SHAPES[rule.shape] == true, where .. " has a known shape")
  t.check(type(rule.text) == "string" and rule.text ~= "", where .. " has its advice")
  if rule.kind == "fault" then
    t.check(DETECTS[rule.detect] == true, where .. " says how it is measured")
    t.check(type(rule.threshold) == "number", where .. " has a threshold")
  else
    t.check(rule.detect == nil, where .. " is a wish, so it is not measured")
  end
  if rule.shape == "bell" or rule.shape == "low_shelf" or rule.shape == "high_shelf" then
    t.check(type(rule.freq) == "number", where .. " has a frequency")
    t.check(type(rule.gain) == "number" and rule.gain ~= 0, where .. " has a gain")
    t.check(math.abs(rule.gain or 0) <= 12, where .. " has a gain within 12 dB")
  end
  if rule.shape == "bell" then
    t.check(type(rule.q) == "number" and rule.q > 0, where .. " has a Q")
  end
  if rule.shape == "highpass" then
    t.check(type(rule.freq) == "number", where .. " has a frequency")
    t.check(rule.detect == "low" or rule.kind == "wish", where .. ' is detected with "low"')
  end
  if rule.shape == "compressor" then
    t.check((rule.ratio or 0) > 1, where .. " has a ratio above 1")
  end
  if rule.detect == "stereo" then
    t.check(
      (rule.threshold or -1) >= 0 and rule.threshold <= 1,
      where .. " has a threshold from 0 to 1"
    )
  end
  if rule.freq then
    t.check(rule.freq >= 16 and rule.freq <= 20000, where .. " has a frequency that can be heard")
  end
  if rule.range then
    local lo, hi = rule.range[1], rule.range[2]
    t.check(
      type(lo) == "number" and type(hi) == "number" and lo < hi,
      where .. " has a range from low to high"
    )
    if rule.freq and lo and hi then
      t.check(rule.freq >= lo and rule.freq <= hi, where .. " has its frequency inside its range")
    end
  end
  if rule.max_cut then
    t.check(rule.max_cut > 0 and rule.max_cut <= 12, where .. " has a max_cut from 0 to 12 dB")
  end
end

-- The kinds of track ----------------------------------------------------------

do
  for _, role in ipairs(rulebook.role_order) do
    local entry = rulebook.roles[role]
    t.check(entry ~= nil, "role_order: " .. role .. " is a role")
    if entry then
      t.check(
        type(entry.label) == "string" and entry.label ~= "",
        "role " .. role .. " has a label"
      )
      t.check(
        type(entry.section) == "string" and entry.section ~= "",
        "role " .. role .. " has a section"
      )
      local seen = {}
      for _, rule in ipairs(entry.rules) do
        t.check(not seen[rule.id], ("role %s: rule id %s is unique"):format(role, rule.id))
        seen[rule.id] = true
        check_rule(("role %s: %s %s"):format(role, rule.kind or "rule", rule.id or "?"), rule)
      end
    end
  end
  local count = 0
  for _ in pairs(rulebook.roles) do
    count = count + 1
  end
  t.eq(count, #rulebook.role_order, "role_order: lists every role once")
  for id, rule in pairs(rulebook.generic) do
    t.eq(rule.id, id, "generic rule " .. id .. " has its key as its id")
    check_rule("generic rule " .. id, rule)
  end
  for _, role in ipairs { "other", "bus", "send", "master" } do
    t.check(
      rulebook.roles[role] ~= nil,
      "role " .. role .. " exists, because the tool relies on it"
    )
  end
  t.check(roles.is_drum "kick" and not roles.is_drum "vocal", "is_drum: knows a drum from a voice")
end

-- The problems ----------------------------------------------------------------

do
  local ids = {}
  for _, problem in ipairs(rulebook.problems) do
    local where = "problem " .. tostring(problem.id)
    t.check(type(problem.id) == "string" and not ids[problem.id], where .. " has an id of its own")
    ids[problem.id] = true
    t.check(type(problem.label) == "string" and problem.label ~= "", where .. " has a label")
    t.check(#(problem.label or "") <= 20, where .. " has a label of at most 20 letters")
    t.check(
      problem.scope == "mix" or problem.scope == "track",
      where .. ' has the scope "mix" or "track"'
    )
    t.check(type(problem.text) == "string" and problem.text ~= "", where .. " has its advice")
    t.check(
      problem.remedies ~= nil or problem.generic ~= nil or problem.special ~= nil,
      where .. " does something: remedies, generic or special"
    )
    for role, list in pairs(problem.remedies or {}) do
      t.check(rulebook.roles[role] ~= nil, ("%s: role %s exists"):format(where, role))
      for _, id in ipairs(list) do
        t.check(rulebook.rule(role, id) ~= nil, ("%s: rule %s.%s exists"):format(where, role, id))
      end
    end
    for _, id in ipairs(problem.generic or {}) do
      t.check(rulebook.generic[id] ~= nil, ("%s: generic rule %s exists"):format(where, id))
    end
    for role in pairs(problem.generic_except or {}) do
      t.check(
        rulebook.roles[role] ~= nil,
        ("%s: generic_except names the role %s"):format(where, role)
      )
    end
  end
  t.check(#rulebook.problems > 0, "problems: there is at least one")
end

-- The loudness targets --------------------------------------------------------

do
  local ids = {}
  for i, target in ipairs(master.targets) do
    local where = "loudness target " .. tostring(target.id or i)
    t.check(type(target.id) == "string" and not ids[target.id], where .. " has an id of its own")
    ids[target.id] = true
    t.check(type(target.label) == "string" and target.label ~= "", where .. " has a label")
    t.check(
      type(target.lufs) == "number" and target.lufs <= -5 and target.lufs >= -30,
      where .. " is between -30 and -5 LUFS"
    )
  end
  t.check(#master.targets > 0, "loudness targets: there is at least one")
  t.eq(
    master.target("no such id").id,
    master.targets[1].id,
    "an unknown target gives the first one"
  )
  t.check(master.CEILING_DB < 0, "the peak ceiling is below full scale")
end

-- A rule's own limit on its cut -----------------------------------------------

do
  -- A kick with far too much around 300 Hz: the cut would be 6 dB.
  local muddy = measure.from_curve(function(freq)
    return (freq >= 250 and freq <= 420) and -10 or -30
  end)
  ---@type SongInfo
  local info = {
    bpm = 120,
    tracks = {
      {
        index = 1,
        name = "Kick",
        type = "sequencer",
        depth = 0,
        instruments = {},
        samples = {},
        has_reverb = false,
        devices = {},
      },
    },
  }
  ---@param boldness number?
  local function mud_cut(boldness)
    local plan =
      planner.build(info, { roles = { "kick" }, measurements = { muddy }, boldness = boldness })
    for _, move in ipairs(plan.tracks[1].moves) do
      if move.id == "mud" then
        return move
      end
    end
  end
  local mud_rule = assert(rulebook.rule("kick", "mud"))
  local before = mud_cut()
  t.check(before and before.on and before.gain <= -5.9, "max_cut: without it the cut goes to 6 dB")
  mud_rule.max_cut = 4
  local limited = mud_cut()
  mud_rule.max_cut = nil
  t.check(limited and limited.on, "max_cut: the fault is still found")
  t.eq(limited and limited.gain, -4, "max_cut: the cut stops at the rule's own limit")

  -- Bold strength makes cuts stronger, but never past their limit.
  local bold = mud_cut(planner.BOLDNESS.bold)
  t.eq(bold and bold.gain, -6, "max_cut: at Bold a measured cut still stops at 6 dB")
  mud_rule.max_cut = 4
  local bold_limited = mud_cut(planner.BOLDNESS.bold)
  mud_rule.max_cut = nil
  t.eq(bold_limited and bold_limited.gain, -4, "max_cut: and at the rule's own limit")
  local gentle = mud_cut(planner.BOLDNESS.gentle)
  t.check(
    gentle and gentle.gain > -4 and gentle.gain < -3,
    "max_cut: Gentle still makes the cut smaller"
  )
end

t.done()
