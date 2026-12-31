--[[
  Turns the moves of one track into native Renoise devices. Pure: no `renoise.*`.

  The result is a list of device specs in chain order. `src/apply.lua` inserts
  the devices and sets the parameters. Parameters are addressed by index,
  because the EQ's parameter names change with the frequency.

  The parameter numbers and curves come from a dump of Renoise 3.5.5 (API 6.2).
  The EQ and the filter were also measured there: EQ 10's bandwidth is in
  octaves, its band 1 is a low shelf and its band 10 a high shelf, and all of
  them follow the model in src/dsp/biquad.lua within 0.8 dB.
  A spec can carry the expected display value of a parameter. Apply compares
  it with what the device shows, and corrects the value when they differ, so a
  curve that changes in a later Renoise version does not go unnoticed.

  `read` goes the other way: it turns the parameter values of a device back
  into the numbers of a move. That is how a change that the user made in
  Renoise finds its way into the plan (src/hand.lua).
]]

local biquad = require "src.dsp.biquad"
local plan_lib = require "src.plan"

local M = {}

---Every device of Clippy has a display name that starts with this.
M.MARK = "Clippy "

---The key of each device, by the name that comes after the mark.
---@type table<string, string>
M.KEYS = {
  ["DC filter"] = "dc",
  ["High-pass"] = "hp",
  EQ = "eq",
  Compressor = "comp",
  Mono = "mono",
  Room = "room",
  Trim = "trim",
  Limiter = "max",
}

---The kind of move that each device carries out, by device key.
---@type table<string, string>
M.MOVE_DEVICE = {
  dc = "dc",
  hp = "filter",
  eq = "eq",
  comp = "compressor",
  mono = "stereo",
  room = "reverb",
  trim = "gainer",
  max = "maximizer",
}

local NATIVE = "Audio/Effects/Native/"

---@class ParamSpec
---@field index integer
---@field value number Raw parameter value.
---@field display number? What the device should show, in Hz, dB, ms or as a ratio.

---@class DeviceSpec
---@field key string
---@field name string Display name, with the mark.
---@field path string
---@field params ParamSpec[]
---@field moves Move[] The moves that this device carries out.
---@field bands table<integer, Move[]>? eq: the moves that each band carries out.

M.EQ_BANDS = 10
M.EQ_BELLS = 8

