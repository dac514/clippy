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
  the check after Apply, only the devices of Flat Top on the measured track
  (and, for a group, on its members) stay on. Otherwise the master's limiter
  would show up in the result of every track. The user's own devices on a
  group or on the master do colour a track's measurement.

  Mute states and the bypass states of Flat Top's devices are changed for the
  renders and are restored afterwards, also when a render is cancelled.
]]

local apply = require "src.apply"
local measure = require "src.dsp.measure"
local wav = require "src.dsp.wav"

local M = {}

---@class ListenOptions
---@field tracks integer[] Track indices to render with solo (sequencer and group tracks).
---@field master integer Index of the master track.
---@field range "song"|"pattern" What to render.
---@field with_devices boolean true keeps Flat Top's devices active (for the check after Apply).
---@field on_progress fun(done: integer, total: integer, name: string)?
---@field on_done fun(measurements: table<integer, Measurement>?, problem: string?)

---@class ListenRun
---@field song renoise.Song
---@field opts ListenOptions
---@field jobs { track: integer?, name: string }[]
---@field index integer
---@field mutes table<integer, renoise.Track.MuteState>
---@field owned { track: integer, device: renoise.AudioDevice, active: boolean }[]
---@field measurements table<integer, Measurement>
---@field path string
---@field phase "render"|"measure"|"idle"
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

---Clear any solo, then give every track the mute state it had at the start.
---@param song renoise.Song
---@param mutes table<integer, renoise.Track.MuteState>
local function restore_mutes(song, mutes)
  for _, track in ipairs(song.tracks) do
    -- Un-soloing one track changes the solo state of the others, so each
    -- state is read just before it is changed.
    if track.type ~= renoise.Track.TRACK_TYPE_MASTER and track.solo_state then
      track.solo_state = false
    end
  end
  for index, track in ipairs(song.tracks) do
    local wanted = mutes[index]
    if wanted and track.type ~= renoise.Track.TRACK_TYPE_MASTER and track.mute_state ~= wanted then
      track.mute_state = wanted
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
  pcall(function()
    restore_mutes(finished.song, finished.mutes)
    for _, entry in ipairs(finished.owned) do
      entry.device.is_active = entry.active
    end
  end)
  os.remove(finished.path)
  if problem then
    finished.opts.on_done(nil, problem)
  else
    finished.opts.on_done(finished.measurements, nil)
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

---Start the render of the current job.
local function start_job()
  local current = assert(run)
  local job = current.jobs[current.index]
  local song = current.song
  restore_mutes(song, current.mutes)
  if job.track then
    song.tracks[job.track].solo_state = true
  end
  for _, entry in ipairs(current.owned) do
    local on = current.opts.with_devices
      and (job.track == nil or entry.track == job.track or is_member(song, entry.track, job.track))
    if entry.device.is_active ~= on then
      entry.device.is_active = on
    end
  end
  if current.opts.on_progress then
    current.opts.on_progress(current.index - 1, #current.jobs, job.name)
  end
  local options = { sample_rate = 44100, bit_depth = 32, priority = "high" }
  if current.opts.range == "pattern" then
    local sequence = song.selected_sequence_index
    local pattern = song:pattern(song.sequencer:pattern(sequence))
    options.start_pos = renoise.SongPos(sequence, 1)
    options.end_pos = renoise.SongPos(sequence, pattern.number_of_lines)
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

function tick()
  local current = run
  if not current then
    return
  end
  if current.phase == "render" then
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

---Start listening. The result arrives through `opts.on_done`.
---@param song renoise.Song
---@param opts ListenOptions
---@return boolean started, string? reason
function M.start(song, opts)
  if run then
    return false, "Flat Top is already listening."
  end
  if song.rendering then
    return false, "Renoise is rendering already."
  end
  ---@type ListenRun
  local new = {
    song = song,
    opts = opts,
    jobs = { { track = nil, name = "the whole mix" } },
    index = 1,
    mutes = {},
    owned = {},
    measurements = {},
    path = os.tmpname "wav",
    phase = "idle",
    rendering_seen = false,
    quiet_ticks = 0,
  }
  for _, index in ipairs(opts.tracks) do
    local track = song.tracks[index]
    -- A track that the user muted stays out of the mix, so it is not measured.
    if track and track.mute_state == renoise.Track.MUTE_STATE_ACTIVE then
      new.jobs[#new.jobs + 1] = { track = index, name = track.name }
    end
  end
  for index, track in ipairs(song.tracks) do
    if track.type ~= renoise.Track.TRACK_TYPE_MASTER then
      new.mutes[index] = track.mute_state
    end
    for _, entry in ipairs(apply.owned(track)) do
      new.owned[#new.owned + 1] =
        { track = index, device = entry.device, active = entry.device.is_active }
    end
  end
  run = new
  hooks.timer(tick, 50)
  start_job()
  return true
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
