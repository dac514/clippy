--[[
  What Flat Top says. Pure: no `renoise.*`.

  Every line is hand-written. The mood that goes with a line tells the dialog
  which face to draw (see src/mascot_shape.lua).
]]

local M = {}

---@alias Mood "idle"|"listening"|"asking"|"happy"|"clipped"|"sorry"

---@param n integer
---@param one string
---@param many string
---@return string
local function count(n, one, many)
  return ("%d %s"):format(n, n == 1 and one or many)
end

---@return Mood, string
function M.hello()
  return "idle",
    "Hi, I am Flat Top. I have not heard your song yet. Press Listen and I will measure every track. "
      .. "Until then I only suggest filters, by the book."
end

---@param done integer
---@param total integer
---@param name string
---@return Mood, string
function M.listening(done, total, name)
  return "listening", ("Listening to %s. That is render %d of %d."):format(name, done + 1, total)
end

---@class PlanSummary
---@field listened boolean
---@field clipped integer Samples at full scale on the master.
---@field findings { track: string, label: string, text: string }[]
---@field moves integer Active moves.
---@field tracks integer Tracks with active moves.
---@field asking { name: string, role: string }? A track whose role is a weak guess.
---@field notes string[]

---The line for a fresh plan.
---@param s PlanSummary
---@return Mood, string
function M.plan(s)
  local parts = {}
  local mood = "idle" ---@type Mood
  if not s.listened then
    parts[#parts + 1] = "I have not heard your song yet, so I only suggest filters, by the book."
    if s.moves > 0 then
      parts[#parts + 1] = ("%s on."):format(count(s.moves, "move is", "moves are"))
    end
    parts[#parts + 1] = "Press Listen and I will measure every track."
  elseif s.clipped > 0 then
    mood = "clipped"
    parts[#parts + 1] = ("It looks like your master is clipping. %s full scale."):format(
      count(s.clipped, "sample hits", "samples hit")
    )
    parts[#parts + 1] = "Shall I lower the level and set a limiter?"
    if #s.findings > 1 then
      parts[#parts + 1] = ("I found %s in all."):format(count(#s.findings, "fault", "faults"))
    end
  elseif #s.findings > 0 then
    local first = s.findings[1]
    parts[#parts + 1] = ("It looks like %s has a problem: %s. %s"):format(
      first.track,
      first.label:lower(),
      first.text
    )
    if #s.findings > 1 then
      parts[#parts + 1] = ("I found %s on %s."):format(
        count(#s.findings, "fault", "faults"),
        count(s.tracks, "track", "tracks")
      )
    end
    parts[#parts + 1] = "Press Apply and I will fix what is ticked."
  else
    mood = "happy"
    parts[#parts + 1] =
      "I measured every track and found no faults. Pick a wish, or tell me what is wrong."
  end
  if s.asking then
    if mood ~= "clipped" then
      mood = "asking"
    end
    parts[#parts + 1] = ("Is %s a %s? I could not tell. Please set its role."):format(
      s.asking.name,
      s.asking.role:lower()
    )
  end
  for _, note in ipairs(s.notes) do
    parts[#parts + 1] = note
  end
  return mood, table.concat(parts, " ")
end

---@param label string
---@param advice string
---@param switched integer
---@return Mood, string
function M.complaint(label, advice, switched)
  if switched == 0 then
    return "sorry",
      ('You said "%s". The gist says: %s I found no track where that applies.'):format(
        label,
        advice
      )
  end
  return "idle",
    ('You said "%s". The gist says: %s I switched on %s.'):format(
      label,
      advice,
      count(switched, "move", "moves")
    )
end

---@return Mood, string
function M.not_understood()
  return "sorry",
    "Sorry, I did not understand that. Try one of the buttons, such as Muddy or Harsh."
end

---@return Mood, string
function M.nothing_to_apply()
  return "asking", "Nothing is ticked. Tick a fault or a wish first."
end

---@param report ApplyReport
---@return Mood, string
function M.applied(report)
  local parts = {}
  local devices = report.inserted + report.updated
  if devices == 0 and report.removed > 0 then
    parts[#parts + 1] = ("Done. I removed %s."):format(count(report.removed, "device", "devices"))
  else
    parts[#parts + 1] = ("Done. %s on %s."):format(
      count(devices, "device of mine is", "devices of mine are"),
      count(report.tracks, "track", "tracks")
    )
  end
  if report.dropped > 0 then
    parts[#parts + 1] = ("%s did not fit into the EQ."):format(
      count(report.dropped, "move", "moves")
    )
  end
  parts[#parts + 1] = "Press Check and I will measure the change. A/B lets you compare by ear."
  return "happy", table.concat(parts, " ")
end

---@class CheckSummary
---@field lufs number
---@field peak number
---@field clipped integer
---@field target number
---@field ceiling number
---@field lines string[] Per-move results, most telling first.
---@field adjusting boolean True while the loudness is corrected with another pass.

---@param s CheckSummary
---@return Mood, string
function M.checked(s)
  local parts = {}
  local mood = "happy" ---@type Mood
  parts[#parts + 1] = ("The master is now at %.1f LUFS and peaks at %.1f dB."):format(
    s.lufs,
    s.peak
  )
  if s.clipped > 0 or s.peak > s.ceiling + 0.3 then
    mood = "clipped"
    parts[#parts + 1] = "That is over the ceiling."
  elseif math.abs(s.lufs - s.target) <= 0.7 then
    parts[#parts + 1] = "That is on target."
  else
    parts[#parts + 1] = ("The target is %.1f LUFS."):format(s.target)
  end
  if s.adjusting then
    parts[#parts + 1] = "I am adjusting the limiter and will measure again."
    mood = "listening"
  end
  for i = 1, math.min(2, #s.lines) do
    parts[#parts + 1] = s.lines[i]
  end
  return mood, table.concat(parts, " ")
end

---@return Mood, string
function M.taken_back()
  return "sorry", "Taken back. My devices are as they were before the last Apply."
end

---@param reason string
---@return Mood, string
function M.problem(reason)
  return "sorry", reason
end

---@param bypassed boolean
---@return Mood, string
function M.bypass(bypassed)
  if bypassed then
    return "idle", "My devices are bypassed. This is your mix without me."
  end
  return "happy", "My devices are on again."
end

---@param name string
---@param lufs number
---@return Mood, string
function M.reference(name, lufs)
  return "idle",
    ("I measured %s. It is at %.1f LUFS. I will match the master's tone and loudness to it."):format(
      name,
      lufs
    )
end

return M
