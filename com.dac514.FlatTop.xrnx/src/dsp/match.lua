--[[
  Reference matching: fit a few broad EQ bands so that the tone of the master
  comes close to the tone of a reference track. Pure: no `renoise.*`.

  This feature is not in the gist. It compares the long-term spectra, ignores
  the difference in overall level, and fits six broad bands to what remains.
]]

local biquad = require "src.dsp.biquad"

local M = {}

---@param freq number
---@return string
local function hz(freq)
  if freq >= 1000 then
    return ("%g kHz"):format(freq / 1000)
  end
  return ("%d Hz"):format(freq)
end

M.LOW_HZ, M.HIGH_HZ = 40, 14000
-- Bands with less gain than this are left out.
M.MIN_DB = 0.5

---The six broad bands that the fit can use. Their frequencies are fixed, and
---the fit only chooses the gains. That keeps the result smooth: it follows the
---tone of the reference and not every detail of its spectrum.
---@type { shape: "low_shelf"|"bell"|"high_shelf", freq: number, q: number? }[]
M.LAYOUT = {
  { shape = "low_shelf", freq = 100 },
  { shape = "bell", freq = 250, q = 0.7 },
  { shape = "bell", freq = 800, q = 0.7 },
  { shape = "bell", freq = 2500, q = 0.7 },
  { shape = "bell", freq = 6000, q = 0.7 },
  { shape = "high_shelf", freq = 10000 },
}

---Average of `values` over `reach` neighbours on each side.
---@param values number[]
---@param reach integer
---@return number[]
local function smooth(values, reach)
  local out = {}
  for i = 1, #values do
    local sum, count = 0, 0
    for j = math.max(1, i - reach), math.min(#values, i + reach) do
      sum = sum + values[j]
      count = count + 1
    end
    out[i] = sum / count
  end
  return out
end

---How the reference differs in tone from the mix, per band, in dB. Positive
---means that the reference has more there. The overall level is removed.
---`usable` marks the bands where both carry sound. The others read 0.
---@param mix Measurement
---@param reference Measurement
---@return number[] freqs, number[] difference, boolean[] usable
function M.difference(mix, reference)
  local count = math.min(#mix.freqs, #reference.freqs)
  local freqs, a, b = {}, {}, {}
  for i = 1, count do
    freqs[i] = mix.freqs[i]
    a[i], b[i] = mix.db[i], reference.db[i]
  end
  a, b = smooth(a, 4), smooth(b, 4)
  local sum, used = 0, 0
  local usable = {}
  for i = 1, count do
    local in_range = freqs[i] >= M.LOW_HZ and freqs[i] <= M.HIGH_HZ
    usable[i] = in_range and a[i] > mix.total_db - 60 and b[i] > reference.total_db - 60
    if usable[i] then
      sum = sum + (b[i] - a[i])
      used = used + 1
    end
  end
  local offset = used > 0 and (sum / used) or 0
  local difference = {}
  for i = 1, count do
    difference[i] = usable[i] and (b[i] - a[i] - offset) or 0
  end
  return freqs, difference, usable
end

---@param band { shape: string, freq: number, q: number? }
---@param gain number
---@return Coefficients
local function filter(band, gain)
  if band.shape == "low_shelf" then
    return biquad.low_shelf(band.freq, gain)
  elseif band.shape == "high_shelf" then
    return biquad.high_shelf(band.freq, gain)
  end
  return biquad.bell(band.freq, gain, band.q or 0.7)
end

---Solve the linear system `a x = b` in place (Gaussian elimination).
---@param a number[][]
---@param b number[]
---@return number[]
local function solve(a, b)
  local n = #b
  for col = 1, n do
    local pivot = col
    for row = col + 1, n do
      if math.abs(a[row][col]) > math.abs(a[pivot][col]) then
        pivot = row
      end
    end
    a[col], a[pivot] = a[pivot], a[col]
    b[col], b[pivot] = b[pivot], b[col]
    local diagonal = a[col][col]
    if math.abs(diagonal) > 1e-12 then
      for row = col + 1, n do
        local factor = a[row][col] / diagonal
        for k = col, n do
          a[row][k] = a[row][k] - factor * a[col][k]
        end
        b[row] = b[row] - factor * b[col]
      end
    end
  end
  local x = {}
  for row = n, 1, -1 do
    local sum = b[row]
    for k = row + 1, n do
      sum = sum - a[row][k] * x[k]
    end
    local diagonal = a[row][row]
    x[row] = math.abs(diagonal) > 1e-12 and (sum / diagonal) or 0
  end
  return x
end

---Choose the gains of the layout's bands so that their combined curve comes
---closest to `difference` (least squares over the usable bands).
---@param freqs number[]
---@param difference number[]
---@param usable boolean[]
---@param max_gain number
---@return { shape: string, freq: number, q: number?, gain: number }[]
function M.fit(freqs, difference, usable, max_gain)
  local layout = M.LAYOUT
  local n = #layout
  -- In dB, a filter's curve grows almost in proportion to its gain. So each
  -- band is described by the shape of its curve at 1 dB.
  local probe = 3
  local shapes = {}
  for j = 1, n do
    local k = filter(layout[j], probe)
    local shape = {}
    for i = 1, #freqs do
      shape[i] = biquad.response_db(k, freqs[i]) / probe
    end
    shapes[j] = shape
  end
  local a, b = {}, {}
  for j = 1, n do
    a[j] = {}
    b[j] = 0
    for k = 1, n do
      a[j][k] = 0
    end
  end
  local points = 0
  for i = 1, #freqs do
    if usable[i] then
      points = points + 1
      for j = 1, n do
        b[j] = b[j] + shapes[j][i] * difference[i]
        for k = 1, n do
          a[j][k] = a[j][k] + shapes[j][i] * shapes[k][i]
        end
      end
    end
  end
  if points < n then
    return {}
  end
  for j = 1, n do
    a[j][j] = a[j][j] + 0.01 * points -- a little damping keeps neighbours from fighting
  end
  local gains = solve(a, b)
  local bands = {}
  for j = 1, n do
    local gain = math.max(-max_gain, math.min(max_gain, gains[j]))
    if math.abs(gain) >= M.MIN_DB then
      bands[#bands + 1] =
        { shape = layout[j].shape, freq = layout[j].freq, q = layout[j].q, gain = gain }
    end
  end
  return bands
end

---Plan moves that bring the mix closer to the reference.
---@param mix Measurement
---@param reference Measurement
---@param max_gain number? Default 6 dB.
---@return Move[]
function M.moves(mix, reference, max_gain)
  local freqs, difference, usable = M.difference(mix, reference)
  local moves = {}
  for n, band in ipairs(M.fit(freqs, difference, usable, max_gain or 6)) do
    local where
    if band.shape == "low_shelf" then
      where = "below " .. hz(band.freq)
    elseif band.shape == "high_shelf" then
      where = "above " .. hz(band.freq)
    else
      where = "around " .. hz(band.freq)
    end
    moves[#moves + 1] = {
      id = "match" .. n,
      kind = "match",
      device = "eq",
      shape = band.shape,
      freq = band.freq,
      gain = band.gain,
      q = band.q,
      on = true,
      label = "Match",
      rule = "Flat Top's master rules / Reference",
      reason = "Bring the tone of the mix closer to the reference track.",
      evidence = ("The reference has %.1f dB %s %s."):format(
        math.abs(band.gain),
        band.gain > 0 and "more" or "less",
        where
      ),
    }
  end
  return moves
end

return M
