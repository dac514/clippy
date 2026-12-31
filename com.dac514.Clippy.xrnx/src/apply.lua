--[[
  Puts a plan into the song, and takes it back.

  The ownership rule: Clippy inserts and edits only its own devices, which have
  one of the names in `devices.KEYS` after `devices.MARK`. It never changes or
  deletes any other device.

  A second Apply writes only what differs from the plan. A device that is up to
  date is not touched, and neither is an automated parameter, a parameter that
  the plan does not mention, or the on/off switch of a device.

  Before every Apply the state of Clippy's devices is recorded. "Take it
  back" restores that record. It does not depend on Renoise's undo history,
  so it also works after other edits. Apply still names an undo step, so
  Ctrl+Z works where Renoise records it.
]]

local devices = require "src.devices"

local M = {}

---@class DeviceRecord
---@field index integer? Where the device sat in the chain.
---@field path string
---@field name string
---@field data string Preset data.
---@field active boolean

---@class ApplyRecord
---@field tracks table<integer, DeviceRecord[]> Clippy's devices per track index, before the Apply.
---@field track_count integer
---@field keep table? What the session wants back together with the devices.

---@type ApplyRecord[]
M.history = {}
M.MAX_HISTORY = 20

---Forget all records, for example when another song is loaded.
function M.reset()
  M.history = {}
end

