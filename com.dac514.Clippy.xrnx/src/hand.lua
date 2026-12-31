--[[
  What the user did to Clippy's devices in Renoise. Pure: no `renoise.*`.

  Clippy keeps a record of what it put into the song (`WrittenDevice`). `sync`
  compares that record with the song as it is now, and turns every difference
  into an edit. An edit belongs to a move, by its id, so the planner can put the
  user's values into the plan. The board, the curve, Apply and Check then work
  with the user's values, and nothing has to know where they came from.

  * A band or a device with other values: the move gets those values.
  * A band that no move asked for: a move of the user's own ("yours_1").
  * A device that is gone: its moves are off, as if the user had unticked them.

  Clippy's own proposal is never lost. Without its edit, a move is what the
  rules say again.
]]

local devices = require "src.devices"

local M = {}

---What the user changed about one move.
---@class HandEdit
---@field device string The kind of move: "eq", "filter", ...
---@field label string? The label of the move that was changed.
---@field off boolean? The user removed the device, or made the band flat.
---@field fields table<string, number|string>? The user's values, as fields of a move.
---@field raw table<integer, number>? Not for an EQ: the parameters that the user set, by index.
---@field was table<integer, number>? Not for an EQ: what these parameters were before.
---@field restore table<integer, number>? The edit was reset: the next Apply puts these values back.

---@alias HandEdits table<integer, table<string, HandEdit>> By track index and move id.
---@alias Written table<integer, table<string, WrittenDevice>> By track index and device name.

---@class HandEvent
---@field track integer
---@field name string Display name of the device.
---@field kind "changed"|"removed"|"back"

---A deep copy of plain data.
---@generic T
---@param value T
---@return T
function M.copy(value)
  if type(value) ~= "table" then
    return value
  end
  local out = {}
  for key, item in pairs(value) do
    out[key] = M.copy(item)
  end
  return out
end

---@param track SongTrack
---@return table<string, SongDevice> owned Clippy's devices by name.
local function owned_devices(track)
  local out = {}
  for _, device in ipairs(track.devices) do
    if device.owned and device.values then
      out[device.display_name] = device
    end
  end
  return out
end

---An id for a move of the user's own that is not in use on the track.
---@param edits table<string, HandEdit>
---@param records table<string, WrittenDevice> Of the whole track.
---@return string
local function new_id(edits, records)
  local used = {}
  for _, record in pairs(records) do
    for _, id in ipairs(record.moves) do
      used[id] = true
    end
  end
  local n = 1
  while edits["yours_" .. n] or used["yours_" .. n] do
    n = n + 1
  end
  return "yours_" .. n
end

---@param id string
---@return boolean
function M.is_own(id)
  return id:match "^yours_%d+$" ~= nil
end

---The parameters of an EQ band.
---@param band integer
---@return integer[]
local function band_params(band)
  return { band, 10 + band, 20 + band }
end

---@param a table<integer, number>
---@param b table<integer, number>
---@param indices integer[]
---@return boolean
local function alike(a, b, indices)
  for _, index in ipairs(indices) do
    if a[index] and b[index] and not devices.near(a[index], b[index]) then
      return false
    end
  end
  return true
end

---@param device SongDevice
---@param indices integer[]
---@return boolean
local function any_automated(device, indices)
  for _, index in ipairs(indices) do
    if device.automated and device.automated[index] then
      return true
    end
  end
  return false
end

