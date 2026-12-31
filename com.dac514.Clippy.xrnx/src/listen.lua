--[[
  "Listen": renders the song to WAV files and measures them.

  A tool cannot read live audio, so this is the only way to hear a song. The
  master is rendered first, then each requested track with solo. The Renoise
  GUI is blocked while a render runs.

  A soloed send track still carries the tracks that feed it, so send tracks
  are not listened to. They get by-the-book rules only.

  Renoise's solo works through the mute states: a soloed track is the one that
  is left on, together with its group and the sends that it feeds. Solo is
  exclusive, and `solo_state` of the other tracks follows from it. So a job
  first clears any solo, puts the user's mute states back, and then solos one
  track. Tracks that the user muted are not rendered.

  A soloed track still runs through its group and through the master. So for
  the check after Apply, only the devices of Clippy on the measured track
  (and, for a group, on its members) stay on. Otherwise the master's limiter
  would show up in the result of every track. The user's own devices on a
  group or on the master do colour a track's measurement.

  Mute states and the bypass states of Clippy's devices are changed for the
  renders and are restored afterwards, also when a render is cancelled.
]]

local apply = require "src.apply"
local measure = require "src.dsp.measure"
local wav = require "src.dsp.wav"
local window = require "src.window"

local M = {}

---@class ListenOptions
---@field tracks integer[] Track indices to render with solo (sequencer and group tracks).
---@field master integer Index of the master track.
---@field range "song"|"busy"|"pattern" What to render: all of it, its busiest stretch, or the selected pattern.
---@field first integer? The first position in the sequence to render. With `last`, it replaces
---what `range` would choose. Check uses this to render what Listen rendered.
---@field last integer?
---@field with_devices boolean true keeps Clippy's devices active (for the check after Apply).
---@field on_progress fun(done: integer, total: integer, name: string, track: integer?)?
---@field on_done fun(measurements: table<integer, Measurement>?, problem: string?)

---@class ListenRun
---@field song renoise.Song
---@field opts ListenOptions
---@field jobs { track: integer?, name: string }[]
---@field first integer The first position in the sequence that the run renders.
---@field last integer The last one.
---@field selected_sequence integer Where the user was in the sequence. It is restored at the end.
---@field index integer
---@field mutes { track: renoise.Track, state: renoise.Track.MuteState }[] The mute state of each track at the start.
---@field owned { track: integer, device: renoise.AudioDevice, active: boolean }[]
---@field measurements table<integer, Measurement>
---@field path string
---@field phase "settle"|"render"|"measure"|"idle"
---@field settle_ticks integer Timer ticks since the states of the current job were set.
---@field rendering_seen boolean
---@field quiet_ticks integer
---@field routine thread?
---@field reader WavReader?

---@type ListenRun?
local run = nil

---@type { timer: fun(fn: fun(), ms: integer), stop_timer: fun(fn: fun()) }
local hooks

---Give the module its timer functions (`App.reg.timer` keeps reload clean).
---@param add_timer fun(fn: fun(), ms: integer)
---@param remove_timer fun(fn: fun())
function M.setup(add_timer, remove_timer)
  hooks = { timer = add_timer, stop_timer = remove_timer }
end

---@return boolean
function M.busy()
  return run ~= nil
end

local tick -- forward declaration

---Switch every solo off. Un-soloing one track changes the solo state of
---others: the members of a soloed group read as soloed too, and un-soloing
---one of them leaves the rest in a new solo state. So the tracks are scanned
---again after every change, until none is soloed. One pass over the tracks is
---not enough: it once left every track flagged as soloed, and the next solo
---then did nothing, so that tracks were measured as the whole mix.
---@param song renoise.Song
---@return boolean clear
local function clear_solo(song)
  for _ = 1, 4 * #song.tracks do
    local found = false
    for _, track in ipairs(song.tracks) do
      if track.type ~= renoise.Track.TRACK_TYPE_MASTER and track.solo_state then
        track.solo_state = false
        found = true
        break
      end
    end
    if not found then
      return true
    end
  end
  return false
end

---Clear any solo, then give every track the mute state it had at the start.
---A state belongs to its track, not to a track number: tracks can be added or
---removed while a run is going, and the numbers then point at other tracks.
---@param song renoise.Song
---@param mutes { track: renoise.Track, state: renoise.Track.MuteState }[]
local function restore_mutes(song, mutes)
  clear_solo(song)
  for _, track in ipairs(song.tracks) do
    if track.type ~= renoise.Track.TRACK_TYPE_MASTER then
      for _, saved in ipairs(mutes) do
        if rawequal(saved.track, track) then
          if track.mute_state ~= saved.state then
            track.mute_state = saved.state
          end
          break
        end
      end
    end
  end
