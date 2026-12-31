--[[
  Tests for the notes in the song file (src/notes.lua) and the JSON that they
  are written in (src/json.lua). The notes can come from a stranger's song, so
  most of the checks are about data that does not fit.
]]

local t = require "tests.helper"
local fake = require "tests.fake"
local json = require "src.json"
local notes_lib = require "src.notes"

---A text that is the same for equal data.
---@param value any
---@return string
local function flat(value)
  if type(value) ~= "table" then
    return type(value) == "number" and ("%.6g"):format(value) or tostring(value)
  end
  local parts = {}
  for key, item in pairs(value) do
    parts[#parts + 1] = tostring(key) .. "=" .. flat(item)
  end
  table.sort(parts)
  return "{" .. table.concat(parts, " ") .. "}"
end

-- JSON ------------------------------------------------------------------------

do
  local data = {
    text = 'a "quote", a \\ and a\nnew line, é',
    list = { 1, 2.5, -3e-7, 20000 },
    deep = { yes = true, no = false, empty = {} },
  }
  t.eq(flat((json.decode(json.encode(data)))), flat(data), "json: there and back")
  t.eq(json.encode { b = 1, a = 2 }, '{"a":2,"b":1}', "json: the keys are in order")
  t.eq((json.decode ' { "a" : [ 1 , 2 ] } ').a[2], 2, "json: spaces are fine")
  t.eq(json.decode '"\\u00e9\\n"', "é\n", "json: escapes")
  t.fails(function()
    json.encode { 0 / 0 }
  end, "number", "json: not a number is refused")
  t.fails(function()
    json.encode { [3] = 1 }
  end, "text keys", "json: a list with holes is refused")
  for _, text in ipairs {
    "",
    "{",
    "[1,",
    '{"a":}',
    '{"a" 1}',
    "[1 2]",
    '"open',
    '"\\x"',
    "nil",
    "null",
    "os.exit()",
    "{} {}",
    "[1]]",
    "--1",
    ("["):rep(100) .. ("]"):rep(100),
  } do
    local value, problem = json.decode(text)
    t.check(value == nil and problem ~= nil, "json: refused: " .. text:sub(1, 20))
  end
end

-- Notes -----------------------------------------------------------------------

---@return WrittenDevice
local function record(key)
  local values = {}
  for i, value in ipairs(fake.DEFAULTS[key]) do
    values[i] = value
  end
  local seen = {}
  for i, value in ipairs(values) do
    seen[i] = value
  end
  return {
    key = key,
    asked = { [2] = 3, [12] = 900 },
    values = values,
    seen = seen,
    moves = { "clang", "yours_1" },
    labels = { clang = "Jangle and clang", yours_1 = "Yours" },
    edited = { yours_1 = true },
    bands = { [2] = { "clang" }, [4] = { "yours_1" } },
  }
end

---@return Notes
local function notes()
  local limiter = record "max"
  limiter.gone, limiter.bands = true, {}
  limiter.seen[1] = 4
  return {
    tracks = {
      { name = "Hats", type = "sequencer" },
      { name = "Kick é", type = "sequencer" },
      { name = "Mst", type = "master" },
    },
    written = { [1] = { ["Clippy EQ"] = record "eq" }, [3] = { ["Clippy Limiter"] = limiter } },
    edits = {
      [1] = {
        yours_1 = {
          device = "eq",
          fields = { shape = "bell", freq = 80, gain = 13.5, octaves = 0.7, q = 2 },
        },
        definition = { device = "filter", off = true, label = "Definition" },
      },
      [3] = {
        loudness = {
          device = "maximizer",
          fields = { boost_db = 2, ceiling_db = -1 },
          raw = { [1] = 2 },
          was = { [1] = 0 },
        },
      },
    },
    switches = { [1] = { fuller = true, clang = false } },
    chosen = { [2] = "kick" },
    complaints = { { problem = "thin" }, { problem = "buried", track = 2 } },
    level = { correction = 2.5, overshoot = 0.4, target = -14, heard = { [1] = -30, [3] = -12.6 } },
  }
end

do -- There and back.
  local text = assert(notes_lib.write(notes()))
  local back = assert(notes_lib.read(text))
  t.eq(flat(back), flat(notes()), "notes: there and back")
  t.eq(notes_lib.write(notes_lib.empty()), nil, "notes: nothing to keep, nothing to write")
end

do -- Texts that are not notes.
  for _, text in ipairs { "", "hello", "[]", "{}", '{"version":99}', "os.exit()" } do
    t.eq(notes_lib.read(text), nil, "notes: refused: " .. text)
  end
  t.eq(notes_lib.read(nil), nil, "notes: a song without notes")
end

do -- Fields that do not fit are left out, and the others stay.
  ---@param change fun(data: table)
  ---@return Notes
  local function with(change)
    local data = json.decode(assert(notes_lib.write(notes())))
    change(data)
    return assert(notes_lib.read(json.encode(data)))
  end
  local bad = with(function(data)
    data.written["1"]["Clippy EQ"].values = { 1, 2 }
  end)
  t.eq(next(bad.written[1]), nil, "bad: a device without all of its values")
  t.check(bad.written[3]["Clippy Limiter"] ~= nil, "bad: the other device is still there")
  bad = with(function(data)
    data.written["1"]["EQ 10"] = data.written["1"]["Clippy EQ"]
    data.written["99"] = data.written["1"]
    data.written["1.5"] = data.written["1"]
  end)
  t.eq(bad.written[1]["EQ 10"], nil, "bad: a device that is not Clippy's")
  t.check(bad.written[99] == nil and bad.written[1.5] == nil, "bad: tracks that do not exist")
  bad = with(function(data)
    data.edits["1"].yours_1.fields.freq = "80"
    data.edits["1"].definition.device = "bomb"
    data.edits["3"].loudness.raw = "x"
  end)
  t.eq(bad.edits[1].yours_1, nil, "bad: a text where a number must be")
  t.eq(bad.edits[1].definition, nil, "bad: an unknown kind of device")
  t.eq(next(bad.edits[3].loudness.raw), nil, "bad: raw values that are not a list")
  bad = with(function(data)
    data.edits["1"].yours_1.fields.freq = -5
    data.switches["1"].fuller = "yes"
    data.chosen["2"] = 7
    data.complaints =
      { { problem = 1 }, { problem = "thin", track = 77 }, "x", { problem = "dull" } }
    data.tracks[2] = "x"
  end)
  t.eq(bad.edits[1].yours_1, nil, "bad: a frequency below zero")
  t.eq(bad.switches[1].fuller, nil, "bad: a switch that is not on or off")
  t.eq(bad.chosen[2], nil, "bad: a role that is not a text")
  t.eq(#bad.complaints, 1, "bad: only the problem that fits is left")
  bad = with(function(data)
    data.level.heard = { ["1"] = "loud", ["3"] = -12, ["99"] = -5 }
  end)
  t.eq(flat(assert(bad.level).heard), flat { [3] = -12 }, "bad: loudness that is not a number")
  for _, field in ipairs { "correction", "overshoot", "target" } do
    bad = with(function(data)
      data.level[field] = "2"
    end)
    t.eq(bad.level, nil, "bad: a level without its " .. field)
  end
  bad = with(function(data)
    data.level = 7
  end)
  t.eq(bad.level, nil, "bad: a level that is only a number")
end

do -- Tracks that moved.
  local before = notes().tracks
  local now = {
    { name = "Bass", type = "sequencer" },
    { name = "Hats", type = "sequencer" },
    { name = "Kick é", type = "sequencer" },
    { name = "Mst", type = "master" },
  }
  local map = notes_lib.match(before, now)
  t.check(map[1] == 2 and map[2] == 3 and map[3] == 4, "match: every track is one further")
  local moved = notes_lib.move(notes(), map)
  t.check(moved.written[2]["Clippy EQ"] ~= nil, "move: the devices follow")
  t.eq(moved.written[1], nil, "move: the new track has nothing")
  t.eq(moved.chosen[3], "kick", "move: the role follows")
  t.eq(moved.complaints[1].track, nil, "move: a problem of the whole mix stays")
  t.eq(moved.complaints[2].track, 3, "move: a problem of one track follows")
  t.eq(
    flat(assert(moved.level).heard),
    flat { [2] = -30, [4] = -12.6 },
    "move: the loudness that the level was found for follows"
  )
  t.eq(#notes_lib.move(notes(), {}).complaints, 1, "move: what belongs to a lost track goes")

  now[2].name, now[1].name = "Track", "Track"
  map = notes_lib.match({ { name = "Track", type = "sequencer" }, before[2] }, now)
  t.eq(map[1], nil, "match: two tracks with one name cannot be told apart")
  t.eq(map[2], 3, "match: the others can")
end

t.done()
