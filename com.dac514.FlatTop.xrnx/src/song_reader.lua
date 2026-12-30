--[[
  Reads the song into plain tables (`SongInfo`, see src/plan.lua), so that the
  pure modules never touch `renoise.*`.
]]

local devices = require "src.devices"

local M = {}

local TYPE_NAMES = {
  [renoise.Track.TRACK_TYPE_SEQUENCER] = "sequencer",
  [renoise.Track.TRACK_TYPE_GROUP] = "group",
  [renoise.Track.TRACK_TYPE_SEND] = "send",
  [renoise.Track.TRACK_TYPE_MASTER] = "master",
}

-- Reading every line of a long song takes time. A track's instruments are
-- usually clear after a few hundred lines, so the scan stops there.
local MAX_LINES_PER_TRACK = 4000
local MAX_INSTRUMENTS_PER_TRACK = 4
local MAX_SAMPLE_NAMES = 6

---The instruments that a sequencer track plays, most used first.
---@param song renoise.Song
---@param track_index integer
---@return integer[] instrument indices (1-based)
local function instruments_of(song, track_index)
  local counts = {} ---@type table<integer, integer>
  local steps = 0
  for _, column in song.pattern_iterator:note_columns_in_track(track_index, true) do
    steps = steps + 1
    if steps > MAX_LINES_PER_TRACK then
      break
    end
    local value = column.instrument_value
    if value < 255 then
      counts[value + 1] = (counts[value + 1] or 0) + 1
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

---@param song renoise.Song
---@return SongInfo
function M.read(song)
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
      devices = {},
    }
    for i = 2, #track.devices do
      local device = track.devices[i]
      entry.devices[#entry.devices + 1] = {
        name = device.name,
        display_name = device.display_name,
        path = device.device_path,
        owned = devices.is_owned(device.display_name),
        active = device.is_active,
      }
      if device.name:lower():find("reverb", 1, true) or device.name == "Convolver" then
        entry.has_reverb = true
      end
    end
    if entry.type == "sequencer" then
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
  return info
end

return M
