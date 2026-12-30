--[[
  Development only: turns the current song into a small test song with known
  faults, so that Flat Top has something to find.

    just eval 'return require("dev.testsong").build()'

  It replaces every sequencer track, the first eight instruments and pattern 1
  of the *current* song. Run it on an empty song only.

  Faults that are built in on purpose:
    Kick    a 320 Hz tone under the hit (mud)
    Snare   a ringing 1 kHz tone (sharp peak)
    HH      a 200 Hz clank under the noise (needs the 600 Hz high-pass)
    Bass    a stereo sample with a detuned right channel (bass not centred)
    Gtr     loud in 1 to 5 kHz (masks the vocal)
    Track 06 (instrument "lead vox take 3")  40 Hz rumble and a 3 kHz peak
    Track 07 (no hints in any name)  a plain pad, so the role guess is weak
    Master  the sum is too hot and clips
]]

local M = {}

local RATE = 44100

---@param name string
---@param channels integer
---@param seconds number
---@param fn fun(t: number, i: integer, channel: integer): number
---@param instrument renoise.Instrument
---@return renoise.Sample
local function make_sample(instrument, name, channels, seconds, fn)
  local sample = instrument:insert_sample_at(1)
  sample.name = name
  local frames = math.floor(seconds * RATE)
  local buffer = sample.sample_buffer
  buffer:create_sample_data(RATE, 16, channels, frames)
  buffer:prepare_sample_data_changes(false)
  for c = 1, channels do
    for i = 1, frames do
      local v = fn((i - 1) / RATE, i, c)
      buffer:set_sample_data(c, i, math.max(-1, math.min(1, v)))
    end
  end
  buffer:finalize_sample_data_changes()
  return sample
end

local function noise()
  return math.random() * 2 - 1
end

local TWO_PI = 2 * math.pi

local builders = {}

function builders.kick(instrument)
  instrument.name = "kick 909"
  make_sample(instrument, "kick", 1, 0.45, function(t)
    -- The pitch falls from 155 Hz to 45 Hz.
    local phase = TWO_PI * (45 * t + 110 * (1 - math.exp(-t * 28)) / 28)
    local body = math.sin(phase) * math.exp(-t * 7)
    local click = (t < 0.004) and noise() * 0.5 or 0
    local mud = 0.45 * math.sin(TWO_PI * 320 * t) * math.exp(-t * 6)
    return 0.8 * body + click + mud
  end)
end

function builders.snare(instrument)
  instrument.name = "snare tight"
  make_sample(instrument, "snare", 1, 0.3, function(t)
    local tone = 0.5 * math.sin(TWO_PI * 190 * t) * math.exp(-t * 22)
    local hiss = 0.5 * noise() * math.exp(-t * 16)
    local ring = 0.5 * math.sin(TWO_PI * 1000 * t) * math.exp(-t * 5)
    return tone + hiss + ring
  end)
end

function builders.hats(instrument)
  instrument.name = "closed hh"
  local last = 0
  make_sample(instrument, "hat", 1, 0.12, function(t)
    local n = noise()
    local high = n - last -- first difference: a crude high-pass
    last = n
    local clank = 0.5 * math.sin(TWO_PI * 200 * t) * math.exp(-t * 30)
    return 0.45 * high * math.exp(-t * 45) + clank
  end)
end

function builders.bass(instrument)
  instrument.name = "saw bass"
  local period = 168 -- frames per cycle: 262.5 Hz, close to C-4
  local frames = period * 262
  local sample = make_sample(instrument, "saw", 2, frames / RATE, function(_, i, channel)
    local p = (channel == 1) and period or (period * 1.012)
    local saw = 2 * (((i - 1) / p) % 1) - 1
    local soft = math.sin(TWO_PI * (i - 1) / p)
    return 0.35 * saw + 0.45 * soft
  end)
  sample.loop_mode = renoise.Sample.LOOP_MODE_FORWARD
  sample.loop_start = 1
  sample.loop_end = frames
end

function builders.guitar(instrument)
  instrument.name = "gtr pluck"
  local delay = {}
  local length = 268 -- about 164.8 Hz
  for i = 1, length do
    delay[i] = noise()
  end
  local pos, prev = 1, 0
  make_sample(instrument, "pluck", 1, 1.2, function()
    local out = delay[pos]
    local filtered = 0.5 * (out + prev) * 0.996
    prev = out
    delay[pos] = filtered
    pos = pos % length + 1
    return 0.9 * out
  end)
end

function builders.vocal(instrument)
  instrument.name = "lead vox take 3"
  local sample = make_sample(instrument, "ahh", 1, 1.0, function(t)
    local v = 0
    -- A voiced source: harmonics of 220 Hz shaped by three formants.
    for h = 1, 30 do
      local f = 220 * h
      local function formant(centre, width, gain)
        local d = (f - centre) / width
        return gain * math.exp(-d * d)
      end
      local a = (0.6 / h)
        + formant(700, 180, 0.5)
        + formant(1200, 220, 0.35)
        + formant(3000, 160, 0.9)
      v = v + a * math.sin(TWO_PI * f * t + h)
    end
    local rumble = 0.35 * math.sin(TWO_PI * 40 * t)
    return 0.16 * v + rumble
  end)
  sample.loop_mode = renoise.Sample.LOOP_MODE_FORWARD
  sample.loop_start = 1
  sample.loop_end = math.floor(220 * 1.0) * math.floor(RATE / 220) -- whole cycles, close enough