---Look at one EQ. Only the bands that moved since the last look count. The
---song itself moves an automated band, so that one is left out.
---@param device SongDevice
---@param written WrittenDevice
---@param edits table<string, HandEdit>
---@param records table<string, WrittenDevice> Of the whole track.
---@return boolean changed
local function sync_eq(device, written, edits, records)
  local values, seen = assert(device.values), written.seen
  local changed = false
  for band = 1, devices.EQ_BANDS do
    local params = band_params(band)
    if not any_automated(device, params) and not alike(values, seen, params) then
      local found = devices.read_band(values, band)
      local flat = math.abs(found.gain) < devices.FLAT_DB
      local ids = written.bands[band]
      if not ids or #ids == 0 then
        -- No move of Clippy sits here. A flat band is not a change that
        -- anybody can hear, so it only counts once it has some gain.
        if not flat then
          local id = new_id(edits, records)
          written.bands[band] = { id }
          written.moves[#written.moves + 1] = id
          edits[id] = { device = "eq", fields = found }
          changed = true
        end
      else
        changed = true
        local original = alike(values, written.values, params)
        for i, id in ipairs(ids) do
          local before = edits[id]
          local label = before and before.label or written.labels[id]
          if original and not written.edited[id] then
            edits[id] = nil -- back to what Clippy had put there
          elseif flat then
            -- The old values are kept, so that a tick brings them back.
            local fields = before and before.fields
            edits[id] = { device = "eq", off = true, label = label, fields = fields }
          elseif i == 1 then
            edits[id] = { device = "eq", fields = found, label = label }
          else
            -- Two moves share a shelf. The first one now holds what the user
            -- set, so the others must not come on top of it.
            edits[id] = { device = "eq", off = true, label = label }
          end
        end
      end
    end
  end
  return changed
end

---Look at one device that is not an EQ. It carries out one job, so an edit
---holds for every move that it stands for.
---@param device SongDevice
---@param written WrittenDevice
---@param edits table<string, HandEdit>
---@param _ table<string, WrittenDevice>
---@return boolean changed
local function sync_device(device, written, edits, _)
  local values, seen = assert(device.values), written.seen
  local automated = device.automated or {}
  local moved = false
  for index, value in ipairs(values) do
    if not automated[index] and seen[index] and not devices.near(value, seen[index]) then
      moved = true
    end
  end
  if not moved then
    return false
  end
  for _, id in ipairs(written.moves) do
    local before = edits[id]
    local raw, was, any = {}, {}, false
    for index, value in ipairs(values) do
      local base = written.values[index]
      local kept = before and before.raw and before.raw[index] ~= nil
      if not automated[index] and base and (kept or not devices.near(value, base)) then
        raw[index], any = value, true
        was[index] = before
            and ((before.was and before.was[index]) or (before.restore and before.restore[index]))
          or base
      end
    end
    local original = true
    for index in pairs(raw) do
      original = original and devices.near(raw[index], written.values[index])
    end
    if not any or (original and not written.edited[id]) then
      edits[id] = nil
    else
      edits[id] = {
        device = devices.MOVE_DEVICE[written.key],
        fields = devices.read(written.key, values),
        raw = raw,
        was = was,
        label = before and before.label or written.labels[id],
      }
    end
  end
  return true
end

---A device with one of Clippy's names that Clippy has no record of. The song
---was made with an older version, or the notes in it are gone. What it holds
---counts as the user's own, so that nothing gets overwritten.
---@param device SongDevice
---@param edits table<string, HandEdit>
---@param records table<string, WrittenDevice> Of the whole track.
---@return WrittenDevice
local function adopt(device, edits, records)
  local key = devices.key_of(device.display_name)
  local values = assert(device.values)
  ---@type WrittenDevice
  local written = {
    key = key,
    asked = {},
    values = M.copy(values),
    seen = M.copy(values),
    moves = {},
    labels = {},
    edited = {},
    bands = {},
  }
  if key == "eq" then
    for band = 1, devices.EQ_BANDS do
      local found = devices.read_band(values, band)
      if math.abs(found.gain) >= devices.FLAT_DB then
        local id = new_id(edits, records)
        edits[id] = { device = "eq", fields = found }
        written.bands[band], written.edited[id] = { id }, true
        written.moves[#written.moves + 1] = id
      end
    end
  else
    local id = new_id(edits, records)
    edits[id] = {
      device = devices.MOVE_DEVICE[key],
      fields = devices.read(key, values),
      raw = M.copy(values),
      was = {},
    }
    written.edited[id] = true
    written.moves[1] = id
  end
  return written
end

---Bring the edits up to date with the song. Changes `written` and `edits` in
---place. Safe to call at any time: without a change in the song it does nothing.
---@param info SongInfo The song as it is now.
---@param written Written
---@param edits HandEdits
---@return HandEvent[] events What the user did since the last look.
---@return boolean changed True when the plan must be built again.
function M.sync(info, written, edits)
  local events, changed = {}, false ---@type HandEvent[], boolean
  for _, track in ipairs(info.tracks) do
    local index = track.index
    local owned = owned_devices(track)
    local records = written[index] or {}
    local mine = edits[index] or {}
    for name, device in pairs(owned) do
      local record = records[name]
      if not record then
        records[name] = adopt(device, mine, records)
        changed = true
      else
        if record.gone then
          -- It is back, for example after Ctrl+Z in Renoise.
          record.gone = nil
          for _, id in ipairs(record.moves) do
            local edit = mine[id]
            if edit then
              edit.off = nil
              if not edit.fields then
                mine[id] = nil
              end
            end
          end
          changed = true
          events[#events + 1] = { track = index, name = name, kind = "back" }
        end
        local look = record.key == "eq" and sync_eq or sync_device
        if look(device, record, mine, records) then
          changed = true
          events[#events + 1] = { track = index, name = name, kind = "changed" }
        end
        for param, value in ipairs(device.values) do
          -- When the automation is taken out, the value that is left counts.
          if not (device.automated and device.automated[param]) then
            record.seen[param] = value
          end
        end
      end
    end
    for name, record in pairs(records) do
      if not owned[name] and not record.gone then
        record.gone = true
        for _, id in ipairs(record.moves) do
          mine[id] = mine[id]
            or { device = devices.MOVE_DEVICE[record.key], label = record.labels[id] }
          mine[id].off = true
        end
        changed = true
        events[#events + 1] = { track = index, name = name, kind = "removed" }
      end
    end
    written[index] = next(records) and records or nil
    edits[index] = next(mine) and mine or nil
  end
  return events, changed
end

---True when an edit makes the song differ from Clippy's proposal: the user
---changed a value or took something out.
---@param edit HandEdit?
---@return boolean
function M.differs(edit)
  return edit ~= nil and (edit.off == true or edit.fields ~= nil)
end

---True when the song holds exactly what an earlier record says, and that is
---not what the present record says about at least two devices. Then the last
---Apply was undone in Renoise. One device alone can also be a deletion, and
---that is the more careful reading.
---@param info SongInfo The song as it is now.
---@param present Written What the last Apply put into the song.
---@param earlier Written What was there before it.
---@return boolean
function M.was_undone(info, present, earlier)
  local differences = 0
  for _, track in ipairs(info.tracks) do
    local owned = owned_devices(track)
    local then_records, now_records = earlier[track.index] or {}, present[track.index] or {}
    for name, record in pairs(then_records) do
      if not record.gone then
        local device = owned[name]
        if not device then
          return false
        end
        for index, value in ipairs(device.values) do
          local moves_itself = device.automated and device.automated[index]
          local before = record.seen[index]
          if before and not moves_itself and not devices.near(value, before) then
            return false
          end
        end
      end
    end
    for name, device in pairs(owned) do
      local record = then_records[name]
      if not record or record.gone then
        return false
      end
      local now_record = now_records[name]
      local same = now_record ~= nil and not now_record.gone
      for index, value in ipairs(device.values) do
        same = same and devices.near(value, now_record.seen[index] or value)
      end
      if not same then
        differences = differences + 1
      end
    end
    for name, record in pairs(now_records) do
      if not record.gone and not owned[name] then
        differences = differences + 1
      end
    end
  end
  return differences >= 2
end

---Give every move that is in the song the band that holds it there, so that
---the next Apply does not move it to another one.
---@param plan Plan
---@param written Written
function M.place(plan, written)
  for _, track_plan in ipairs(plan.tracks) do
    for _, record in pairs(written[track_plan.track] or {}) do
      if record.key == "eq" and not record.gone then
        for band, ids in pairs(record.bands) do
          for _, id in ipairs(ids) do
            for _, move in ipairs(track_plan.moves) do
              if move.id == id and move.shape == "bell" then
                move.band = band
              end
            end
          end
        end
      end
    end
  end
end

---Forget the edit of a move, so that Clippy's proposal counts again. Moves
---that share a band or a device are reset together.
---@param written Written
---@param edits HandEdits
---@param track integer
---@param id string
function M.reset(written, edits, track, id)
  local mine = edits[track]
  if not mine then
    return
  end
  local together = { [id] = true }
  for _, record in pairs(written[track] or {}) do
    local groups = {} ---@type string[][]
    if record.key == "eq" then
      for _, ids in pairs(record.bands) do
        groups[#groups + 1] = ids
      end
    else
      groups = { record.moves }
    end
    for _, ids in ipairs(groups) do
      for _, member in ipairs(ids) do
        if member == id then
          for _, other in ipairs(ids) do
            together[other] = true
          end
        end
      end
    end
  end
  for member in pairs(together) do
    local edit = mine[member]
    if edit and edit.was and next(edit.was) and not M.is_own(member) then
      -- The user may have set parameters that the proposal does not mention.
      mine[member] = { device = edit.device, label = edit.label, restore = edit.was }
    else
      mine[member] = nil
    end
  end
  edits[track] = next(mine) and mine or nil
end

---After an Apply, the values of a reset are back in the song.
---@param edits HandEdits
function M.settle(edits)
  for track, mine in pairs(edits) do
    for id, edit in pairs(mine) do
      if edit.restore then
        mine[id] = nil
      end
    end
    if not next(mine) then
      edits[track] = nil
    end
  end
end

return M
