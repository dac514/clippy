--[[
  Stand-ins for a song, for tests. The parameter defaults of the devices are a
  dump of Renoise 3.5.5.
]]

local devices = require "src.devices"
local hand = require "src.hand"

local M = {}

---@type table<string, number[]>
M.DEFAULTS = {
  dc = { 0, 0 },
  hp = { 0, 1, 0.125, 0, 0.0078125 },
  eq = {},
  comp = { -12, 0.21052630245686, 0.020010007545352, 0.15656390786171, 0, 10 },
  mono = { 0.5, 0 },
  room = { 1, 0.4, 0.7, 0.2, 1 },
  trim = { 1, 0.5 },
  max = { 0, -0.02, 1, 80, 0 },
}
for band, freq in ipairs { 50, 100, 300, 600, 1200, 2000, 3000.25, 5000, 10000, 15000 } do
  M.DEFAULTS.eq[band] = 0
  M.DEFAULTS.eq[10 + band] = freq
  M.DEFAULTS.eq[20 + band] = (band == 1 or band == 10) and 1 or 2
end

---A move, with the required fields filled in.
---@param fields table
---@return Move
function M.move(fields)
  ---@type Move
  local move =
    { id = "m", kind = "fault", device = "eq", on = true, label = "", rule = "", reason = "" }
  for key, value in pairs(fields) do
    move[key] = value
  end
  return move
end

---A device of the user.
---@param name string
---@return SongDevice
function M.device(name)
  return {
    name = name,
    display_name = name,
    path = "Audio/Effects/Native/" .. name,
    owned = false,
    active = true,
  }
end

---One of Clippy's devices, as it is in the song after an Apply.
---@param spec DeviceSpec
---@return SongDevice
function M.applied(spec)
  local values = {}
  for index, value in ipairs(M.DEFAULTS[spec.key]) do
    values[index] = value
  end
  for _, param in ipairs(spec.params) do
    values[param.index] = param.value
  end
  return {
    name = spec.path:match "[^/]+$",
    display_name = spec.name,
    path = spec.path,
    owned = true,
    active = true,
    values = values,
  }
end

---All of Clippy's devices for a track plan, as they are after an Apply.
---@param track_plan TrackPlan
---@return SongDevice[]
function M.chain(track_plan)
  local chain = {}
  for i, spec in ipairs((devices.build(track_plan))) do
    chain[i] = M.applied(spec)
  end
  return chain
end

---What src/apply.lua does to the song, on a stand-in.
---@param info SongInfo Its device chains are changed.
---@param plan Plan
---@param written Written What the last Apply put into the song.
---@return Written now
function M.apply(info, plan, written)
  local now = {}
  for _, track_plan in ipairs(plan.tracks) do
    local old, rest = {}, {}
    for _, device in ipairs(info.tracks[track_plan.track].devices) do
      old[device.display_name] = device
      rest[#rest + 1] = (not device.owned) and device or nil
    end
    local chain, records = rest, {}
    for _, spec in ipairs((devices.build(track_plan))) do
      local device = old[spec.name]
      if device then
        for _, param in ipairs(spec.params) do
          device.values[param.index] = param.value
        end
      else
        device = M.applied(spec)
      end
      chain[#chain + 1] = device
      local record = {
        key = spec.key,
        asked = {},
        values = hand.copy(device.values),
        seen = hand.copy(device.values),
        moves = {},
        labels = {},
        edited = {},
        bands = {},
      }
      for i, move in ipairs(spec.moves) do
        record.moves[i] = move.id
        record.labels[move.id] = move.label
        record.edited[move.id] = move.hand
      end
      for band, moves in pairs(spec.bands or {}) do
        record.bands[band] = {}
        for i, move in ipairs(moves) do
          record.bands[band][i] = move.id
        end
      end
      records[spec.name] = record
    end
    for name, record in pairs(written[track_plan.track] or {}) do
      if record.gone and not records[name] then
        records[name] = record
      end
    end
    info.tracks[track_plan.track].devices = chain
    now[track_plan.track] = records
  end
  return now
end

---@param index integer
---@param name string
---@param fields table?
---@return SongTrack
function M.track(index, name, fields)
  ---@type SongTrack
  local entry = {
    index = index,
    name = name,
    type = "sequencer",
    depth = 0,
    instruments = {},
    samples = {},
    has_reverb = false,
    devices = {},
  }
  for key, value in pairs(fields or {}) do
    entry[key] = value
  end
  return entry
end

return M
