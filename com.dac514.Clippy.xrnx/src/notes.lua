--[[
  The notes that Clippy keeps in the song file: what the user decided, and what
  Clippy put into the song. Pure: no `renoise.*`. `src/app.lua` stores the text
  in `renoise.song().tool_data` when the song is saved.

  A song file can come from anyone, so every field is checked when the notes
  are read. Notes that do not fit are left out. Without notes, Clippy treats
  its devices in the song as the user's own (src/hand.lua).
]]

local devices = require "src.devices"
local json = require "src.json"

local M = {}

M.VERSION = 1

---What is worth keeping. Everything is by track index.
---@class Notes
---@field tracks { name: string, type: string }[] The tracks that the indices stand for.
---@field written Written
---@field edits HandEdits
---@field switches table<integer, table<string, boolean>>
---@field chosen table<integer, string>
---@field complaints Complaint[]
---@field level Level? What Check found out about the level (src/rules/master.lua).

---@return Notes
function M.empty()
  return { tracks = {}, written = {}, edits = {}, switches = {}, chosen = {}, complaints = {} }
end

-- Writing ---------------------------------------------------------------------

---JSON has only text keys.
---@param map table?
---@param write (fun(value: any): any)?
---@return table?
local function text_keys(map, write)
  if not map or next(map) == nil then
    return nil
  end
  local out = {}
  for key, value in pairs(map) do
    if write then
      value = write(value)
    end
    out[tostring(key)] = value
  end
  return out
end

---@param record WrittenDevice
---@return table
local function write_record(record)
  local moved = false
  for index, value in pairs(record.values) do
    moved = moved or record.seen[index] ~= value
  end
  return {
    key = record.key,
    asked = text_keys(record.asked),
    values = record.values,
    seen = moved and record.seen or nil,
    moves = #record.moves > 0 and record.moves or nil,
    labels = text_keys(record.labels),
    edited = text_keys(record.edited),
    bands = text_keys(record.bands),
    gone = record.gone,
  }
end

---@param edit HandEdit
---@return table
local function write_edit(edit)
  return {
    device = edit.device,
    label = edit.label,
    off = edit.off,
    fields = text_keys(edit.fields),
    raw = text_keys(edit.raw),
    was = text_keys(edit.was),
    restore = text_keys(edit.restore),
  }
end

---@param notes Notes
---@return string? text nil when there is nothing to keep.
function M.write(notes)
  local out = {
    written = text_keys(notes.written, function(records)
      return text_keys(records, write_record) or {}
    end),
    edits = text_keys(notes.edits, function(edits)
      return text_keys(edits, write_edit) or {}
    end),
    switches = text_keys(notes.switches, function(switches)
      return text_keys(switches) or {}
    end),
    chosen = text_keys(notes.chosen),
    complaints = #notes.complaints > 0 and notes.complaints or nil,
    level = notes.level and {
      correction = notes.level.correction,
      overshoot = notes.level.overshoot,
      target = notes.level.target,
      heard = text_keys(notes.level.heard),
    },
  }
  if next(out) == nil then
    return nil
  end
  out.version = M.VERSION
  out.tracks = {}
  for i, track in ipairs(notes.tracks) do
    out.tracks[i] = { name = track.name, type = track.type }
  end
  return json.encode(out)
end

-- Reading ---------------------------------------------------------------------

local MAX_TEXT = 200

---@param value any
---@return table
local function as_table(value)
  return type(value) == "table" and value or {}
end

---@param value any
---@return string?
local function as_text(value)
  return type(value) == "string" and #value <= MAX_TEXT and value or nil
end

---@param value any
---@return number?
local function as_number(value)
  return type(value) == "number" and value == value and math.abs(value) < 1e9 and value or nil
end

---@param value any
---@return true?
local function as_flag(value)
  return value == true or nil
end

---A map with whole numbers as keys. An entry that does not fit is left out.
---@param map any
---@param highest integer
---@param read fun(value: any): any
---@return table<integer, any>
local function by_number(map, highest, read)
  local out = {}
  for key, value in pairs(as_table(map)) do
    local n = tonumber(key)
    if n and n >= 1 and n <= highest and n == math.floor(n) then
      out[n] = read(value)
    end
  end
  return out
end

---A map with texts as keys.
---@param map any
---@param read fun(value: any, key: string): any
---@return table<string, any>
local function by_text(map, read)
  local out = {}
  for key, value in pairs(as_table(map)) do
    local name = as_text(key)
    if name then
      out[name] = read(value, name)
    end
  end
  return out
end