---Clippy's devices on a track, in chain order.
---@param track renoise.Track
---@return { index: integer, name: string, device: renoise.AudioDevice }[]
function M.owned(track)
  local chain, names = track.devices, { "" }
  for index = 2, #chain do
    names[index] = chain[index].display_name
  end
  local mine = devices.owned_in(names)
  local out = {}
  for index = 2, #chain do
    if mine[index] then
      out[#out + 1] = { index = index, name = names[index], device = chain[index] }
    end
  end
  return out
end

---Where a new device goes when the track holds none of Clippy's devices:
---at the end of the chain, but before send devices at the end, because a send
---can mute everything after it.
---@param track renoise.Track
---@return integer
local function base_position(track)
  local position = #track.devices + 1
  while position > 2 do
    local name = track.devices[position - 1].name
    if name:sub(1, 1) == "#" and name:find("Send", 1, true) then
      position = position - 1
    else
      break
    end
  end
  return position
end

---@param track renoise.Track
---@return DeviceRecord[]
local function record_track(track)
  local records = {}
  for _, entry in ipairs(M.owned(track)) do
    local device = entry.device
    records[#records + 1] = {
      index = entry.index,
      path = device.device_path,
      name = entry.name,
      data = device.active_preset_data,
      active = device.is_active,
    }
  end
  return records
end

---@param track renoise.Track
local function remove_owned(track)
  local owned = M.owned(track)
  for i = #owned, 1, -1 do
    track:delete_device_at(owned[i].index)
  end
end

---Set one parameter. When the spec carries the value that the device should
---show and the device shows something else, search for the right value.
---@param device renoise.AudioDevice
---@param spec ParamSpec
---@return boolean corrected
local function set_parameter(device, spec)
  local parameter = device:parameter(spec.index)
  local lo, hi = parameter.value_min, parameter.value_max
  parameter.value = math.max(lo, math.min(hi, spec.value))
  if not spec.display then
    return false
  end
  local shown = devices.parse_display(parameter.value_string)
  if devices.display_matches(shown, spec.display) then
    return false
  end
  -- The curve is not what was expected. Shown values rise with the raw value.
  for _ = 1, 40 do
    local mid = (lo + hi) / 2
    parameter.value = mid
    shown = devices.parse_display(parameter.value_string)
    if not shown then
      break
    end
    if shown < spec.display then
      lo = mid
    else
      hi = mid
    end
  end
  return true
end

---The record of a device that now holds what the plan asks for.
---@param device renoise.AudioDevice
---@param spec DeviceSpec
---@return WrittenDevice
local function describe(device, spec)
  ---@type WrittenDevice
  local written = {
    key = spec.key,
    asked = {},
    values = {},
    seen = {},
    moves = {},
    labels = {},
    edited = {},
    bands = {},
  }
  for _, param in ipairs(spec.params) do
    written.asked[param.index] = param.value
  end
  for index, parameter in ipairs(device.parameters) do
    written.values[index] = parameter.value
    written.seen[index] = parameter.value
  end
  for i, move in ipairs(spec.moves) do
    written.moves[i] = move.id
    written.labels[move.id] = move.label
    written.edited[move.id] = move.hand
  end
  for band, moves in pairs(spec.bands or {}) do
    written.bands[band] = {}
    for i, move in ipairs(moves) do
      written.bands[band][i] = move.id
    end
  end
  return written
end

---@class ApplyReport
---@field inserted integer
---@field updated integer Devices that were in the song and got other values.
---@field removed integer
---@field devices integer Clippy's devices that are in the song now.
---@field tracks integer Tracks that now hold devices of Clippy.
---@field dropped integer Moves that did not fit into an EQ.
---@field corrected integer Parameters whose curve differed from the expected one.

---Apply a plan to the song.
---@param song renoise.Song
---@param plan Plan
---@param written Written? What the last Apply put into the song.
---@param keep table? Stored with the record of this Apply. `take_back` returns it.
---@return ApplyReport
---@return Written now What the song holds of Clippy now.
function M.apply(song, plan, written, keep)
  song:describe_undo "Clippy: Apply"
  ---@type ApplyRecord
  local record = { tracks = {}, track_count = #song.tracks, keep = keep }
  ---@type ApplyReport
  local report = {
    inserted = 0,
    updated = 0,
    removed = 0,
    devices = 0,
    tracks = 0,
    dropped = 0,
    corrected = 0,
  }
  local now = {} ---@type Written

  for _, track_plan in ipairs(plan.tracks) do
    local track = song.tracks[track_plan.track]
    if track then
      record.tracks[track_plan.track] = record_track(track)
      local before = (written or {})[track_plan.track] or {}
      local after = {} ---@type table<string, WrittenDevice>
      for name, known in pairs(before) do
        -- A device that the user removed can come back with Ctrl+Z.
        after[name] = known.gone and known or nil
      end
      now[track_plan.track] = after
      local specs, dropped = devices.build(track_plan)
      report.dropped = report.dropped + #dropped

      local wanted = {} ---@type table<string, boolean>
      for _, spec in ipairs(specs) do
        wanted[spec.name] = true
      end
      local owned = M.owned(track)
      for i = #owned, 1, -1 do
        if not wanted[owned[i].name] then
          track:delete_device_at(owned[i].index)
          report.removed = report.removed + 1
        end
      end

      local previous ---@type integer?
      for _, spec in ipairs(specs) do
        local device, at
        owned = M.owned(track)
        for _, entry in ipairs(owned) do
          if entry.name == spec.name then
            device, at = entry.device, entry.index
            break
          end
        end
        if device and device.device_path ~= spec.path then
          track:delete_device_at(at)
          device = nil
          owned = M.owned(track)
        end
        local is_new = device == nil
        if not device then
          at = previous and (previous + 1) or base_position(track)
          if not previous and #owned > 0 then
            at = owned[1].index -- before the devices that come later in the chain
          end
          device = track:insert_device_at(spec.path, at)
          device.display_name = spec.name
          report.inserted = report.inserted + 1
        end
        local wrote = false
        local known = before[spec.name]
        for _, param in ipairs(spec.params) do
          local parameter = device:parameter(param.index)
          local current = parameter.value
          -- A device may show another value than the one that was asked for. As
          -- long as the plan asks for the same, it is up to date.
          local up_to_date = not is_new
            and (
              parameter.is_automated
              or devices.near(current, param.value)
              or (
                known ~= nil
                and known.asked[param.index] ~= nil
                and devices.near(known.asked[param.index], param.value)
                and devices.near(current, known.values[param.index])
              )
            )
          if not up_to_date then
            wrote = true
            if set_parameter(device, param) then
              report.corrected = report.corrected + 1
            end
          end
        end
        if wrote and not is_new then
          report.updated = report.updated + 1
        end
        report.devices = report.devices + 1
        after[spec.name] = describe(device, spec)
        previous = at
      end
      if #specs > 0 then
        report.tracks = report.tracks + 1
      end
    end
  end

  M.history[#M.history + 1] = record
  while #M.history > M.MAX_HISTORY do
    table.remove(M.history, 1)
  end
  return report, now
end

---Undo the last Apply: put Clippy's devices back as they were before it.
---@param song renoise.Song
---@return boolean done, string? reason
---@return table? keep What `apply` was given to keep.
function M.take_back(song)
  local record = table.remove(M.history)
  if not record then
    return false, "There is nothing to take back."
  end
  if record.track_count ~= #song.tracks then
    return false, "Tracks were added or removed since the last Apply."
  end
  song:describe_undo "Clippy: Take It Back"
  for index, records in pairs(record.tracks) do
    local track = song.tracks[index]
    if track then
      remove_owned(track)
      -- Each device goes back to the place it had, in rising order, so that a
      -- device which the user put behind one of Clippy's stays behind it.
      for _, saved in ipairs(records) do
        local at = math.max(2, math.min(saved.index or base_position(track), #track.devices + 1))
        local device = track:insert_device_at(saved.path, at)
        device.active_preset_data = saved.data
        device.display_name = saved.name
        device.is_active = saved.active
      end
    end
  end
  return true, nil, record.keep
end

---Remove every device of Clippy from the song.
---@param song renoise.Song
---@param keep table? Stored with the record. `take_back` returns it.
---@return integer removed
function M.remove_all(song, keep)
  song:describe_undo "Clippy: Remove All"
  ---@type ApplyRecord
  local record = { tracks = {}, track_count = #song.tracks, keep = keep }
  local removed = 0
  for index, track in ipairs(song.tracks) do
    local owned = M.owned(track)
    if #owned > 0 then
      record.tracks[index] = record_track(track)
      removed = removed + #owned
      remove_owned(track)
    end
  end
  if removed > 0 then
    M.history[#M.history + 1] = record
  end
  return removed
end

---Number of Clippy's devices in the song, and how many of them are bypassed.
---@param song renoise.Song
---@param only integer? Count on this track only.
---@return integer count, integer bypassed
function M.count(song, only)
  local count, bypassed = 0, 0
  for index, track in ipairs(song.tracks) do
    for _, entry in ipairs((only == nil or only == index) and M.owned(track) or {}) do
      count = count + 1
      if not entry.device.is_active then
        bypassed = bypassed + 1
      end
    end
  end
  return count, bypassed
end

---The devices that a comparison by ear switched off, by track index and
---device name. A device that the user switched off is not among them.
---@alias Silenced table<integer, table<string, boolean>>

---Switch Clippy's devices off, to hear the song or one track without them.
---@param song renoise.Song
---@param silenced Silenced What was switched off is added here.
---@param only integer? Only on this track.
function M.switch_off(song, silenced, only)
  for index, track in ipairs(song.tracks) do
    for _, entry in ipairs((only == nil or only == index) and M.owned(track) or {}) do
      if entry.device.is_active then
        entry.device.is_active = false
        silenced[index] = silenced[index] or {}
        silenced[index][entry.name] = true
      end
    end
  end
end

---Switch on again what a comparison switched off. When there is no record of
---one but all devices are off, for example because the song was saved like
---that, all of them go on.
---@param song renoise.Song
---@param silenced Silenced What was switched on again is taken out.
---@param only integer? Only on this track.
function M.switch_on(song, silenced, only)
  local known = false
  for index in pairs(silenced) do
    known = known or only == nil or only == index
  end
  local count, bypassed = M.count(song, only)
  local all = not known and count > 0 and count == bypassed
  for index, track in ipairs(song.tracks) do
    if only == nil or only == index then
      for _, entry in ipairs(M.owned(track)) do
        if (all or (silenced[index] or {})[entry.name]) and not entry.device.is_active then
          entry.device.is_active = true
        end
      end
      silenced[index] = nil
    end
  end
end

return M
