--[[
  The state of one working session and every action on it: read the song,
  guess roles, listen, plan, apply, check, take back. The dialog only shows
  this state and calls these functions, so everything here can also be driven
  from `just eval` (the global `APP.session`).
]]

local apply = require "src.apply"
local board = require "src.board"
local devices = require "src.devices"
local flow = require "src.flow"
local hand = require "src.hand"
local rulebook = require "src.rules.mix"
local lines = require "src.lines"
local listen = require "src.listen"
local master = require "src.rules.master"
local notes_lib = require "src.notes"
local plan_lib = require "src.plan"
local planner = require "src.planner"
local roles_lib = require "src.roles"
local solo = require "src.solo"
local song_reader = require "src.song_reader"

local M = {}

---@class Session
---@field info SongInfo?
---@field guesses table<integer, RoleGuess>
---@field chosen table<integer, string> Roles that the user set.
---@field measurements table<integer, Measurement>? Before Apply, without Clippy's devices.
---@field after table<integer, Measurement>? After Apply, with them.
---@field comparisons table<integer, Comparison>
---@field switches table<integer, table<string, boolean>>
---@field complaints Complaint[]
---@field boldness "gentle"|"normal"|"bold"
---@field target string Id of a loudness target.
---@field range "song"|"busy"|"pattern" What the next Listen renders.
---@field listened { range: "song"|"busy"|"pattern", first: integer, last: integer, total: integer }? What the last Listen rendered, as positions in the sequence. Check renders the same.
---@field reference Measurement?
---@field reference_name string?
---@field level Level? What Check found out about the level, and the mix that it holds for.
---@field plan Plan?
---@field selected integer Track index.
---@field busy "listening"|"checking"|nil
---@field progress { done: integer, total: integer, track: integer? }? While busy: the render that runs.
---@field written Written What the last Apply put into the song.
---@field edits HandEdits What the user changed about Clippy's devices in Renoise.
---@field silenced Silenced The devices that a comparison by ear switched off.
---@field noticed table<string, boolean> The devices whose change Clippy has spoken about.
---@field mood Mood
---@field speech string
local S = {
  guesses = {},
  chosen = {},
  comparisons = {},
  switches = {},
  complaints = {},
  written = {},
  edits = {},
  silenced = {},
  noticed = {},
  boldness = "normal",
  target = "streaming",
  range = "busy",
  selected = 1,
  mood = "idle",
  speech = "",
}
M.state = S

-- How often one Check corrects the level before it stops.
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
  -- `assert` returns its message too, which would end up as an extra argument
  -- in calls such as `apply.count(song())`.
  local current = assert(renoise.song(), "no song is loaded")
  return current
end

---The role that Clippy gives a track by itself. A weak guess does not count:
---the track gets the general rules ("other") until the user sets what it is.
---@param index integer
---@return string
function M.automatic_role(index)
  local guess = S.guesses[index]
  if not guess or guess.confidence < roles_lib.ASK_BELOW then
    return "other"
  end
  return guess.role
end

---The role that the plan uses for a track: what the user set, or else what
---Clippy decided.
---@param index integer
---@return string
function M.role(index)
  return S.chosen[index] or M.automatic_role(index)
end

---The tracks whose role is not settled, by track index: the role that a weak
---guess points to, or false when nothing gives a hint. The plan marks them with
---a question mark.
---@return table<integer, string|false>
function M.unsure()
  local out = {}
  for _, entry in
    ipairs(S.info and roles_lib.unsure(S.info, S.guesses, S.chosen, S.measurements) or {})
  do
    out[entry.track] = entry.guess or false
  end
  return out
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

---@param edits HandEdits?
---@return Plan
local function build(edits)
  local info = assert(S.info)
  local role_map = {}
  for _, track in ipairs(info.tracks) do
    role_map[track.index] = M.role(track.index)
  end
  return planner.build(info, {
    roles = role_map,
    measurements = S.measurements,
    boldness = planner.BOLDNESS[S.boldness],
    switches = S.switches,
    complaints = S.complaints,
    edits = edits,
    target_lufs = master.target(S.target).lufs,
    correction = S.level and S.level.correction,
    overshoot = S.level and S.level.overshoot,
    reference = S.reference,
  })