---The active moves for one kind of device. Moves that the user set come
---first: a device that does one job takes its values from the first move.
---@param track TrackPlan
---@param device string
---@return Move[]
local function moves_for(track, device)
  local out, rest = {}, {}
  for _, move in ipairs(plan_lib.active(track)) do
    if move.device == device then
      local list = move.hand and out or rest
      list[#list + 1] = move
    end
  end
  for _, move in ipairs(rest) do
    out[#out + 1] = move
  end
  return out
end

---@param db number
---@return number
local function amplitude(db)
  return 10 ^ (db / 20)
end

---Digital Filter resonance for a flat 12 dB per octave high-pass. Measured in
---Renoise 3.5.5: at 12.5% the filter is 3 dB down at its cutoff and follows
---the model in src/dsp/biquad.lua within 0.5 dB. At 0% it also dulls two
---octaves above the cutoff, and from 25% on it adds a bump.
M.FILTER_RESONANCE = 0.125

---Digital Filter cutoff: 20 Hz at 0, 20 kHz at 1, on a curve with base 100.
---@param freq number
---@return number
function M.filter_cutoff(freq)
  local x = 1 + 99 * (math.max(20, math.min(20000, freq)) - 20) / 19980
  return math.log(x) / math.log(100)
end

---The frequency of a Digital Filter cutoff: the inverse of `filter_cutoff`.
---@param value number
---@return number
function M.filter_freq(value)
  return 20 + 19980 * (100 ^ value - 1) / 99
end

---@param moves Move[]
---@return DeviceSpec
local function highpass(moves)
  local freq = 0
  for _, move in ipairs(moves) do
    if move.hand or not moves[1].hand then
      freq = math.max(freq, move.freq)
    end
  end
  return {
    key = "hp",
    name = M.MARK .. "High-pass",
    path = NATIVE .. "Digital Filter",
    params = {
      { index = 1, value = 3 }, -- Type: HighPass
      { index = 2, value = M.filter_cutoff(freq), display = freq },
      { index = 3, value = M.FILTER_RESONANCE },
    },
    moves = moves,
  }
end

---@param moves Move[]
---@return DeviceSpec spec, Move[] dropped
local function equalizer(moves)
  local bells = {} ---@type Move[]
  local low, high = {}, {} ---@type Move[], Move[]
  for _, move in ipairs(moves) do
    if move.shape == "low_shelf" then
      low[#low + 1] = move
    elseif move.shape == "high_shelf" then
      high[#high + 1] = move
    else
      bells[#bells + 1] = move
    end
  end
  -- EQ 10 has eight bell bands. Keep the strongest moves when there are more.
  -- A band that the user set always stays.
  local dropped = {}
  if #bells > M.EQ_BELLS then
    table.sort(bells, function(a, b)
      if (a.hand == true) ~= (b.hand == true) then
        return a.hand == true
      end
      return math.abs(a.gain) > math.abs(b.gain)
    end)
    for i = #bells, M.EQ_BELLS + 1, -1 do
      dropped[#dropped + 1] = table.remove(bells, i)
    end
  end
  table.sort(bells, function(a, b)
    return a.freq < b.freq
  end)
  -- A move that is in the song already keeps its band, so that Apply does not
  -- shuffle the bands of an EQ that the user may have open or automated. The
  -- others take the free bands, in order of frequency.
  local bands = {} ---@type table<integer, Move[]>
  for _, move in ipairs(bells) do
    local n = move.band
    if n and n >= 2 and n <= M.EQ_BELLS + 1 and not bands[n] then
      bands[n] = { move }
    end
  end
  local free = 2
  for _, move in ipairs(bells) do
    if not (move.band and bands[move.band] and bands[move.band][1] == move) then
      while bands[free] do
        free = free + 1
      end
      bands[free] = { move }
    end
  end
  bands[1] = #low > 0 and low or nil
  bands[M.EQ_BANDS] = #high > 0 and high or nil

  -- Parameters: gain 1-10, frequency 11-20, bandwidth 21-30. Band 1 is the low
  -- shelf and band 10 the high shelf.
  local params = {}
  for n = 1, M.EQ_BANDS do
    local here = bands[n]
    local gain = 0
    for _, move in ipairs(here or {}) do
      gain = gain + move.gain
    end
    params[#params + 1] = { index = n, value = gain }
    if here then
      local shelf = n == 1 or n == M.EQ_BANDS
      local octaves = here[1].octaves
        or (shelf and 1)
        or math.max(0.05, math.min(4, biquad.q_to_octaves(here[1].q or 1.4)))
      params[#params + 1] = { index = 10 + n, value = here[1].freq }
      params[#params + 1] = { index = 20 + n, value = octaves }
    end
  end
  return {
    key = "eq",
    name = M.MARK .. "EQ",
    path = NATIVE .. "EQ 10",
    params = params,
    moves = moves,
    bands = bands,
  },
    dropped
end

---Bus Compressor. Ratio, attack and release are stored on curves.
---@param move Move
---@return DeviceSpec
local function compressor(move)
  local ratio = move.ratio or 4
  local attack, release = move.attack_ms or 30, move.release_ms or 150
  return {
    key = "comp",
    name = M.MARK .. "Compressor",
    path = NATIVE .. "Bus Compressor",
    params = {
      { index = 1, value = move.threshold_db or -12, display = move.threshold_db or -12 },
      { index = 2, value = (1 - 1 / ratio) / 0.95, display = ratio },
      { index = 3, value = math.sqrt(math.max(0, attack - 0.1) / 999.9), display = attack },
      { index = 4, value = math.sqrt(math.max(0, release - 1) / 1999), display = release },
      { index = 5, value = move.makeup_db or 0 },
    },
    moves = { move },
  }
end

---Put exact parameter values into a spec: the ones that the user set, and the
---ones that a reset brings back. The user's values win over the plan's own.
---@param spec DeviceSpec
local function exact(spec)
  local position = {}
  for i, param in ipairs(spec.params) do
    position[param.index] = i
  end
  ---@param values table<integer, number>?
  ---@param replace boolean?
  local function merge(values, replace)
    if not values then
      return
    end
    local indices = {}
    for index in pairs(values) do
      indices[#indices + 1] = index
    end
    table.sort(indices)
    for _, index in ipairs(indices) do
      if not position[index] then
        spec.params[#spec.params + 1] = { index = index, value = values[index] }
        position[index] = #spec.params
      elseif replace then
        spec.params[position[index]] = { index = index, value = values[index] }
      end
    end
  end
  if spec.key ~= "eq" then
    merge(spec.moves[1].raw, true)
    for _, move in ipairs(spec.moves) do
      merge(move.restore)
    end
  end
end

---The device specs for one track, in the order of the signal chain.
---@param track TrackPlan
---@return DeviceSpec[] specs, Move[] dropped Moves that did not fit into the EQ.
function M.build(track)
  local specs, dropped = {}, {}

  local dc = moves_for(track, "dc")
  if #dc > 0 then
    specs[#specs + 1] = {
      key = "dc",
      name = M.MARK .. "DC filter",
      path = NATIVE .. "DC Offset",
      params = { { index = 1, value = 0 }, { index = 2, value = 1 } }, -- Auto DC: On
      moves = dc,
    }
  end

  local filters = moves_for(track, "filter")
  if #filters > 0 then
    specs[#specs + 1] = highpass(filters)
  end

  local eq = moves_for(track, "eq")
  if #eq > 0 then
    specs[#specs + 1], dropped = equalizer(eq)
  end

  local compress = moves_for(track, "compressor")
  if #compress > 0 then
    specs[#specs + 1] = compressor(compress[1])
  end

  local stereo = moves_for(track, "stereo")
  if #stereo > 0 then
    specs[#specs + 1] = {
      key = "mono",
      name = M.MARK .. "Mono",
      path = NATIVE .. "Stereo Expander",
      params = { { index = 1, value = 0 }, { index = 2, value = 0 } }, -- Expand: Mono
      moves = stereo,
    }
  end

  local reverb = moves_for(track, "reverb")
  if #reverb > 0 then
    local move = reverb[1]
    specs[#specs + 1] = {
      key = "room",
      name = M.MARK .. "Room",
      path = NATIVE .. "Reverb",
      params = {
        { index = 1, value = amplitude(move.wet_db or -18), display = move.wet_db or -18 },
        { index = 2, value = move.room or 0.15 },
        { index = 5, value = 1 }, -- Dry Mix: 0 dB
      },
      moves = reverb,
    }
  end

  local trim = moves_for(track, "gainer")
  if #trim > 0 then
    local move = trim[1]
    specs[#specs + 1] = {
      key = "trim",
      name = M.MARK .. "Trim",
      path = NATIVE .. "Gainer",
      params = { { index = 1, value = amplitude(move.gain_db or 0), display = move.gain_db or 0 } },
      moves = trim,
    }
  end

  local limit = moves_for(track, "maximizer")
  if #limit > 0 then
    local move = limit[1]
    specs[#specs + 1] = {
      key = "max",
      name = M.MARK .. "Limiter",
      path = NATIVE .. "Maximizer",
      params = {
        { index = 1, value = move.boost_db or 0, display = move.boost_db or 0 },
        { index = 5, value = move.ceiling_db or 0, display = move.ceiling_db or 0 },
      },
      moves = limit,
    }
  end

  for _, spec in ipairs(specs) do
    exact(spec)
  end
  return specs, dropped
end

---True for the names that Clippy gives its devices. A device with a longer
---name, such as "Clippy EQ (2)", is a copy that the user made. It is the
---user's own device, and so is every second device with the same name on a
---track (`owned_in`).
---@param name string
---@return boolean
function M.is_owned(name)
  return name:sub(1, #M.MARK) == M.MARK and M.KEYS[name:sub(#M.MARK + 1)] ~= nil
end

---Which devices of a chain are Clippy's.
---@param names string[] The display names, in chain order.
---@return table<integer, boolean> owned By position.
function M.owned_in(names)
  local owned, seen = {}, {}
  for i, name in ipairs(names) do
    if M.is_owned(name) and not seen[name] then
      owned[i], seen[name] = true, true
    end
  end
  return owned
end

---The key of one of Clippy's devices.
---@param name string Display name.
---@return string
function M.key_of(name)
  return M.KEYS[name:sub(#M.MARK + 1)] or ""
end

-- Reading a device back -------------------------------------------------------

---A band with less gain than this is flat.
M.FLAT_DB = 0.05

---True when two values of a parameter are the same setting.
---@param a number
---@param b number
---@return boolean
function M.near(a, b)
  return math.abs(a - b) <= math.max(5e-4, 1e-3 * math.max(math.abs(a), math.abs(b)))
end

---@param amplitude_value number
---@return number
local function decibels(amplitude_value)
  return 20 * math.log10(math.max(amplitude_value, 1e-6))
end

---One band of an EQ 10, as the numbers of a move.
---@param values table<integer, number> Parameter values, by index.
---@param n integer Band, 1 to 10.
---@return { shape: string, freq: number, gain: number, octaves: number, q: number }
function M.read_band(values, n)
  local octaves = values[20 + n] or 1
  return {
    shape = (n == 1 and "low_shelf") or (n == M.EQ_BANDS and "high_shelf") or "bell",
    freq = values[10 + n] or 1000,
    gain = values[n] or 0,
    octaves = octaves,
    q = biquad.octaves_to_q(math.max(octaves, 0.01)),
  }
end

---The numbers of a move, read from the parameters of one of Clippy's devices:
---the inverse of `build`. The shape is "other" when the device does not do
---the job any more that its name says, for example a high-pass that was set to
---low-pass. An EQ holds several moves, so it is read with `read_band`.
---@param key string Device key.
---@param values table<integer, number> Parameter values, by index.
---@return table<string, number|string> fields
function M.read(key, values)
  if key == "hp" then
    return {
      shape = M.near(values[1], 3) and "highpass" or "other",
      freq = M.filter_freq(values[2]),
    }
  elseif key == "comp" then
    return {
      threshold_db = values[1],
      ratio = 1 / (1 - 0.95 * values[2]),
      attack_ms = 0.1 + 999.9 * values[3] ^ 2,
      release_ms = 1 + 1999 * values[4] ^ 2,
      makeup_db = values[5],
    }
  elseif key == "room" then
    return { wet_db = decibels(values[1]), room = values[2] }
  elseif key == "trim" then
    return { gain_db = decibels(values[1]) }
  elseif key == "max" then
    return { boost_db = values[1], ceiling_db = values[5] }
  elseif key == "mono" then
    return { shape = not M.near(values[1], 0) and "other" or nil }
  elseif key == "dc" then
    return { shape = values[2] < 0.5 and "other" or nil }
  end
  return {}
end

---What Clippy put into a device with the last Apply.
---@class WrittenDevice
---@field key string
---@field asked table<integer, number> What the plan asked for, by parameter index.
---@field values table<integer, number> Every parameter, as the device showed it right after.
---@field seen table<integer, number> Every parameter, as it was when Clippy last looked.
---@field moves string[] Ids of the moves that the device carries out.
---@field labels table<string, string> Their labels, by id.
---@field edited table<string, boolean> The moves that held the user's own values at that Apply, by id.
---@field bands table<integer, string[]> eq: the ids of the moves in each band.
---@field gone boolean? The user removed the device in Renoise.

---True when the song holds what the plan asks for. An automated parameter
---does not count, because the song itself moves it.
---@param spec DeviceSpec
---@param device SongDevice
---@param written WrittenDevice? What the last Apply put there. A device can
---show another value than the one that was asked for, and that is still up to date.
---@return boolean
function M.same(spec, device, written)
  if not device.values or device.path ~= spec.path then
    return false
  end
  for _, param in ipairs(spec.params) do
    local index = param.index
    local found = device.values[index]
    if found and not (device.automated or {})[index] then
      local same = M.near(found, param.value)
        or (spec.key == "eq" and index <= M.EQ_BANDS and math.abs(found - param.value) < M.FLAT_DB)
      if not same and written and written.asked[index] then
        same = M.near(written.asked[index], param.value) and M.near(found, written.values[index])
      end
      if not same then
        return false
      end
    end
  end
  return true
end

---Read the number that a device shows: "0.46 kHz" gives 460, "-INF dB" gives
---minus infinity, and text such as "Mono" gives nil.
---@param text string
---@return number?
function M.parse_display(text)
  if text:find "%-INF" then
    return -math.huge
  end
  local number, unit = text:match "^%s*([%+%-]?[%d%.]+)%s*(%a*)"
  local value = tonumber(number)
  if not value then
    return nil
  end
  if unit and unit:lower() == "khz" then
    value = value * 1000
  end
  return value
end

---True when a shown value is close enough to the wanted one.
---@param shown number?
---@param wanted number
---@return boolean
function M.display_matches(shown, wanted)
  if not shown then
    return true -- nothing to compare with
  end
  local tolerance = math.max(0.06, math.abs(wanted) * 0.06)
  return math.abs(shown - wanted) <= tolerance
end

return M
