--[[
  Puts a plan into the song, and takes it back.

  The ownership rule: Clippy inserts and edits only its own devices, which
  carry `devices.MARK` at the start of their display name. It never changes or
  deletes any other device. A second Apply updates its devices in place.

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

---@type ApplyRecord[]
M.history = {}
M.MAX_HISTORY = 20

---Forget all records, for example when another song is loaded.
function M.reset()
  M.history = {}
end

---Index of the first of Clippy's devices on a track, and all of them.
---@param track renoise.Track
---@return { index: integer, device: renoise.AudioDevice }[]
function M.owned(track)
  local out = {}
  for index = 2, #track.devices do
    local device = track.devices[index]
    if devices.is_owned(device.display_name) then
      out[#out + 1] = { index = index, device = device }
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
      name = device.display_name,
      data = device.active_preset_data,
      active = device.is_active,
    }
  end
  return records
end

---@param track renoise.Track
local function remove_owned(track)
  for index = #track.devices, 2, -1 do
    if devices.is_owned(track.devices[index].display_name) then
      track:delete_device_at(index)
    end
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

---@class ApplyReport
---@field inserted integer
---@field updated integer
---@field removed integer
---@field tracks integer Tracks that now hold devices of Clippy.
---@field dropped integer Moves that did not fit into an EQ.
---@field corrected integer Parameters whose curve differed from the expected one.

---Apply a plan to the song.
---@param song renoise.Song
---@param plan Plan
---@return ApplyReport
function M.apply(song, plan)
  song:describe_undo "Clippy: Apply"
  ---@type ApplyRecord
  local record = { tracks = {}, track_count = #song.tracks }
  ---@type ApplyReport
  local report = { inserted = 0, updated = 0, removed = 0, tracks = 0, dropped = 0, corrected = 0 }

  for _, track_plan in ipairs(plan.tracks) do
    local track = song.tracks[track_plan.track]
    if track then
      record.tracks[track_plan.track] = record_track(track)
      local specs, dropped = devices.build(track_plan)
      report.dropped = report.dropped + #dropped

      local wanted = {} ---@type table<string, boolean>
      for _, spec in ipairs(specs) do
        wanted[spec.name] = true
      end
      for index = #track.devices, 2, -1 do
        local name = track.devices[index].display_name
        if devices.is_owned(name) and not wanted[name] then
          track:delete_device_at(index)
          report.removed = report.removed + 1
        end
      end

      local previous ---@type integer?
      for _, spec in ipairs(specs) do
        local device, at
        for index = 2, #track.devices do
          if track.devices[index].display_name == spec.name then
            device, at = track.devices[index], index
            break
          end
        end
        if device and device.device_path ~= spec.path then
          track:delete_device_at(at)
          device = nil
        end
        if device then
          report.updated = report.updated + 1
        else
          at = previous and (previous + 1) or base_position(track)
          local owned = M.owned(track)
          if not previous and #owned > 0 then
            at = owned[1].index -- before the devices that come later in the chain
          end
          device = track:insert_device_at(spec.path, at)
          device.display_name = spec.name
          report.inserted = report.inserted + 1
        end
        device.is_active = true
        for _, parameter in ipairs(spec.params) do
          if set_parameter(device, parameter) then
            report.corrected = report.corrected + 1
          end
        end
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
  return report
end

---Undo the last Apply: put Clippy's devices back as they were before it.
---@param song renoise.Song
---@return boolean done, string? reason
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
  return true
end

---Remove every device of Clippy from the song.
---@param song renoise.Song
---@return integer removed
function M.remove_all(song)
  song:describe_undo "Clippy: Remove All"
  ---@type ApplyRecord
  local record = { tracks = {}, track_count = #song.tracks }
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
---@return integer count, integer bypassed
function M.count(song)
  local count, bypassed = 0, 0
  for _, track in ipairs(song.tracks) do
    for _, entry in ipairs(M.owned(track)) do
      count = count + 1
      if not entry.device.is_active then
        bypassed = bypassed + 1
      end
    end
  end
  return count, bypassed
end

---Bypass or enable all of Clippy's devices, to compare with and without.
---@param song renoise.Song
---@param bypassed boolean
---@return integer changed
function M.set_bypass(song, bypassed)
  local changed = 0
  for _, track in ipairs(song.tracks) do
    for _, entry in ipairs(M.owned(track)) do
      if entry.device.is_active == bypassed then
        entry.device.is_active = not bypassed
        changed = changed + 1
      end
    end
  end
  return changed
end

return M