end

---Build the plan again from the current state. Does not touch the song.
local function replan()
  S.plan = build(S.edits)
  hand.place(S.plan, S.written)
end

---A problem was taken out. A change that was in the plan only for this problem
---goes with it, also when the user gave it other values.
---@param id string Problem id.
local function drop_edits_for(id)
  local bare = build(nil)
  for _, track_plan in ipairs(assert(S.plan).tracks) do
    local edits = S.edits[track_plan.track]
    for _, move in ipairs(edits and track_plan.moves or {}) do
      for _, problem in ipairs(move.problems or {}) do
        if edits and problem == id and edits[move.id] then
          local left = plan_lib.find(bare, track_plan.track)
          local wanted = false
          for _, other in ipairs(left and plan_lib.active(left) or {}) do
            wanted = wanted or other.id == move.id
          end
          if not wanted then
            edits[move.id] = nil
          end
        end
      end
    end
  end
end

---What an Apply must keep, so that Take it back also restores what Clippy
---knows about its devices.
---@return { written: Written, edits: HandEdits }
local function knowledge()
  return { written = hand.copy(S.written), edits = hand.copy(S.edits) }
end

---The comparison with the last Check, or the last Check itself, is out of date.
local function forget_check()
  S.after, S.comparisons = nil, {}
end

---A comparison by ear is over: switch on again what it switched off. A single
---device that is off was switched off by the user, and stays off. When all of
---several devices are off, the song was saved in the middle of a comparison.
local function end_comparison()
  local count, bypassed = apply.count(song())
  if next(S.silenced) or (count > 1 and count == bypassed) then
    apply.switch_on(song(), S.silenced)
  end
end

---The user moved the fader of the master. It comes after all devices, so the
---limiter must follow it, and the last Check does not count any more.
---@param a SongInfo
---@param b SongInfo
---@return boolean
local function fader_moved(a, b)
  local index = master_index()
  local old, new = a.tracks[index], b.tracks[index]
  return old ~= nil and new ~= nil and math.abs((old.fader_db or 0) - (new.fader_db or 0)) > 0.01
end

---@param a SongInfo
---@param b SongInfo
---@return boolean
local function same_devices(a, b)
  for i, track in ipairs(a.tracks) do
    local other = b.tracks[i]
    if #track.devices ~= #other.devices or track.soloed ~= other.soloed then
      return false
    end
    for d, device in ipairs(track.devices) do
      local theirs = other.devices[d]
      if device.display_name ~= theirs.display_name or device.active ~= theirs.active then
        return false
      end
    end
  end
  return true
end

