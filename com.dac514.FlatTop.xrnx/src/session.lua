--[[
  The state of one working session and every action on it: read the song,
  guess roles, listen, plan, apply, check, take back. The dialog only shows
  this state and calls these functions, so everything here can also be driven
  from `just eval` (the global `APP.session`).
]]

local apply = require "src.apply"
local complaints_lib = require "src.complaints"
local gist = require "src.rules.gist"
local lines = require "src.lines"
local listen = require "src.listen"
local master = require "src.rules.master"
local plan_lib = require "src.plan"
local planner = require "src.planner"
local roles_lib = require "src.roles"
local song_reader = require "src.song_reader"

local M = {}

---@class Session
---@field info SongInfo?
---@field guesses table<integer, RoleGuess>
---@field chosen table<integer, string> Roles that the user set.
---@field measurements table<integer, Measurement>? Before Apply, without Flat Top's devices.
---@field after table<integer, Measurement>? After Apply, with them.
---@field comparisons table<integer, Comparison>
---@field switches table<integer, table<string, boolean>>
---@field complaints Complaint[]
---@field boldness "gentle"|"book"|"bold"
---@field target string Id of a loudness target.
---@field range "song"|"pattern"
---@field reference Measurement?
---@field reference_name string?
---@field correction number
---@field passes integer Loudness correction passes done by Check.
---@field plan Plan?
---@field selected integer Track index.
---@field busy "listening"|"checking"|nil
---@field mood Mood
---@field speech string
---@field applied boolean
local S = {
  guesses = {},
  chosen = {},
  comparisons = {},
  switches = {},
  complaints = {},
  boldness = "book",
  target = "streaming",
  range = "song",
  correction = 0,
  passes = 0,
  selected = 1,
  mood = "idle",
  speech = "",
  applied = false,
}
M.state = S

M.MAX_PASSES = 3

---Called after every change, so that the dialog can redraw.
---@type fun()?
M.on_change = nil

local function changed()
  if M.on_change then
    M.on_change()
  end
end

---@param mood Mood
---@param speech string
local function say(mood, speech)
  S.mood, S.speech = mood, speech
end

---@return renoise.Song
local function song()
  return assert(renoise.song(), "no song is loaded")
end

---@param index integer
---@return string
function M.role(index)
  if S.chosen[index] then
    return S.chosen[index]
  end
  local guess = S.guesses[index]
  return guess and guess.role or "other"
end

---True when the role of a track is a weak guess that the user has not confirmed.
---@param index integer
---@return boolean
function M.is_asking(index)
  local guess = S.guesses[index]
  return S.chosen[index] == nil and guess ~= nil and guess.confidence < roles_lib.ASK_BELOW
end

---@return integer? index of the master track
local function master_index()
  for _, track in ipairs(S.info and S.info.tracks or {}) do
    if track.type == "master" then
      return track.index
    end
  end
  return nil
end

---@return number
function M.target_lufs()
  if S.reference and not S.reference.silent then
    return S.reference.lufs
  end
  return master.target(S.target).lufs
end

---Build the plan again from the current state. Does not touch the song.
local function replan()
  local info = assert(S.info)
  local role_map = {}
  for _, track in ipairs(info.tracks) do
    role_map[track.index] = M.role(track.index)
  end
  S.plan = planner.build(info, {
    roles = role_map,
    measurements = S.measurements,
    boldness = planner.BOLDNESS[S.boldness],
    switches = S.switches,
    complaints = S.complaints,
    target_lufs = master.target(S.target).lufs,
    correction = S.correction,
    reference = S.reference,
  })
end

---@return PlanSummary
local function summary()
  local plan = assert(S.plan)
  local moves, tracks = plan_lib.count(plan)
  local clipped = 0
  local index = master_index()
  if S.measurements and index and S.measurements[index] then
    clipped = S.measurements[index].clipped
  end
  local asking
  for _, track in ipairs(S.info.tracks) do
    if M.is_asking(track.index) then
      asking = { name = track.name, role = planner.role_label(M.role(track.index)) }
      break
    end
  end
  return {
    listened = plan.listened,
    clipped = clipped,
    findings = planner.findings(plan),
    moves = moves,
    tracks = tracks,
    asking = asking,
    notes = plan.notes,
  }
