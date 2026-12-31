--[[
  Frequency response of the filters that a plan uses. Pure: no `renoise.*`.

  The dialog draws the EQ curve with this, and reference matching uses it to
  fit bands. The formulas are the usual "Audio EQ Cookbook" biquads. They are
  a model of Renoise's devices, good enough to draw and to fit, and they are
  not used to process audio.
]]

local M = {}

local sin, cos, sqrt, log10, pi = math.sin, math.cos, math.sqrt, math.log10, math.pi

M.RATE = 44100

---Convert a Q value to a bandwidth in octaves, as the EQ devices want it.
---@param q number
---@return number
function M.q_to_octaves(q)
  local x = 1 / (2 * q)
  return 2 / math.log(2) * math.log(x + sqrt(x * x + 1))
end

---Convert a bandwidth in octaves to a Q value.
---@param octaves number
---@return number
function M.octaves_to_q(octaves)
  local x = math.log(2) / 2 * octaves
  local sinh = (math.exp(x) - math.exp(-x)) / 2
  return 1 / (2 * sinh)
end

---@class Coefficients
---@field b0 number
---@field b1 number
---@field b2 number
---@field a0 number
---@field a1 number
---@field a2 number

---@param freq number
---@param gain number dB
---@param q number
---@param rate number?
---@return Coefficients
function M.bell(freq, gain, q, rate)
  local a = 10 ^ (gain / 40)
  local w = 2 * pi * freq / (rate or M.RATE)
  local alpha = sin(w) / (2 * q)
  return {
    b0 = 1 + alpha * a,
    b1 = -2 * cos(w),
    b2 = 1 - alpha * a,
    a0 = 1 + alpha / a,
    a1 = -2 * cos(w),
    a2 = 1 - alpha / a,
  }
end

---@param freq number
---@param gain number dB
---@param rate number?
---@return Coefficients
function M.low_shelf(freq, gain, rate)
  local a = 10 ^ (gain / 40)
  local w = 2 * pi * freq / (rate or M.RATE)
  local alpha = sin(w) / 2 * sqrt(2)
  local c, root = cos(w), 2 * sqrt(a) * alpha
  return {
    b0 = a * ((a + 1) - (a - 1) * c + root),
    b1 = 2 * a * ((a - 1) - (a + 1) * c),
    b2 = a * ((a + 1) - (a - 1) * c - root),
    a0 = (a + 1) + (a - 1) * c + root,
    a1 = -2 * ((a - 1) + (a + 1) * c),
    a2 = (a + 1) + (a - 1) * c - root,
  }
end

---@param freq number
---@param gain number dB
---@param rate number?
---@return Coefficients
function M.high_shelf(freq, gain, rate)
  local a = 10 ^ (gain / 40)
  local w = 2 * pi * freq / (rate or M.RATE)
  local alpha = sin(w) / 2 * sqrt(2)
  local c, root = cos(w), 2 * sqrt(a) * alpha
  return {
    b0 = a * ((a + 1) + (a - 1) * c + root),
    b1 = -2 * a * ((a - 1) + (a + 1) * c),
    b2 = a * ((a + 1) + (a - 1) * c - root),
    a0 = (a + 1) - (a - 1) * c + root,
    a1 = 2 * ((a - 1) - (a + 1) * c),
    a2 = (a + 1) - (a - 1) * c - root,
  }
end

---A 12 dB per octave high-pass.
---@param freq number
---@param rate number?
---@return Coefficients
function M.highpass(freq, rate)
  local w = 2 * pi * freq / (rate or M.RATE)
  local alpha = sin(w) / (2 * 0.7071)
  local c = cos(w)
  return {
    b0 = (1 + c) / 2,
    b1 = -(1 + c),
    b2 = (1 + c) / 2,
    a0 = 1 + alpha,
    a1 = -2 * c,
    a2 = 1 - alpha,
  }
end

---Gain of one filter at `freq`, in dB.
---@param k Coefficients
---@param freq number
---@param rate number?
---@return number
function M.response_db(k, freq, rate)
  local w = 2 * pi * freq / (rate or M.RATE)
  local c1, s1, c2, s2 = cos(w), sin(w), cos(2 * w), sin(2 * w)
  local nr = k.b0 + k.b1 * c1 + k.b2 * c2
  local ni = -(k.b1 * s1 + k.b2 * s2)
  local dr = k.a0 + k.a1 * c1 + k.a2 * c2
  local di = -(k.a1 * s1 + k.a2 * s2)
  local numerator = nr * nr + ni * ni
  local denominator = dr * dr + di * di
  if numerator <= 1e-20 then
    return -120
  end
  return 10 * log10(numerator / denominator)
end

---Coefficients for one move of a plan, or nil when the move is not a filter.
---@param move table A plan move with `device`, `shape`, `freq`, `gain`, `q`.
---@param rate number?
---@return Coefficients?
function M.for_move(move, rate)
  if move.shape == "other" then
    return nil -- the user turned the device into something that has no model here
  elseif move.device == "filter" then
    return M.highpass(move.freq, rate)
  elseif move.device == "eq" then
    if move.shape == "low_shelf" then
      return M.low_shelf(move.freq, move.gain, rate)
    elseif move.shape == "high_shelf" then
      return M.high_shelf(move.freq, move.gain, rate)
    end
    return M.bell(move.freq, move.gain, move.q or 1.4, rate)
  end
  return nil
end

---Combined gain of all filter moves at each of `freqs`, in dB.
---@param moves table[]
---@param freqs number[]
---@param rate number?
---@return number[]
function M.curve(moves, freqs, rate)
  local filters = {}
  for _, move in ipairs(moves) do
    local k = M.for_move(move, rate)
    if k then
      filters[#filters + 1] = k
    end
  end
  local out = {}
  for i, freq in ipairs(freqs) do
    local sum = 0
    for _, k in ipairs(filters) do
      sum = sum + M.response_db(k, freq, rate)
    end
    out[i] = sum
  end
  return out
end

return M
