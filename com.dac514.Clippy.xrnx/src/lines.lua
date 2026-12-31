--[[
  What Clippy says. Pure: no `renoise.*`.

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
    "Hi, I am Clippy. I can listen to your song and look for faults in the mix. "
      .. "Nothing in your song changes until you say so."
end

---The song holds notes from an earlier session.
---@return Mood, string
function M.welcome_back()
  return "idle",
    "Welcome back. I remember what I put into this song and what you changed. "
      .. "Let me listen, then I can show you the plan."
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
---@field asking { name: string, role: string, more: integer? }? The first track whose role is a weak guess, and how many more there are.
---@field unknown integer? Tracks whose role could not be guessed at all.
---@field heard string? Which part of the song was listened to, when it was not all of it.
---@field notes string[]
---@field pending boolean? True when Apply would change the song.

---Which part of the song Clippy listened to, as a sentence. Nothing for the
---whole song.
---@param range "song"|"busy"|"pattern"
---@param first integer Position in the sequence.
---@param last integer
---@param total integer Positions in the sequence.
---@return string?
function M.heard(range, first, last, total)
  if range == "song" or (first <= 1 and last >= total) then
    return nil
  elseif first == last then
    return ("I listened to one pattern, at position %d of %d."):format(first, total)
  elseif range == "busy" then
    return ("I listened to the busiest part, positions %d to %d of %d."):format(first, last, total)
  end
  return ("I listened to positions %d to %d of %d."):format(first, last, total)
end

---The line for a fresh plan.
---@param s PlanSummary
---@return Mood, string
function M.plan(s)
  if not s.listened then
    return "idle", "I have not listened to your song yet, so I have no plan."
  end
  local parts = { s.heard }
  local mood = "idle" ---@type Mood
  local closing
  if s.clipped > 0 then
    mood = "clipped"
    parts[#parts + 1] = ("It looks like your master is clipping. %s full scale."):format(
      count(s.clipped, "sample hits", "samples hit")
    )
    parts[#parts + 1] = "My plan lowers the level and sets a limiter."
    if #s.findings > 1 then
      parts[#parts + 1] = ("I found %s on %s."):format(
        count(#s.findings, "fault", "faults"),
        count(s.tracks, "track", "tracks")
      )
    end
    closing = "Shall I apply the plan?"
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
    closing = "The plan shows what I would add. Shall I apply it?"
  else
    mood = "happy"
    parts[#parts + 1] = "I listened to every track and found no faults. "
      .. "If something still sounds wrong, tell me what you hear."
  end
  -- Tracks that the rules cannot place get the general rules. A guess is
  -- only shown, with a question mark, until the user confirms it.
  local guesses = s.asking and (1 + (s.asking.more or 0)) or 0
  local unsure = guesses + (s.unknown or 0)
  if s.asking and mood ~= "clipped" then
    mood = "asking"
  end
  if unsure == 1 and s.asking then
    parts[#parts + 1] = ('I am not sure what %s is. My guess is "%s". Click it in the plan to set what it is.'):format(
      s.asking.name,
      s.asking.role
    )
  elseif unsure == 1 then
    parts[#parts + 1] = "I could not tell what one track is, so it gets my general rules. "
      .. "Click a track in the plan to set what it is."
  elseif unsure > 1 then
    parts[#parts + 1] = (
      "I am not sure what %d tracks are, so they get my general rules. "
      .. "Click a track in the plan to set what it is."
    ):format(unsure)
    if guesses > 0 then
      parts[#parts + 1] = "A question mark shows my guess."
    end
  end
  for _, note in ipairs(s.notes) do
    parts[#parts + 1] = note
  end
  if closing and s.pending == false then
    closing = "All of my plan is in the song already."
  end
  parts[#parts + 1] = closing
  return mood, table.concat(parts, " ")
end

---@param label string
---@param advice string
---@param switched integer
---@return Mood, string
function M.complaint(label, advice, switched)
  if switched == 0 then
    return "sorry",
      ('You said "%s". My advice: %s I found no track where that applies.'):format(label, advice)
  end
  return "idle",
    ('You said "%s". My advice: %s I added %s to the plan.'):format(
      label,
      advice,
      count(switched, "change", "changes")
    )
end

---What Clippy says when it sees what the user did to one of its devices.
---@param kind "changed"|"removed"|"back"
---@param device string The device, without the mark: "EQ".
---@param track string
---@return Mood, string
function M.noticed(kind, device, track)
  if kind == "removed" then
    return "idle",
      ("I see that you removed my %s on %s. I leave it out. Tick its changes to bring it back."):format(
        device,
        track
      )
  elseif kind == "back" then
    return "idle", ("My %s on %s is back."):format(device, track)
  end
  return "idle",
    (
      "I see that you changed my %s on %s. Your settings are part of the plan now, and I keep them. "
      .. "The round arrow next to a change brings back what I proposed."
    ):format(device, track)
end

---@param n integer Devices of Clippy that went back.
---@return Mood, string
function M.undone(n)
  if n == 0 then
    return "sorry", "You undid the last Apply. My devices are out of the song."
  end
  return "sorry", "You undid the last Apply. My devices are as they were before it."
end

---@return Mood, string
function M.nothing_to_apply()
  return "asking", "The plan is empty, so there is nothing to apply."
end

---@param report ApplyReport
---@return Mood, string
function M.applied(report)
  local parts = {}
  local devices = report.devices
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
      count(report.dropped, "change", "changes")
    )
  end
  parts[#parts + 1] = "Shall I check the result? I will listen again and measure what changed."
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
---@field stuck boolean? True when the limiter and the level cannot go further.
---@field hands_off boolean? True when the user set the limiter or the level.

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
    parts[#parts + 1] = "I am adjusting the level and will measure again."
    mood = "listening"
  elseif s.hands_off and math.abs(s.lufs - s.target) > 0.7 then
    parts[#parts + 1] = "You set the level on the master yourself, so I leave it as it is."
  elseif s.stuck then
    parts[#parts + 1] = "The limiter and the level are at their limits, so I cannot get closer."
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

---@param removed integer
---@return Mood, string
function M.removed(removed)
  if removed == 0 then
    return "asking", "I have no devices in this song."
  end
  return "sorry",
    ("I removed %s from the song. Take it back puts them in again."):format(
      count(removed, "device", "devices")
    )
end

---@return Mood, string
function M.tracks_changed()
  return "sorry", "The tracks of the song changed. I kept what you set, but I have to listen again."
end

---@param reason string
---@return Mood, string
function M.problem(reason)
  return "sorry", reason
end

---@param bypassed boolean
---@param track string? The track, when it is not about the whole mix.
---@return Mood, string
function M.bypass(bypassed, track)
  if track then
    if bypassed then
      return "idle", ("My devices on %s are off. This is the track without me."):format(track)
    end
    return "happy", ("My devices on %s are on again."):format(track)
  elseif bypassed then
    return "idle", "My devices are off. This is your mix without me."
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
