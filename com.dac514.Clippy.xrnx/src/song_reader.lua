--[[
  Reads the song into plain tables (`SongInfo`, see src/plan.lua), so that the
  pure modules never touch `renoise.*`.
]]

local devices = require "src.devices"
local solo = require "src.solo"

local M = {}

local TYPE_NAMES = {
  [renoise.Track.TRACK_TYPE_SEQUENCER] = "sequencer",
  [renoise.Track.TRACK_TYPE_GROUP] = "group",
  [renoise.Track.TRACK_TYPE_SEND] = "send",
  [renoise.Track.TRACK_TYPE_MASTER] = "master",
}

-- Looking at pattern lines is slow: a first version that walked through up to
-- 4000 lines of each track took 3.8 seconds on a song with 33 tracks. What a
-- track plays is usually clear after a few notes, so the scan skips empty
-- patterns and stops early.
local MAX_NOTES_PER_TRACK = 32
local MAX_LINES_PER_TRACK = 512
local MAX_INSTRUMENTS_PER_TRACK = 4
local MAX_SAMPLE_NAMES = 6

---The instruments that a sequencer track plays, most used first.
---@param song renoise.Song
---@param track_index integer
---@return integer[] instrument indices (1-based)
local function instruments_of(song, track_index)
  local counts = {} ---@type table<integer, integer>
  local notes, lines = 0, 0
  local seen = {} ---@type table<integer, boolean>
  for _, pattern_index in ipairs(song.sequencer.pattern_sequence) do
    if notes >= MAX_NOTES_PER_TRACK or lines >= MAX_LINES_PER_TRACK then
      break
    end
    if not seen[pattern_index] then
      seen[pattern_index] = true
      local pattern = song:pattern(pattern_index)
      local pattern_track = pattern:track(track_index)
      if not pattern_track.is_empty then
        for line_index = 1, pattern.number_of_lines do
          local line = pattern_track:line(line_index)
          lines = lines + 1
          if not line.is_empty then
            for _, column in ipairs(line.note_columns) do
              local value = column.instrument_value
              if value < 255 then
                counts[value + 1] = (counts[value + 1] or 0) + 1
                notes = notes + 1
              end
            end
          end
          if notes >= MAX_NOTES_PER_TRACK or lines >= MAX_LINES_PER_TRACK then
            break
          end
        end
      end
    end
  end
  local list = {}
  for index in pairs(counts) do
    list[#list + 1] = index
  end
  table.sort(list, function(a, b)
    if counts[a] ~= counts[b] then
      return counts[a] > counts[b]
    end
    return a < b
  end)
  for i = #list, MAX_INSTRUMENTS_PER_TRACK + 1, -1 do
    list[i] = nil
  end
  return list
end

---The parameter values of one of Clippy's devices, and which are automated.
---@param device renoise.AudioDevice
---@return table<integer, number> values
---@return table<integer, boolean>? automated
local function values_of(device)
  local values, automated = {}, nil
  for index, parameter in ipairs(device.parameters) do
    values[index] = parameter.value
    if parameter.is_automated then
      automated = automated or {}
      automated[index] = true
    end
  end
  return values, automated
end

---@param song renoise.Song
---@param previous SongInfo? An earlier reading of the same song. What its tracks play is
---taken from there when the tracks are still the same, so only the devices are read again.
---@return SongInfo
function M.read(song, previous)
  if previous and #previous.tracks ~= #song.tracks then
    previous = nil
  end
  ---@type SongInfo
  local info = { tracks = {}, bpm = song.transport.bpm }
  local tracks = song.tracks
  for index, track in ipairs(tracks) do
    local parent, depth = nil, 0
    local group = track.group_parent
    if group then
      for other = index + 1, #tracks do
        if rawequal(tracks[other], group) then
          parent = other
          break
        end
      end
      local up = group ---@type any
      while up do
        depth = depth + 1
        up = up.group_parent
      end
    end
    ---@type SongTrack
    local entry = {
      index = index,
      name = track.name,
      type = TYPE_NAMES[track.type] or "sequencer",
      parent = parent,
      depth = depth,
      instruments = {},
      samples = {},
      has_reverb = false,
      soloed = track.type ~= renoise.Track.TRACK_TYPE_MASTER and track.solo_state or false,
      devices = {},
    }
    if entry.type == "master" then
      -- An automated fader has no one value. Check finds out what it does to the peaks.
      local fader = track.postfx_volume
      entry.fader_db = (fader.is_automated or fader.value <= 0) and 0
        or 20 * math.log10(fader.value)
    end
    local chain, names = track.devices, {}
    for i = 2, #chain do
      names[i] = chain[i].display_name
    end
    names[1] = "" -- the track's own volume and panning
    local owned = devices.owned_in(names)
    for i = 2, #chain do
      local device = chain[i]
      ---@type SongDevice
      local found = {
        name = device.name,
        display_name = names[i],
        path = device.device_path,
        owned = owned[i] == true,
        active = device.is_active,
      }
      if found.owned then
        found.values, found.automated = values_of(device)
      end
      entry.devices[#entry.devices + 1] = found
      if device.name:lower():find("reverb", 1, true) or device.name == "Convolver" then
        entry.has_reverb = true
      end
    end
    local known = previous and previous.tracks[index]
    if known and known.name == entry.name and known.type == entry.type then
      entry.instruments, entry.samples = known.instruments, known.samples
    elseif entry.type == "sequencer" then
      for _, instrument_index in ipairs(instruments_of(song, index)) do
        local instrument = song.instruments[instrument_index]
        if instrument then
          entry.instruments[#entry.instruments + 1] = instrument.name
          for s = 1, math.min(#instrument.samples, MAX_SAMPLE_NAMES) do
            entry.samples[#entry.samples + 1] = instrument.samples[s].name
          end
        end
      end
    end
    info.tracks[index] = entry
  end
  local chosen = solo.chosen(info.tracks, solo.last(song))
  for index, track in ipairs(info.tracks) do
    track.soloed = chosen[index] == true
  end
  return info
end

return M