end

function builders.pad(instrument)
  instrument.name = "Untitled"
  local period = 168
  local frames = period * 262
  local sample = make_sample(instrument, "wave", 1, frames / RATE, function(_, i)
    local v = 0
    for h = 1, 9, 2 do
      v = v + math.sin(TWO_PI * h * (i - 1) / period) / (h * h)
    end
    return 0.5 * v
  end)
  sample.loop_mode = renoise.Sample.LOOP_MODE_FORWARD
  sample.loop_start = 1
  sample.loop_end = frames
end

-- name, builder, volume (linear prefx), notes: { line, note value }
local C4 = 48
local LAYOUT = {
  {
    name = "Kick",
    build = "kick",
    notes = { [1] = C4, [17] = C4, [33] = C4, [49] = C4, [59] = C4 },
  },
  { name = "Snare", build = "snare", notes = { [9] = C4, [25] = C4, [41] = C4, [57] = C4 } },
  { name = "HH", build = "hats", every = 4, note = C4 },
  {
    name = "Bass",
    build = "bass",
    notes = { [1] = 12, [13] = 12, [17] = 15, [33] = 10, [49] = 17, [57] = 19 },
  },
  {
    name = "Gtr",
    build = "guitar",
    notes = {
      [1] = 48,
      [5] = 55,
      [9] = 60,
      [17] = 51,
      [25] = 58,
      [33] = 46,
      [41] = 53,
      [49] = 53,
      [57] = 60,
    },
  },
  { name = "Track 06", build = "vocal", notes = { [5] = 48, [21] = 51, [37] = 46, [53] = 53 } },
  { name = "Track 07", build = "pad", notes = { [1] = 36, [33] = 34 } },
}

---Rebuild the current song as the Flat Top test song.
---@return string
function M.build()
  local song = renoise.song()
  assert(song, "no song")
  math.randomseed(514)

  -- Tracks: remove groups and all sequencer tracks but one, then add the layout.
  for i = song.sequencer_track_count, 1, -1 do
    if song.tracks[i].type == renoise.Track.TRACK_TYPE_GROUP then
      song:delete_group_at(i)
    end
  end
  while song.sequencer_track_count > 1 do
    song:delete_track_at(1)
  end
  while song.send_track_count > 1 do
    song:delete_track_at(#song.tracks)
  end
  for _ = 2, #LAYOUT do
    song:insert_track_at(song.sequencer_track_count + 1)
  end
  for i, entry in ipairs(LAYOUT) do
    local track = song.tracks[i]
    track.name = entry.name
    while #track.devices > 1 do
      track:delete_device_at(2)
    end
  end

  -- Instruments.
  while #song.instruments < #LAYOUT do
    song:insert_instrument_at(#song.instruments + 1)
  end
  for i, entry in ipairs(LAYOUT) do
    local instrument = song.instruments[i]
    instrument:clear()
    builders[entry.build](instrument)
  end

  -- Pattern 1: 64 lines.
  local pattern = song:pattern(song.sequencer:pattern(1))
  pattern:clear()
  pattern.number_of_lines = 64
  for i, entry in ipairs(LAYOUT) do
    local lines = pattern:track(i)
    local notes = entry.notes
    if entry.every then
      notes = {}
      for line = 1, 64, entry.every do
        notes[line] = entry.note
      end
    end
    for line, note in pairs(notes) do
      local column = lines:line(line):note_column(1)
      column.note_value = note
      column.instrument_value = i - 1
    end
  end

  -- Group the three drum tracks. The group track lands after its members.
  song:insert_group_at(4)
  for _ = 1, 3 do
    song:add_track_to_group(1, 4)
  end
  song.tracks[4].name = "Drums"

  -- The send track gets a reverb, and the snare feeds it.
  local send = song.tracks[#song.tracks]
  send.name = "Reverb"
  while #send.devices > 1 do
    send:delete_device_at(2)
  end
  send:insert_device_at("Audio/Effects/Native/Reverb", 2)
  local snare = song.tracks[2]
  snare:insert_device_at("Audio/Effects/Native/#Send", 2)

  -- Make the sum too hot, so that the master clips.
  local master = song.tracks[song.sequencer_track_count + 1]
  while #master.devices > 1 do
    master:delete_device_at(2)
  end
  for i = 1, song.sequencer_track_count do
    local track = song.tracks[i]
    if track.type == renoise.Track.TRACK_TYPE_SEQUENCER then
      track.prefx_volume.value = math.min(track.prefx_volume.value_max, 1.25)
    end
  end

  local names = {}
  for i, track in ipairs(song.tracks) do
    names[#names + 1] = ("%d:%s"):format(i, track.name)
  end
  return table.concat(names, " ")
end

return M