end

---Put the song back as it was and report.
---@param problem string?
local function finish(problem)
  local finished = run
  if not finished then
    return
  end
  run = nil
  hooks.stop_timer(tick)
  if finished.reader then
    finished.reader:close()
  end
  -- Each part is protected on its own: a track or a device may be gone by now,
  -- and that must not keep the rest from being put back.
  pcall(restore_mutes, finished.song, finished.mutes)
  for _, entry in ipairs(finished.owned) do
    pcall(function()
      if entry.device.is_active ~= entry.active then
        entry.device.is_active = entry.active
      end
    end)
  end
  pcall(function()
    -- Rendering a pattern moves Renoise's position in the sequence.
    local positions = #finished.song.sequencer.pattern_sequence
    local wanted = math.min(finished.selected_sequence, positions)
    if finished.song.selected_sequence_index ~= wanted then
      finished.song.selected_sequence_index = wanted
    end
  end)
  os.remove(finished.path)
  local ok, err =
    pcall(finished.opts.on_done, (not problem) and finished.measurements or nil, problem)
  if not ok then
    -- The caller's own code failed with the result. Say so in the log, and
    -- hand the failure back as a problem, so that the dialog does not stay
    -- on "Listening" for ever.
    print("Clippy: error after listening: " .. tostring(err))
    pcall(finished.opts.on_done, nil, "Something went wrong after listening: " .. tostring(err))
  end
end

---True when track `index` is inside the group track `group_index`.
---@param song renoise.Song
---@param index integer
---@param group_index integer
---@return boolean
local function is_member(song, index, group_index)
  local group = song.tracks[group_index]
  local up = song.tracks[index].group_parent ---@type any
  while up do
    if rawequal(up, group) then
      return true
    end
    up = up.group_parent
  end
  return false
end

---True when a solo of track `index` left nothing else to hear: every other
---sequencer track is muted, except the ones inside `index` when it is a group.
---@param song renoise.Song
---@param index integer
---@return boolean
local function is_isolated(song, index)
  for other, track in ipairs(song.tracks) do
    local outside = other ~= index and not is_member(song, other, index)
    if
      outside
      and track.type == renoise.Track.TRACK_TYPE_SEQUENCER
      and track.mute_state == renoise.Track.MUTE_STATE_ACTIVE
    then
      return false
    end
  end
  return true
end

---True when a pattern track holds notes or commands at a position in the
---sequence, and its slot there is not muted.
---@param song renoise.Song
---@param index integer Track index.
---@param position integer
---@return boolean
local function plays_at(song, index, position)
  local sequencer = song.sequencer
  if sequencer:track_sequence_slot_is_muted(index, position) then
    return false
  end
  return not song:pattern(sequencer:pattern(position)):track(index).is_empty
end

---True when a track holds notes or commands in the part that a run renders.
---A track without them is silent there, so its render can be left out. That
---matters, because Renoise freezes for more than a second around each render.
---A group plays when one of its members does.
---@param song renoise.Song
---@param index integer
---@param first integer
---@param last integer
---@return boolean
local function plays(song, index, first, last)
  local track = song.tracks[index]
  if track.type == renoise.Track.TRACK_TYPE_GROUP then
    for other, member in ipairs(song.tracks) do
      if
        member.type == renoise.Track.TRACK_TYPE_SEQUENCER
        and is_member(song, other, index)
        and plays(song, other, first, last)
      then
        return true
      end
    end
    return false
  end
  for position = first, last do
    if plays_at(song, index, position) then
      return true
    end
  end
  return false
end

---True when sound can reach a track that holds no notes of its own. A plugin
---instrument can send its outputs to other tracks, and so can the effect
---chain of a sample. The API does not say where they go, so with any of these
---in the song, no track is taken to be silent.
---@param song renoise.Song
---@return boolean
local function may_route(song)
  for _, instrument in ipairs(song.instruments) do
    if instrument.plugin_properties.plugin_loaded then
      return true
    end
    for _, chain in ipairs(instrument.sample_device_chains) do
      if chain.output_routing ~= chain.available_output_routings[1] then
        return true
      end
    end
  end
  return false