end

---Read the song again and plan. Keeps what the user chose when the tracks
---are the same as before.
---@param forget boolean? true drops measurements and choices (another song).
function M.refresh(forget)
  local current = song()
  local info = song_reader.read(current)
  local same = S.info ~= nil and #S.info.tracks == #info.tracks
  if forget or not same then
    S.chosen, S.switches, S.complaints = {}, {}, {}
    S.measurements, S.after, S.comparisons = nil, nil, {}
    S.correction, S.passes, S.applied = 0, 0, false
    S.reference, S.reference_name = nil, nil
    if forget then
      apply.reset()
    end
  end
  S.info = info
  S.guesses = roles_lib.guess_all(info, S.measurements)
  S.selected = math.max(1, math.min(#info.tracks, S.selected))
  replan()
  if S.speech == "" or forget or not same then
    if S.plan.listened then
      say(lines.plan(summary()))
    else
      say(lines.hello())
    end
  end
  changed()
end

---@param index integer
function M.select(index)
  if S.info and S.info.tracks[index] then
    S.selected = index
    changed()
  end
end

---@param index integer
---@param role string
function M.set_role(index, role)
  if not gist.roles[role] then
    return
  end
  S.chosen[index] = role
  S.switches[index] = nil -- the moves of another role have other ids
  replan()
  say(lines.plan(summary()))
  changed()
end

---Switch one move of a track on or off.
---@param index integer
---@param move_id string
---@param on boolean
function M.switch(index, move_id, on)
  S.switches[index] = S.switches[index] or {}
  S.switches[index][move_id] = on
  replan()
  changed()
end

---@param id string Problem id.
---@return boolean
function M.has_complaint(id)
  for _, complaint in ipairs(S.complaints) do
    if complaint.problem == id then
      return true
    end
  end
  return false
end

---Number of moves that complaints switched on.
---@return integer
local function complaint_moves()
  local n = 0
  for _, track in ipairs(S.plan.tracks) do
    for _, move in ipairs(track.moves) do
      if move.kind == "complaint" and move.on then
        n = n + 1
      end
    end
  end
  return n
end

---Add a complaint, or remove it when it is already there (the chips toggle).
---@param id string Problem id.
function M.toggle_complaint(id)
  local problem = gist.problem(id)
  if not problem then
    return
  end
  for i, complaint in ipairs(S.complaints) do
    if complaint.problem == id then
      table.remove(S.complaints, i)
      replan()
      say(lines.plan(summary()))
      changed()
      return
    end
  end
  local before = complaint_moves()
  ---@type Complaint
  local complaint = { problem = id }
  if problem.scope == "track" then
    complaint.track = S.selected
  end
  S.complaints[#S.complaints + 1] = complaint
  replan()
  say(lines.complaint(problem.label, problem.text, complaint_moves() - before))
  changed()
end

---Take a typed complaint.
---@param text string
---@return boolean understood
function M.tell(text)
  local found = complaints_lib.parse(text)
  if #found == 0 then
    say(lines.not_understood())
    changed()
    return false
  end
  local before = complaint_moves()
  local last
  for _, complaint in ipairs(found) do
    local problem = gist.problem(complaint.problem)
    if problem then
      if problem.scope == "track" and not complaint.roles then
        complaint.track = S.selected
      end
      -- Replace an earlier complaint about the same problem.
      for i = #S.complaints, 1, -1 do
        if S.complaints[i].problem == complaint.problem then
          table.remove(S.complaints, i)
        end
      end
      S.complaints[#S.complaints + 1] = complaint
      last = problem
    end
  end
  replan()
  if last then
    say(lines.complaint(last.label, last.text, complaint_moves() - before))
  end
  changed()
  return true
end

---@param boldness "gentle"|"book"|"bold"
function M.set_boldness(boldness)
  if planner.BOLDNESS[boldness] then
    S.boldness = boldness
    replan()
    changed()
  end
end

---@param id string
function M.set_target(id)
  S.target = master.target(id).id
  S.correction, S.passes = 0, 0
  replan()
  changed()
end

---@param range "song"|"pattern"
function M.set_range(range)
  S.range = range
  changed()
end

---True when the song still has the tracks that the plan was made for. When it
---does not, the session starts over and says so.
---@return boolean
local function in_sync()
  local info = S.info
  local tracks = song().tracks
  local same = info ~= nil and #info.tracks == #tracks
  if same then
    for index, track in ipairs(assert(info).tracks) do
      if track.name ~= tracks[index].name then
        same = false
        break
      end
    end
  end
  if not same then
    M.refresh(true)
    say(lines.problem "The tracks of the song changed, so I started over. Press Listen again.")
    changed()
  end
  return same
end

---The tracks that Listen renders with solo: every sequencer and group track.
---@return integer[]
local function listen_tracks()
  local list = {}
  for _, track in ipairs(S.info.tracks) do
    if track.type == "sequencer" or track.type == "group" then
      list[#list + 1] = track.index
    end
  end
  return list
end

---Render and measure the song without Flat Top's devices, then plan.
---@return boolean started
function M.listen()
  if S.busy then
    return false
  end
  M.refresh()
  local index = master_index()
  if not index then
    return false
  end
  S.busy = "listening"
  local started, reason = listen.start(song(), {
    tracks = listen_tracks(),
    master = index,
    range = S.range,
    with_devices = false,
    on_progress = function(done, total, name)
      say(lines.listening(done, total, name))
      changed()
    end,
    on_done = function(measurements, problem)
      S.busy = nil
      if not measurements then
        say(lines.problem(problem or "Listening failed."))
        changed()
        return
      end
      S.measurements = measurements
      S.after, S.comparisons = nil, {}
      S.correction, S.passes = 0, 0
      S.guesses = roles_lib.guess_all(assert(S.info), measurements)
      replan()
      say(lines.plan(summary()))
      changed()
    end,
  })
  if not started then
    S.busy = nil
    say(lines.problem(reason or "Listening could not start."))
  end
  changed()
  return started
end

---Put the plan into the song.
---@return ApplyReport?
function M.apply()
  if S.busy or not S.plan or not in_sync() then
    return nil
  end
  local moves = plan_lib.count(S.plan)
  local owned = apply.count(song())
  if moves == 0 and owned == 0 then
    say(lines.nothing_to_apply())
    changed()
    return nil
  end
  local report = apply.apply(song(), S.plan)
  S.applied = true
  S.after, S.comparisons = nil, {}
  S.info = song_reader.read(song())
  say(lines.applied(report))
  changed()
  return report
end

---Render and measure again with Flat Top's devices, and compare. On the
---master the limiter boost is corrected until the loudness is on target,
---over at most `MAX_PASSES` passes.
---@return boolean started
function M.check()
  if S.busy or not in_sync() then
    return false
  end
  if not S.measurements then
    say(lines.problem "Press Listen first, so that I have something to compare with.")
    changed()
    return false
  end
  local index = master_index()
  if not index then
    return false
  end
  S.busy = "checking"
  local started, reason = listen.start(song(), {
    tracks = listen_tracks(),
    master = index,
    range = S.range,
    with_devices = true,
    on_progress = function(done, total, name)
      say(lines.listening(done, total, name))
      changed()
    end,
    on_done = function(after, problem)
      S.busy = nil
      if not after then
        say(lines.problem(problem or "The check failed."))
        changed()
        return
      end
      S.after = after
      S.comparisons = {}
      local report = {}
      for _, track_plan in ipairs(S.plan.tracks) do
        local a, b = S.measurements[track_plan.track], after[track_plan.track]
        if a and b and not a.silent then
          local comparison = plan_lib.compare(a, b, track_plan)
          S.comparisons[track_plan.track] = comparison
          for _, entry in ipairs(comparison.moves) do
            report[#report + 1] = ("%s, %s: planned %s, measured %s."):format(
              track_plan.name,
              plan_lib.hz(entry.move.freq),
              plan_lib.db(entry.planned),
              plan_lib.db(entry.measured)
            )
          end
        end
      end
      local m = after[index]
      local target = M.target_lufs()
      local error_db = target - m.lufs
      local master_plan = plan_lib.find(S.plan, index)
      local limited = false
      for _, move in ipairs(master_plan and plan_lib.active(master_plan) or {}) do
        if move.id == "loudness" then
          limited = true
        end
      end
      local adjusting = limited
        and not m.silent
        and math.abs(error_db) > 0.5
        and S.passes < M.MAX_PASSES
      say(lines.checked {
        lufs = m.lufs,
        peak = m.peak_db,
        clipped = m.clipped,
        target = target,
        ceiling = master.CEILING_DB,
        lines = report,
        adjusting = adjusting,
      })
      changed()
      if adjusting then
        S.passes = S.passes + 1
        S.correction = S.correction + error_db
        replan()
        apply.apply(song(), S.plan)
        -- The correction is one logical step with the Apply before it.
        table.remove(apply.history)
        M.check()
      end
    end,
  })
  if not started then
    S.busy = nil
    say(lines.problem(reason or "The check could not start."))
  end
  changed()
  return started
end

---Undo the last Apply.
function M.take_back()
  if S.busy then
    return
  end
  local done, reason = apply.take_back(song())
  if done then
    S.after, S.comparisons = nil, {}
    S.info = song_reader.read(song())
    say(lines.taken_back())
  else
    say(lines.problem(reason or "There is nothing to take back."))
  end
  changed()
end

---Bypass Flat Top's devices, or switch them on again.
function M.toggle_bypass()
  if S.busy then
    return
  end
  local count, bypassed = apply.count(song())
  if count == 0 then
    say(lines.problem "I have no devices in this song yet.")
  else
    local bypass = bypassed < count
    apply.set_bypass(song(), bypass)
    say(lines.bypass(bypass))
  end
  S.info = song_reader.read(song())
  changed()
end

---@return boolean bypassed True when all of Flat Top's devices are bypassed.
function M.is_bypassed()
  local count, bypassed = apply.count(song())
  return count > 0 and bypassed == count
end

---Use a WAV file as the reference track.
---@param path string
---@param name string? Shown in the dialog. Default: the file name.
function M.set_reference_file(path, name)
  name = name or path:match "([^/\\]+)$" or path
  listen.measure_file(path, function(m, problem)
    if not m then
      say(lines.problem("I could not read the reference: " .. tostring(problem)))
    elseif m.silent then
      say(lines.problem "The reference is silent.")
    else
      S.reference, S.reference_name = m, name
      S.correction, S.passes = 0, 0
      replan()
      say(lines.reference(name, m.lufs))
    end
    changed()
  end)
end

---Use the selected sample as the reference track.
function M.set_reference_sample()
  local sample = song().selected_sample
  if not sample or not sample.sample_buffer.has_sample_data then
    say(lines.problem "Select a sample that holds the reference track first.")
    changed()
    return
  end
  local path = os.tmpname "wav"
  if not sample.sample_buffer:save_as(path, "wav") then
    say(lines.problem "The sample could not be exported.")
    changed()
    return
  end
  local name = sample.name ~= "" and sample.name or "the selected sample"
  M.set_reference_file(path, name)
end

function M.clear_reference()
  S.reference, S.reference_name = nil, nil
  S.correction, S.passes = 0, 0
  replan()
  say(lines.plan(summary()))
  changed()
end

---Stop a running Listen or Check.
function M.cancel()
  listen.cancel()
end

return M