---@param list any
---@return string[]
local function texts(list)
  local out = {}
  for _, value in ipairs(as_table(list)) do
    out[#out + 1] = as_text(value)
  end
  return out
end

local MAX_PARAMS = 64

---@param value any
---@return table<integer, number>
local function numbers(value)
  return by_number(value, MAX_PARAMS, as_number)
end

---The number of parameters that Clippy needs from each kind of device.
local PARAMS = { dc = 2, hp = 3, eq = 30, comp = 5, mono = 2, room = 5, trim = 1, max = 5 }

---@param value any
---@param name string
---@return WrittenDevice?
local function read_record(value, name)
  value = as_table(value)
  local values = numbers(value.values)
  if not devices.is_owned(name) or value.key ~= devices.key_of(name) then
    return nil
  end
  for index = 1, PARAMS[value.key] do
    if not values[index] then
      return nil
    end
  end
  local seen = numbers(value.seen)
  for index, number in pairs(values) do
    seen[index] = seen[index] or number
  end
  return {
    key = value.key,
    asked = numbers(value.asked),
    values = values,
    seen = seen,
    moves = texts(value.moves),
    labels = by_text(value.labels, as_text),
    edited = by_text(value.edited, as_flag),
    bands = by_number(value.bands, devices.EQ_BANDS, texts),
    gone = as_flag(value.gone),
  }
end

-- The fields that a move needs before it can be planned, by kind of device.
local NEEDS = {
  eq = { "freq", "gain" },
  filter = { "freq" },
  compressor = { "threshold_db", "ratio", "attack_ms", "release_ms" },
  reverb = { "wet_db", "room" },
  gainer = { "gain_db" },
  maximizer = { "boost_db", "ceiling_db" },
  stereo = {},
  dc = {},
}
local SHAPES = { bell = true, low_shelf = true, high_shelf = true, highpass = true, other = true }

---@param value any
---@return HandEdit?
local function read_edit(value)
  value = as_table(value)
  local needs = NEEDS[value.device]
  if not needs then
    return nil
  end
  local fields
  if type(value.fields) == "table" then
    fields = by_text(value.fields, as_number)
    fields.shape = SHAPES[value.fields.shape] and value.fields.shape or nil
    for _, field in ipairs(needs) do
      if not fields[field] then
        return nil
      end
    end
    if value.device == "eq" and (not fields.shape or fields.freq <= 0) then
      return nil
    end
  end
  ---@type HandEdit
  local edit = {
    device = value.device,
    label = as_text(value.label),
    off = as_flag(value.off),
    fields = fields,
    raw = value.raw and numbers(value.raw) or nil,
    was = value.was and numbers(value.was) or nil,
    restore = value.restore and numbers(value.restore) or nil,
  }
  if edit.off or edit.fields or edit.restore then
    return edit
  end
  return nil
end

---@param value any
---@param highest integer
---@return Level?
local function read_level(value, highest)
  value = as_table(value)
  local correction, overshoot = as_number(value.correction), as_number(value.overshoot)
  local target = as_number(value.target)
  if not correction or not overshoot or not target then
    return nil
  end
  return {
    correction = correction,
    overshoot = overshoot,
    target = target,
    heard = by_number(value.heard, highest, as_number),
  }
end

---@param text string?
---@return Notes? notes nil when there are none, or none that can be read.
function M.read(text)
  if type(text) ~= "string" or text == "" then
    return nil
  end
  local data = json.decode(text)
  if type(data) ~= "table" or data.version ~= M.VERSION then
    return nil
  end
  local notes = M.empty()
  for i, track in ipairs(as_table(data.tracks)) do
    track = as_table(track)
    notes.tracks[i] = {
      name = type(track.name) == "string" and track.name or "",
      type = as_text(track.type) or "",
    }
  end
  local highest = #notes.tracks
  notes.written = by_number(data.written, highest, function(records)
    return by_text(records, read_record)
  end)
  notes.edits = by_number(data.edits, highest, function(edits)
    return by_text(edits, read_edit)
  end)
  notes.switches = by_number(data.switches, highest, function(switches)
    return by_text(switches, function(on)
      if type(on) == "boolean" then
        return on
      end
      return nil
    end)
  end)
  notes.chosen = by_number(data.chosen, highest, as_text)
  notes.level = read_level(data.level, highest)
  for _, complaint in ipairs(as_table(data.complaints)) do
    complaint = as_table(complaint)
    local problem, track = as_text(complaint.problem), as_number(complaint.track)
    local fits = track and track >= 1 and track <= highest and track == math.floor(track)
    if problem and (complaint.track == nil or fits) then
      notes.complaints[#notes.complaints + 1] = { problem = problem, track = track }
    end
  end
  return notes
end

-- Tracks that moved -----------------------------------------------------------

---Where the tracks of some notes are now, going by their names and kinds. A
---track that cannot be told apart from another one is left out.
---@param before { name: string, type: string }[]
---@param now { name: string, type: string }[]
---@return table<integer, integer> map From the old index to the new one.
function M.match(before, now)
  local same = #before == #now
  for i, track in ipairs(before) do
    same = same and track.name == now[i].name and track.type == now[i].type
  end
  local map = {}
  if same then
    for i in ipairs(before) do
      map[i] = i
    end
    return map
  end
  ---@param list { name: string, type: string }[]
  local function unique(list)
    local at = {} ---@type table<string, integer|false>
    for i, track in ipairs(list) do
      local key = track.type .. "\0" .. track.name
      at[key] = at[key] == nil and i or false
    end
    return at
  end
  local old, new = unique(before), unique(now)
  for key, i in pairs(old) do
    if i and new[key] then
      map[i] = new[key]
    end
  end
  return map
end

---The notes for tracks that have other numbers now.
---@param notes Notes
---@param map table<integer, integer> From the old index to the new one.
---@return Notes
function M.move(notes, map)
  local out = M.empty()
  for _, part in ipairs { "written", "edits", "switches", "chosen" } do
    for index, value in pairs(notes[part]) do
      if map[index] then
        out[part][map[index]] = value
      end
    end
  end
  for _, complaint in ipairs(notes.complaints) do
    if not complaint.track or map[complaint.track] then
      out.complaints[#out.complaints + 1] = {
        problem = complaint.problem,
        roles = complaint.roles,
        track = complaint.track and map[complaint.track] or nil,
      }
    end
  end
  if notes.level then
    -- A track that is lost is left out here too. When it made a sound, the next
    -- Listen hears another mix, and `master.keep` then drops the level.
    local heard = {}
    for index, lufs in pairs(notes.level.heard) do
      if map[index] then
        heard[map[index]] = lufs
      end
    end
    out.level = {
      correction = notes.level.correction,
      overshoot = notes.level.overshoot,
      target = notes.level.target,
      heard = heard,
    }
  end
  return out
end

return M
