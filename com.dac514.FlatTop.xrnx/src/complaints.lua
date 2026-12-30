--[[
  Matches a typed complaint against the gist's problem table. Pure: no `renoise.*`.

  This is keyword matching, not understanding. "the kick is muddy" gives the
  problem "muddy" for the role "kick". A text that matches nothing gives an
  empty list, and the dialog then shows the chips.
]]

local gist = require "src.rules.gist"
local roles = require "src.roles"

local M = {}

---@class Complaint
---@field problem string Problem id from `gist.problems`.
---@field roles string[]? Only tracks with one of these roles. nil means every track.
---@field track integer? Only this track (for problems with scope "track").

-- Lua patterns, tried on the lower-case text, in this order. A matcher can
-- claim words, so that a later and more general matcher does not fire on
-- them: "the bass is weak" is "bass gets weaker", and not also "thin".
-- `keeps_roles` means that instrument names in the text narrow the complaint.
---@type { problem: string, patterns: string[], claims: string[]?, keeps_roles: boolean? }[]
local MATCHERS = {
  {
    problem = "vocals_hidden",
    patterns = {
      "vocals?.-buried",
      "vocals?.-hidden",
      "vocals?.-lost",
      "vocals?.-hear",
      "vocals?.-front",
      "vocals?.-quiet",
      "vox.-buried",
      "vox.-hear",
      "voice.-hear",
      "voice.-buried",
      "hear.-vocals?",
      "hear.-vox",
      "hear.-voice",
    },
    claims = { "buried", "lost in" },
  },
  {
    problem = "bass_unclear",
    patterns = { "bass.-unclear", "bass.-not clear", "bass.-clarity", "bass.-defin", "hear.-bass" },
  },
  {
    problem = "bass_weak",
    patterns = { "bass.-weak", "bass.-cancel", "bass.-disappear", "bass.-vanish", "less bass" },
    claims = { "weak" },
  },
  { problem = "clangy_hats", patterns = { "clang", "jangl", "clank" } },
  {
    problem = "dull",
    patterns = {
      "dull",
      "dark",
      "lifeless",
      "muffled",
      "not bright",
      "no sparkle",
      "no air",
      "no shimmer",
    },
    claims = { "bright" },
    keeps_roles = true,
  },
  {
    problem = "too_bright",
    patterns = { "bright", "too sharp", "tinny", "too much treble" },
    keeps_roles = true,
  },
  { problem = "muddy", patterns = { "mud", "murky", "woolly", "wooly" }, keeps_roles = true },
  { problem = "boxy", patterns = { "box", "cardboard" }, keeps_roles = true },
  { problem = "boomy", patterns = { "boom" }, keeps_roles = true },
  {
    problem = "rumble",
    patterns = { "rumbl", "low noise", "mic pops?", "plosive" },
    keeps_roles = true,
  },
  {
    problem = "thin",
    patterns = { "thin", "weak", "no body", "hollow", "fuller", "fatter" },
    keeps_roles = true,
  },
  { problem = "no_punch", patterns = { "punch", "impact", "thump" }, keeps_roles = true },
  { problem = "no_attack", patterns = { "attack", "transient", "no click" }, keeps_roles = true },
  {
    problem = "buried",
    patterns = {
      "stand out",
      "stands out",
      "standout",
      "cut through",
      "cuts through",
      "buried",
      "lost in",
    },
    keeps_roles = true,
  },
  { problem = "sibilant", patterns = { "sibilan", "de%-?ess", "ess sounds?", "lisp" } },
  { problem = "tiring", patterns = { "tiring", "fatigu", "tired", "tires" } },
  {
    problem = "harsh",
    patterns = { "harsh", "piercing", "hard edge", "shrill", "hurts" },
    keeps_roles = true,
  },
  { problem = "hissy", patterns = { "hiss" } },
}

---@param text string
---@return string
local function normalise(text)
  local lower = text:lower():gsub("[^%w%-']+", " ")
  return " " .. lower .. " "
end

---Find the problems that a typed text names. The result is empty when the
---text matches nothing.
---@param text string
---@return Complaint[]
function M.parse(text)
  local lower = normalise(text)
  local found = {} ---@type Complaint[]
  local claimed = {} ---@type table<string, boolean>
  local mentioned = roles.mentioned(text)
  for _, matcher in ipairs(MATCHERS) do
    local hit = false
    for _, pattern in ipairs(matcher.patterns) do
      local first, last = lower:find(pattern)
      if first and not claimed[lower:sub(first, last)] then
        hit = true
        break
      end
    end
    if hit then
      local complaint = { problem = matcher.problem } ---@type Complaint
      if matcher.keeps_roles and #mentioned > 0 then
        complaint.roles = mentioned
      end
      found[#found + 1] = complaint
      for _, word in ipairs(matcher.claims or {}) do
        claimed[word] = true
      end
    end
  end
  return found
end

---The label of a problem, for chips and messages.
---@param id string
---@return string
function M.label(id)
  local problem = gist.problem(id)
  return problem and problem.label or id
end

return M
