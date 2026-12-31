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

---Names as a part of a sentence: "Kick, Snare and 2 more".
---@param names string[]
---@return string
local function list(names)
  if #names > 4 then
    return ("%s and %d more"):format(table.concat(names, ", ", 1, 3), #names - 3)
  elseif #names > 1 then
    return table.concat(names, ", ", 1, #names - 1) .. " and " .. names[#names]
  end
  return names[1] or ""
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

---Check corrected the master and measures only the whole mix again.
---@return Mood, string
function M.correcting()
  return "listening",
    "I corrected the level on the master. Now I listen to the whole mix again. "
      .. "The tracks did not change, so I do not need to hear them again."
end

---What the song holds already, when Clippy's devices are in it.
---@class PlanSummary.Present
---@field faults integer The findings whose change is in the song, as the plan asks for it.
---@field limiter boolean Clippy's limiter is on the master and switched on.
---@field checked boolean The result was measured, and nothing changed since then.
---@field waiting string[] The tracks where Apply would change something.

---@class PlanSummary
---@field listened boolean
---@field clipped integer Samples at full scale on the master.
---@field findings Finding[]
---@field moves integer Active moves.
---@field tracks integer Tracks with active moves.
---@field unsure { name: string, role: string? }[]? The tracks whose role is not settled, with the label of the guess when there is one.
---@field heard string? Which part of the song was listened to, when it was not all of it.
---@field notes string[]
---@field present PlanSummary.Present? Only when Clippy's devices are in the song.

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

---The sentences for a plan when Clippy's devices are in the song. Listen measures
---the mix without them, so it finds the same faults as before. They must not
---sound like new ones.
---@param s PlanSummary
---@param present PlanSummary.Present
---@param parts string[] The sentences are added here.
---@return Mood mood
---@return string closing
local function plan_again(s, present, parts)
  local mood = "idle" ---@type Mood
  if #present.waiting == 0 then
    mood = "happy"
  end
  parts[#parts + 1] = "I measured the song without my devices."
  if s.clipped > 0 then
    parts[#parts + 1] = ("Without them, your master clips. %s full scale."):format(
      count(s.clipped, "sample hits", "samples hit")
    )
    if not present.limiter then
      mood = "clipped"
    end
  end
  local faults = #s.findings
  if faults > 0 then
    parts[#parts + 1] = ("I found %s on %s."):format(
      count(faults, "fault", "faults"),
      count(s.tracks, "track", "tracks")
    )
    if present.faults == faults then
      parts[#parts + 1] = faults == 1 and "The change for it is in the song already."
        or "The changes for all of them are in the song already."
    elseif present.faults > 0 then
      parts[#parts + 1] = ("The song already holds the changes for %d of them."):format(
        present.faults
      )
    end
  elseif s.clipped == 0 then
    parts[#parts + 1] = "I found no faults. "
      .. "If something still sounds wrong, tell me what you hear."
  end
  if #present.waiting > 0 then
    return mood,
      ("The plan has changes on %s that are not in the song yet. Shall I apply them?"):format(
        list(present.waiting)
      )
  elseif present.checked then
    return mood, "There is nothing new to apply."
  end
  return mood, "There is nothing new to apply. Shall I check the result?"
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
  local closing ---@type string?
  if s.present then
    mood, closing = plan_again(s, s.present, parts)
  elseif s.clipped > 0 then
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
  -- Tracks that the rules cannot place get the general rules. Each of them has
  -- a yellow question mark in the plan until the user settles what it is.
  local unsure = s.unsure or {}
  for _, track in ipairs(unsure) do
    if track.role and mood ~= "clipped" then
      mood = "asking" -- there is a guess to say yes or no to
    end
  end
  if #unsure == 1 and unsure[1].role then
    parts[#parts + 1] = ('I am not sure what %s is. My guess is "%s". Click it in the plan to set what it is.'):format(
      unsure[1].name,
      unsure[1].role
    )
  elseif #unsure == 1 then
    parts[#parts + 1] = (
      "I could not tell what %s is, so it gets my general rules. "
      .. "Click it in the plan to set what it is."
    ):format(unsure[1].name)
  elseif #unsure > 1 then
    parts[#parts + 1] = (
      "I am not sure what %d tracks are, so they get my general rules. "
      .. "They have a yellow question mark in the plan. Click one to set what it is."
    ):format(#unsure)
  end
  for _, note in ipairs(s.notes) do
    parts[#parts + 1] = note
  end
  parts[#parts + 1] = closing
  return mood, table.concat(parts, " ")
end

---What a problem that the user picked changed in the plan.
---@class ComplaintResult
---@field added integer Changes that are new in the plan.
---@field removed integer Changes that the problem took out.
---@field tracks string[] The names of the tracks that it is about.

---@param label string
---@param advice string
---@param result ComplaintResult
---@return Mood, string
function M.complaint(label, advice, result)
  local said = ('You said "%s". My advice: %s '):format(label, advice)
  if result.added > 0 then
    return "idle",
      said .. ("I added %s on %s."):format(
        count(result.added, "change", "changes"),
        list(result.tracks)
      )
  elseif result.removed > 0 then
    return "idle",
      said .. ("I took out %s on %s."):format(
        count(result.removed, "change", "changes"),
        list(result.tracks)
      )
  elseif #result.tracks > 0 then
    return "idle", said .. ("The plan does that already on %s."):format(list(result.tracks))
  end
  return "sorry", said .. "I found no track where that applies."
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
---@field over number? How far the peaks are over the ceiling, in dB, when they are.
---@field limiter "off"|"mine"|"yours" Who set the limiter on the master.
---@field lines string[] Per-move results, most telling first.
---@field adjusting boolean True while the loudness is corrected with another pass.
---@field stuck boolean? True when the limiter and the level cannot go further.
---@field hands_off boolean? True when the user set the limiter or the level.

-- Why the peaks can stay too high after Check has done what it can. Each text
-- says what the user can do.
local WHY_OVER = {
  off = "My limiter is not in the plan. Tick it on the master to keep the peaks down.",
  yours = "You set the limiter yourself, so I leave it as it is. "
    .. "The round arrow next to it brings my setting back.",
  mine = "Something after my limiter on the master makes the sound louder. Turn that down.",
}

---The red face is only for a master that clips. Everything else is a result
---that Clippy explains, not an alarm.
---@param s CheckSummary
---@return Mood, string
function M.checked(s)
  local parts = {}
  local mood = "happy" ---@type Mood
  parts[#parts + 1] = ("The master is now at %.1f LUFS and peaks at %.1f dB."):format(
    s.lufs,
    s.peak
  )
  local on_target = math.abs(s.lufs - s.target) <= 0.7
  if not on_target then
    parts[#parts + 1] = ("The target is %.1f LUFS."):format(s.target)
  end
  if s.clipped > 0 or s.over then
    mood = s.clipped > 0 and "clipped" or "idle"
    parts[#parts + 1] = s.clipped > 0 and "The master still clips."
      or ("The peaks are %.1f dB higher than I want."):format(s.over)
    if not s.adjusting then
      parts[#parts + 1] = WHY_OVER[s.limiter]
    end
  elseif on_target then
    parts[#parts + 1] = "That is on target."
  end
  if s.adjusting then
    parts[#parts + 1] = "I am adjusting the level and will measure again."
    mood = "listening"
  elseif s.hands_off and not on_target then
    parts[#parts + 1] = "You set the level on the master yourself, so I leave it as it is."
  elseif s.stuck and not on_target then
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