end

---The busiest stretch of the song: where the most tracks play (src/window.lua).
---@param song renoise.Song
---@return integer first, integer last Positions in the sequence.
function M.busiest(song)
  local sequencer = song.sequencer
  local transport = song.transport
  local playing, seconds = {}, {}
  for position, pattern_index in ipairs(sequencer.pattern_sequence) do
    local set = {} ---@type table<integer, boolean>
    for index, track in ipairs(song.tracks) do
      if
        track.type == renoise.Track.TRACK_TYPE_SEQUENCER
        and track.mute_state == renoise.Track.MUTE_STATE_ACTIVE
        and plays_at(song, index, position)
      then
        set[index] = true
      end
    end
    playing[position] = set
    local lines = song:pattern(pattern_index).number_of_lines
    seconds[position] = lines / transport.lpb / transport.bpm * 60
  end
  return window.busiest(playing, seconds)
end

-- Renoise's audio engine takes changes of solo, mute and device states on its
-- own thread. A render that started in the same moment as such changes once
-- crashed Renoise inside its render code (33 tracks, 28 devices switched). So
-- each job sets its states first, then waits this long, then renders.
local SETTLE_TICKS = 8

---Set the solo, mute and device states for the current job. The render
---starts from the timer, after the states have settled.
local function start_job()
  local current = assert(run)
  local job = current.jobs[current.index]
  local song = current.song
  restore_mutes(song, current.mutes)
  if job.track then
    song.tracks[job.track].solo_state = true
    -- A measurement of the wrong sound is worse than none.
    if not is_isolated(song, job.track) then
      finish(("I could not solo %s, so I stopped."):format(job.name))
      return
    end
  end
  for _, entry in ipairs(current.owned) do
    local on = current.opts.with_devices
      and (job.track == nil or entry.track == job.track or is_member(song, entry.track, job.track))
    if entry.device.is_active ~= on then
      entry.device.is_active = on
    end
  end
  if current.opts.on_progress then
    current.opts.on_progress(current.index - 1, #current.jobs, job.name, job.track)
  end
  current.phase = "settle"
  current.settle_ticks = 0
end

---Start the render of the current job.
local function render_job()
  local current = assert(run)
  local song = current.song
  local options = { sample_rate = 44100, bit_depth = 32, priority = "high" }
  local positions = #song.sequencer.pattern_sequence
  if current.first > 1 or current.last < positions then
    -- Every render of a run takes the same part, also when the user moves to
    -- another place in the song in the meantime.
    local last = math.min(current.last, positions)
    local first = math.min(current.first, last)
    local pattern = song:pattern(song.sequencer:pattern(last))
    options.start_pos = renoise.SongPos(first, 1)
    options.end_pos = renoise.SongPos(last, pattern.number_of_lines)
  end
  current.phase = "render"
  current.rendering_seen = false
  current.quiet_ticks = 0
  local ok, err = song:render(options, current.path, function()
    -- Rendering succeeded. Measure the file in slices, on the timer.
    local active = run
    if active ~= current then
      return
    end
    local reader, problem = wav.open(current.path)
    if not reader then
      finish("The rendered file could not be read: " .. tostring(problem))
      return
    end
    current.reader = reader
    local blocks = 0
    current.routine = coroutine.create(function()
      return measure.analyze(reader, {
        step = function()
          blocks = blocks + 1
          if blocks % 48 == 0 then
            coroutine.yield()
          end
        end,
      })
    end)
    current.phase = "measure"
  end)
  if not ok then
    finish("Renoise could not start the render: " .. tostring(err))
  end
end

---One step of the run: wait, watch the render, or measure a slice.
local function step()
  local current = run
  if not current then
    return
  end
  if current.phase == "settle" then
    current.settle_ticks = current.settle_ticks + 1
    if current.settle_ticks >= SETTLE_TICKS then
      render_job()
    end
  elseif current.phase == "render" then
    -- The callback of `render` only runs on success. A render that was
    -- cancelled just stops, so watch for that here.
    if current.song.rendering then
      current.rendering_seen = true
      current.quiet_ticks = 0
    else
      current.quiet_ticks = current.quiet_ticks + 1
      if current.quiet_ticks > 20 then
        finish "The render was cancelled."
      end
    end
  elseif current.phase == "measure" and current.routine then
    local ok, result = coroutine.resume(current.routine)
    if not ok then
      finish("The measurement failed: " .. tostring(result))
    elseif coroutine.status(current.routine) == "dead" then
      local job = current.jobs[current.index]
      current.measurements[job.track or current.opts.master] = result
      current.reader:close()
      current.reader = nil
      current.routine = nil
      current.index = current.index + 1
      if current.index > #current.jobs then
        finish(nil)
      else
        start_job()
      end
    end
  end
end

---The timer function. Renoise shows an error popup for an error in a timer
---and keeps calling it, so an error ends the run here and restores the song.
function tick()
  local ok, err = pcall(step)
  if not ok then
    pcall(finish, "Listening failed: " .. tostring(err))
  end
end

---Start listening. The result arrives through `opts.on_done`.
---@param song renoise.Song
---@param opts ListenOptions
---@return boolean started, string? reason
---@return integer? first, integer? last The positions in the sequence that the run renders.
function M.start(song, opts)
  if run then
    return false, "Clippy is already listening."
  end
  if song.rendering then
    return false, "Renoise is rendering already."
  end
  ---@type ListenRun
  local new = {
    song = song,
    opts = opts,
    jobs = { { track = nil, name = "the whole mix" } },
    first = 1,
    last = #song.sequencer.pattern_sequence,
    selected_sequence = song.selected_sequence_index,
    index = 1,
    mutes = {},
    owned = {},
    measurements = {},
    path = os.tmpname "wav",
    phase = "idle",
    settle_ticks = 0,
    rendering_seen = false,
    quiet_ticks = 0,
  }
  -- A solo that is still on would hide most of the mix. It is switched off,
  -- as the solo button itself would do, before the mute states are saved.
  clear_solo(song)
  if opts.first and opts.last then
    new.first = math.max(1, math.min(opts.first, new.last))
    new.last = math.max(new.first, math.min(opts.last, new.last))
  elseif opts.range == "pattern" then
    new.first, new.last = new.selected_sequence, new.selected_sequence
  elseif opts.range == "busy" then
    new.first, new.last = M.busiest(song)
  end
  local routed = may_route(song)
  for _, index in ipairs(opts.tracks) do
    local track = song.tracks[index]
    -- A track that the user muted stays out of the mix, so it is not measured.
    -- A track without notes in the rendered part is known to be silent, so it
    -- is not rendered. That holds only when nothing can route sound to it.
    if track and track.mute_state == renoise.Track.MUTE_STATE_ACTIVE then
      if routed or plays(song, index, new.first, new.last) then
        new.jobs[#new.jobs + 1] = { track = index, name = track.name }
      else
        new.measurements[index] = measure.silence()
      end
    end
  end
  for index, track in ipairs(song.tracks) do
    if track.type ~= renoise.Track.TRACK_TYPE_MASTER then
      new.mutes[#new.mutes + 1] = { track = track, state = track.mute_state }
    end
    for _, entry in ipairs(apply.owned(track)) do
      new.owned[#new.owned + 1] =
        { track = index, device = entry.device, active = entry.device.is_active }
    end
  end
  run = new
  hooks.timer(tick, 50)
  local ok, err = pcall(start_job)
  if not ok then
    pcall(finish, "Listening could not start: " .. tostring(err))
  end
  return true, nil, new.first, new.last
end

---Stop listening and restore the song.
function M.cancel()
  if run then
    pcall(function()
      run.song:cancel_rendering()
    end)
    finish "Listening was stopped."
  end
end

---Measure one WAV file in slices, without blocking Renoise. Used for the
---reference track.
---@param path string
---@param on_done fun(m: Measurement?, problem: string?)
---@return boolean started
function M.measure_file(path, on_done)
  local reader, problem = wav.open(path)
  if not reader then
    on_done(nil, problem)
    return false
  end
  local blocks = 0
  local routine = coroutine.create(function()
    return measure.analyze(reader, {
      step = function()
        blocks = blocks + 1
        if blocks % 48 == 0 then
          coroutine.yield()
        end
      end,
    })
  end)
  local function step()
    local ok, result = coroutine.resume(routine)
    if not ok then
      hooks.stop_timer(step)
      reader:close()
      on_done(nil, tostring(result))
    elseif coroutine.status(routine) == "dead" then
      hooks.stop_timer(step)
      reader:close()
      on_done(result, nil)
    end
  end
  hooks.timer(step, 30)
  return true
end

return M