---Look at the song and take over what the user changed in it. Without a
---change this only reads. The dialog calls it all the time, and every action
---calls it first.
---@return boolean changed
function M.sync()
  local current = renoise.song()
  if S.busy or not S.info or not current or #S.info.tracks ~= #current.tracks then
    return false -- new tracks are handled by `refresh`
  end
  local info = song_reader.read(current, S.info)
  for index, track in ipairs(info.tracks) do
    if track.name ~= S.info.tracks[index].name then
      M.refresh() -- the name can tell what the track is
      return true
    end
  end
  local last = apply.history[#apply.history]
  local keep = last and last.keep
  if keep and hand.was_undone(info, S.written, keep.written) then
    table.remove(apply.history)
    S.written, S.edits = keep.written, keep.edits
    S.info = info
    hand.sync(info, S.written, S.edits)
    forget_check()
    replan()
    say(lines.undone((apply.count(current))))
    changed()
    return true
  end
  local events, moved = hand.sync(info, S.written, S.edits)
  moved = moved or fader_moved(S.info, info)
  if not moved and same_devices(S.info, info) then
    return false
  end
  S.info = info
  if moved then
    forget_check()
    replan()
    for _, event in ipairs(events) do
      local key = ("%d %s %s"):format(event.track, event.name, event.kind)
      if not S.noticed[key] then
        S.noticed[key] = true
        say(
          lines.noticed(
            event.kind,
            event.name:sub(#devices.MARK + 1),
            info.tracks[event.track].name
          )
        )
      end
    end
  end
  changed()
  return true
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
  local unsure = {}
  for i, entry in ipairs(roles_lib.unsure(S.info, S.guesses, S.chosen, S.measurements)) do
    unsure[i] = { name = entry.name, role = entry.guess and planner.role_label(entry.guess) }
  end
  local rows = board.rows(S.info, plan, M.role, S.written)
  local held, findings = board.in_song(rows), planner.findings(plan)
  local present ---@type PlanSummary.Present?
  if apply.count(song()) > 0 then
    present = { faults = 0, limiter = false, checked = S.after ~= nil, waiting = {} }
    for _, finding in ipairs(findings) do
      present.faults = present.faults + (held[finding.key] and 1 or 0)
    end
    for _, row in ipairs(rows) do
      if row.pending > 0 then
        present.waiting[#present.waiting + 1] = row.name
      end
      for _, block in ipairs(row.track == index and row.blocks or {}) do
        local there = block.kind == "keep" or block.kind == "change"
        present.limiter = present.limiter or (block.key == "max" and there and not block.off)
      end
    end
  end
  return {
    listened = plan.listened,
    clipped = clipped,
    findings = findings,
    moves = moves,
    tracks = tracks,
    unsure = unsure,
    present = present,
    heard = S.listened
        and lines.heard(S.listened.range, S.listened.first, S.listened.last, S.listened.total)
      or nil,
    notes = plan.notes,
  }
end

---The tracks of the last reading, to find them again when their numbers change.
---@type renoise.Track[]
local track_objects = {}

---What the user decided and what Clippy put into the song, for the song file.
---@return Notes
local function collect()
  return {
    tracks = S.info and S.info.tracks or {},
    written = S.written,
    edits = S.edits,
    switches = S.switches,
    chosen = S.chosen,
    complaints = S.complaints,
    level = S.level,
  }
end

---@param notes Notes
local function take_over(notes)
  S.written, S.edits, S.switches = notes.written, notes.edits, notes.switches
  S.level = notes.level
  S.chosen, S.complaints = {}, {}
  for index, role in pairs(notes.chosen) do
    S.chosen[index] = rulebook.roles[role] and role or nil
  end
  for _, complaint in ipairs(notes.complaints) do
    if rulebook.problem(complaint.problem) then
      S.complaints[#S.complaints + 1] = complaint
    end
  end
end

---The text to store in the song file, or nil when there is nothing to keep.
---@return string?
function M.notes()
  M.sync()
  return notes_lib.write(collect())
end

---Read the song again and plan. What the user chose stays, and so do the
---measurements when the tracks are the same as before.
---@param why "song"|"tracks"|nil "song": another song was loaded, so start
---from the notes in it. "tracks": tracks were added, removed or moved. What the
---user decided follows its track, and the measurements are dropped.
function M.refresh(why)
  local current = song()
  if S.info == nil then
    why = "song"
  elseif not why and #S.info.tracks ~= #current.tracks then
    why = "tracks"
  end
  -- A run that is still going belongs to the tracks as they were. Its track
  -- numbers may point at other tracks now, so it is stopped first.
  local interrupted = why ~= nil and S.busy ~= nil
  if interrupted then
    listen.cancel()
    S.busy, S.progress = nil, nil
  end
  local info = song_reader.read(current, (not why) and S.info or nil)
  local remembered = false
  if why then
    local kept ---@type Notes
    if why == "tracks" then
      local map = {}
      for index, track in ipairs(current.tracks) do
        for old, object in pairs(track_objects) do
          if rawequal(object, track) then
            map[old] = index
          end
        end
      end
      kept = notes_lib.move(collect(), map)
      local silenced = {} ---@type Silenced
      for old, names in pairs(S.silenced) do
        if map[old] then
          silenced[map[old]] = names
        end
      end
      S.silenced = silenced
    else
      local found = notes_lib.read(current.tool_data)
      remembered = found ~= nil
      kept = found and notes_lib.move(found, notes_lib.match(found.tracks, info.tracks))
        or notes_lib.empty()
      S.reference, S.reference_name = nil, nil
      S.silenced = {}
      solo.forget()
    end
    take_over(kept)
    S.noticed = {}
    S.measurements, S.after, S.comparisons = nil, nil, {}
    S.listened = nil
    apply.reset()
  end
  track_objects = {}
  for index, track in ipairs(current.tracks) do
    track_objects[index] = track
  end
  S.info = info
  hand.sync(info, S.written, S.edits)
  S.guesses = roles_lib.guess_all(info, S.measurements)
  S.selected = math.max(1, math.min(#info.tracks, S.selected))
  replan()
  if remembered then
    say(lines.welcome_back())
  elseif why == "song" or S.speech == "" then
    say(lines.hello())
  elseif interrupted then
    say(
      lines.problem "The tracks of the song changed while I was listening, so I stopped. Let me listen again."
    )
  elseif why == "tracks" then
    say(lines.tracks_changed())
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
  if not rulebook.roles[role] then
    return
  end
  S.chosen[index] = role
  S.switches[index] = nil -- the moves of another role have other ids
  replan()
  say(lines.plan(summary()))
  changed()
end

---Forget what the user set for a track, so that Clippy decides again.
---@param index integer
function M.reset_role(index)
  if S.chosen[index] == nil then
    return
  end
  S.chosen[index] = nil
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
  local edit = (S.edits[index] or {})[move_id]
  if on and edit and edit.off then
    edit.off = nil
    if not edit.fields then
      S.edits[index][move_id] = nil
    end
  end
  S.switches[index] = S.switches[index] or {}
  S.switches[index][move_id] = on
  replan()
  changed()
end

---Bring one change back to what Clippy proposes, after the user changed it or
---took it out in Renoise. A change that is the user's own goes away.
---@param index integer
---@param move_id string
function M.reset_move(index, move_id)
  hand.reset(S.written, S.edits, index, move_id)
  if S.switches[index] and S.switches[index][move_id] == false then
    S.switches[index][move_id] = nil
  end
  for key in pairs(S.noticed) do
    if key:match "^%d+" == tostring(index) then
      S.noticed[key] = nil
    end
  end
  replan()
  changed()
end

---@param id string Problem id.
---@param track integer? For a problem about one track: the track.
---@return boolean
function M.has_complaint(id, track)
  for _, complaint in ipairs(S.complaints) do
    if complaint.problem == id and complaint.track == track then
      return true
    end
  end
  return false
end

---The problems of the whole mix have a colour each, which links them to what
---they changed. A problem keeps its colour until it is taken out.
M.PROBLEM_COLORS = 5

local function color_problems()
  local used = {}
  for _, complaint in ipairs(S.complaints) do
    if complaint.color then
      used[complaint.color] = true
    end
  end
  for i, complaint in ipairs(S.complaints) do
    if not complaint.track and not complaint.color then
      local color = 1
      while used[color] and color < M.PROBLEM_COLORS do
        color = color + 1
      end
      if used[color] then
        color = (i - 1) % M.PROBLEM_COLORS + 1 -- more problems than colours
      end
      complaint.color, used[color] = color, true
    end
  end
end

---The moves that are on, each with the track that it is on.
---@param plan Plan
---@return table<string, integer>
local function moves_on(plan)
  local out = {}
  for _, track in ipairs(plan.tracks) do
    for _, move in ipairs(plan_lib.active(track)) do
      out[track.track .. " " .. move.id] = track.track
    end
  end
  return out
end

---What a problem changed, compared with the moves that were on before.
---@param id string Problem id.
---@param before table<string, integer>
---@return ComplaintResult
local function result_of(id, before)
  local plan = assert(S.plan)
  local now = moves_on(plan)
  local function missing(from, other)
    local n, on = 0, {}
    for key, track in pairs(from) do
      if not other[key] then
        n, on[track] = n + 1, true
      end
    end
    return n, on
  end
  local added, gained = missing(now, before)
  local removed, lost = missing(before, now)
  -- The names belong to the number in the same sentence. The plan may have had the
  -- right change on other tracks already: those are named only when nothing changed.
  local rows = board.rows(assert(S.info), plan)
  local where = added > 0 and gained or removed > 0 and lost or nil
  local names = {}
  for _, row in ipairs(where and rows or board.touched(rows, plan, id)) do
    if not where or where[row.track] then
      names[#names + 1] = row.name
    end
  end
  return { added = added, removed = removed, tracks = names }
end

---The problems of the whole mix that the user picked, for the dialog.
---@param rows BoardRow[]
---@return { id: string, label: string, color: integer, tracks: string[] }[]
function M.problems(rows)
  color_problems()
  local out = {}
  for _, complaint in ipairs(S.complaints) do
    local problem = rulebook.problem(complaint.problem)
    if problem and not complaint.track then
      local names = {}
      for i, row in ipairs(S.plan and board.touched(rows, S.plan, problem.id) or {}) do
        names[i] = row.name
      end
      out[#out + 1] =
        { id = problem.id, label = problem.label, color = complaint.color, tracks = names }
    end
  end
  return out
end

---Select the next track that a problem changed something on. From the last one
---it goes back to the first.
---@param id string Problem id.
---@return integer? track
function M.next_track(id)
  if not S.plan or not S.info then
    return nil
  end
  local all = board.rows(S.info, S.plan)
  local touched = board.touched(all, S.plan, id)
  if #touched == 0 then
    return nil
  end
  local place = {} ---@type table<integer, integer>
  for i, row in ipairs(all) do
    place[row.track] = i
  end
  local target = touched[1]
  for _, row in ipairs(touched) do
    if place[row.track] > (place[S.selected] or 0) then
      target = row
      break
    end
  end
  M.select(target.track)
  return target.track
end

---Tell Clippy that something sounds wrong, or take that back when it was
---said before. A problem is about the whole mix or about one track
---(`problem.scope`), and one about a track can be said for several tracks.
---@param id string Problem id.
---@param track integer? For a problem about one track: the track. Default: the selected one.
function M.toggle_complaint(id, track)
  local problem = rulebook.problem(id)
  if not problem then
    return
  end
  if problem.scope == "track" then
    track = track or S.selected
  else
    track = nil
  end
  for i, complaint in ipairs(S.complaints) do
    if complaint.problem == id and complaint.track == track then
      table.remove(S.complaints, i)
      drop_edits_for(id)
      replan()
      say(lines.plan(summary()))
      changed()
      return
    end
  end
  local before = moves_on(assert(S.plan))
  S.complaints[#S.complaints + 1] = { problem = id, track = track }
  replan()
  say(lines.complaint(problem.label, problem.text, result_of(id, before)))
  changed()
end

---@param boldness "gentle"|"normal"|"bold"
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
  S.level = nil
  replan()
  changed()
end

---@param range "song"|"busy"|"pattern"
function M.set_range(range)
  S.range = range
  changed()
end

---True when the song still has the tracks that the plan was made for. When
---tracks were added, removed or changed in kind, Clippy has to listen again and
---says so. A track that only got a new name is still the same track: the
---names are read again, and the measurements, the choices and the history of
---Apply all stay.
---@return boolean
local function in_sync()
  local info = S.info
  local now = song_reader.read(song(), info)
  local same = info ~= nil and #info.tracks == #now.tracks
  local renamed = false
  if same then
    for index, track in ipairs(assert(info).tracks) do
      if track.type ~= now.tracks[index].type then
        same = false
        break
      end
      renamed = renamed or track.name ~= now.tracks[index].name
    end
  end
  if not same then
    M.refresh "tracks"
  elseif renamed then
    M.refresh()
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

---Render and measure the song without Clippy's devices, then plan.
---@return boolean started
function M.listen()
  if S.busy then
    return false
  end
  solo.finish(song())
  M.refresh()
  local index = master_index()
  if not index then
    return false
  end
  S.busy = "listening"
  local heard = { range = S.range, first = 0, last = 0, total = 0 }
  local started, reason, first, last = listen.start(song(), {
    tracks = listen_tracks(),
    master = index,
    range = heard.range,
    with_devices = false,
    on_progress = function(done, total, name, track)
      S.progress = { done = done, total = total, track = track or index }
      say(lines.listening(done, total, name))
      changed()
    end,
    on_done = function(measurements, problem)
      S.busy, S.progress = nil, nil
      if not measurements then
        say(lines.problem(problem or "Listening failed."))
        changed()
        return
      end
      S.measurements = measurements
      S.listened = heard
      S.after, S.comparisons = nil, {}
      -- Listen hears the mix without Clippy's devices, so it cannot see what
      -- Check had to correct. For the same mix, the correction still holds.
      S.level = master.keep(S.level, M.target_lufs(), measurements, index)
      S.guesses = roles_lib.guess_all(assert(S.info), measurements)
      replan()
      say(lines.plan(summary()))
      changed()
    end,
  })
  if started then
    heard.first, heard.last = first or 1, last or 1
    heard.total = #song().sequencer.pattern_sequence
    if heard.range == "busy" then
      -- Show in Renoise's sequencer which part it is.
      pcall(function()
        song().sequencer.selection_range = { heard.first, heard.last }
      end)
    end
  else
    S.busy, S.progress = nil, nil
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
  M.sync()
  local moves = plan_lib.count(S.plan)
  local owned = apply.count(song())
  if moves == 0 and owned == 0 then
    say(lines.nothing_to_apply())
    changed()
    return nil
  end
  end_comparison()
  local report
  report, S.written = apply.apply(song(), S.plan, S.written, knowledge())
  hand.settle(S.edits)
  S.after, S.comparisons = nil, {}
  S.info = song_reader.read(song(), S.info)
  say(lines.applied(report))
  changed()
  return report
end

---One pass of Check: render, compare, and correct the level on the master when
---it is needed. A correction starts the next pass.
---@param pass integer 1 for the first one.
---@param known table<integer, Measurement>? What the pass before this one measured. A
---correction changes only the master, and Clippy's devices there are off while a single
---track is rendered. So the tracks sound the same in every pass, and they are not
---rendered again.
---@return boolean started
local function check_pass(pass, known)
  if S.busy or not in_sync() then
    return false
  end
  solo.finish(song())
  end_comparison()
  if M.sync() then
    known = nil -- the user changed something between two passes
  end
  if not S.measurements then
    say(lines.problem "Let me listen first, so that I have something to compare with.")
    changed()
    return false
  end
  local index = master_index()
  if not index then
    return false
  end
  S.busy = "checking"
  -- The check renders what Listen rendered, so that the two can be compared.
  local heard = S.listened
  local started, reason = listen.start(song(), {
    tracks = known and {} or listen_tracks(),
    master = index,
    range = heard and heard.range or S.range,
    first = heard and heard.first or nil,
    last = heard and heard.last or nil,
    with_devices = true,
    on_progress = function(done, total, name, track)
      S.progress = { done = done, total = total, track = track or index }
      if known then
        say(lines.correcting())
      else
        say(lines.listening(done, total, name))
      end
      changed()
    end,
    on_done = function(after, problem)
      S.busy, S.progress = nil, nil
      if not after then
        say(lines.problem(problem or "The check failed."))
        changed()
        return
      end
      for track, m in pairs(known or {}) do
        after[track] = after[track] or m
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
      local master_plan = plan_lib.find(S.plan, index)
      local limiter, hands_off = "off", false ---@type "off"|"mine"|"yours"
      for _, move in ipairs(master_plan and plan_lib.active(master_plan) or {}) do
        if move.device == "maximizer" then
          limiter = move.hand and "yours" or "mine"
        end
        if move.hand and (move.device == "maximizer" or move.device == "gainer") then
          hands_off = true
        end
      end
      local louder, over = master.miss(m, target, {
        level = limiter ~= "off" and not hands_off,
        limiter = limiter == "mine",
      })
      local adjusting = (louder ~= 0 or over ~= 0) and pass <= M.MAX_PASSES
      local stuck = false
      if adjusting then
        local before = plan_lib.signature(S.plan)
        S.level = master.correct(S.level, louder, over, target, S.measurements, index)
        replan()
        -- The limiter and the trim have limits. When the new plan asks for
        -- the same devices as the last one, another pass would change nothing.
        if plan_lib.signature(S.plan) == before then
          adjusting, stuck = false, true
        end
      end
      say(lines.checked {
        lufs = m.lufs,
        peak = m.peak_db,
        clipped = m.clipped,
        target = target,
        over = m.peak_db - master.CEILING_DB > master.PEAK_SLACK_DB
            and m.peak_db - master.CEILING_DB
          or nil,
        limiter = limiter,
        lines = report,
        adjusting = adjusting,
        stuck = stuck,
        hands_off = hands_off,
      })
      changed()
      if adjusting then
        local _
        _, S.written = apply.apply(song(), S.plan, S.written)
        S.info = song_reader.read(song(), S.info)
        -- The correction is one logical step with the Apply before it.
        table.remove(apply.history)
        check_pass(pass + 1, after)
      end
    end,
  })
  if not started then
    S.busy, S.progress = nil, nil
    say(lines.problem(reason or "The check could not start."))
  end
  changed()
  return started
end

---Render and measure again with Clippy's devices, and compare. On the
---master the level and the limiter are corrected until the loudness is on
---target and the peaks are under the ceiling, at most `MAX_PASSES` times.
---@return boolean started
function M.check()
  return check_pass(1)
end

---Undo the last Apply.
function M.take_back()
  if S.busy then
    return
  end
  end_comparison()
  M.sync()
  local done, reason, keep = apply.take_back(song())
  if done then
    forget_check()
    keep = keep or { written = {}, edits = {} }
    S.written, S.edits = keep.written, keep.edits
    S.info = song_reader.read(song(), S.info)
    hand.sync(S.info, S.written, S.edits)
    replan()
    say(lines.taken_back())
  else
    say(lines.problem(reason or "There is nothing to take back."))
  end
  changed()
end

---Remove every device of Clippy from the song. Take it back undoes this.
function M.remove_all()
  if S.busy then
    return
  end
  end_comparison()
  M.sync()
  local removed = apply.remove_all(song(), knowledge())
  forget_check()
  S.written = {}
  S.info = song_reader.read(song(), S.info)
  replan()
  say(lines.removed(removed))
  changed()
end

---Bypass Clippy's devices, or switch them on again, to compare by ear.
---@param track integer? Only on this track. Default: in the whole song.
function M.toggle_bypass(track)
  if S.busy then
    return
  end
  local count, bypassed = apply.count(song(), track)
  local name = track and S.info and S.info.tracks[track] and S.info.tracks[track].name or nil
  if count == 0 then
    say(lines.problem "I have no devices in this song yet.")
  elseif bypassed < count then
    apply.switch_off(song(), S.silenced, track)
    say(lines.bypass(true, name))
  else
    apply.switch_on(song(), S.silenced, track)
    say(lines.bypass(false, name))
  end
  S.info = song_reader.read(song(), S.info)
  changed()
end

---Hear one track alone, or end that. The track is also selected.
---@param track integer
function M.toggle_solo(track)
  if S.busy or not S.info or not S.info.tracks[track] then
    return
  end
  S.info = song_reader.read(song(), S.info)
  solo.set(song(), track, not S.info.tracks[track].soloed)
  S.info = song_reader.read(song(), S.info)
  S.selected = track
  changed()
end

---What the header and the buttons of the dialog depend on (src/flow.lua), and
---the rows of the plan (src/board.lua).
---@return FlowState
---@return BoardRow[] rows
function M.flow()
  local count, bypassed = 0, 0
  if renoise.song() then
    count, bypassed = apply.count(song())
  end
  local listened = S.measurements ~= nil
  local rows = {} ---@type BoardRow[]
  if S.info then
    rows = board.rows(S.info, listened and S.plan or nil, M.role, S.written)
  end
  local by_hand = false
  for _, row in ipairs(rows) do
    for _, block in ipairs(row.blocks) do
      by_hand = by_hand or block.hand == true
    end
  end
  return {
    busy = S.busy,
    hand = by_hand,
    listened = listened,
    moves = S.plan and plan_lib.count(S.plan) or 0,
    in_song = count,
    pending = board.pending(rows),
    checked = S.after ~= nil,
    history = #apply.history,
    bypassed = count > 0 and bypassed == count,
  },
    rows
end

---@return Stage
function M.stage()
  return flow.stage((M.flow()))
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
      S.level = nil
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
  S.level = nil
  replan()
  say(lines.plan(summary()))
  changed()
end

---Stop a running Listen or Check.
function M.cancel()
  listen.cancel()
end

return M
