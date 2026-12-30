--[[
  Radix-2 FFT in plain Lua. Pure: no `renoise.*`.

  LuaJIT inside Renoise has no FFI, so the transform works on ordinary Lua
  arrays (1-based) of real and imaginary parts.
]]

local M = {}

---@class FftPlan
---@field n integer
---@field reverse integer[] bit-reversed index (1-based) of each position
---@field cos number[]
---@field sin number[]
---@field window number[] Hann window

---@type table<integer, FftPlan>
local plans = {}

---@param n integer A power of two.
---@return FftPlan
function M.plan(n)
  local plan = plans[n]
  if plan then
    return plan
  end
  local bits = 0
  while 2 ^ bits < n do
    bits = bits + 1
  end
  assert(2 ^ bits == n, "FFT size must be a power of two")
  local reverse = {}
  for i = 0, n - 1 do
    local r, v = 0, i
    for _ = 1, bits do
      r = r * 2 + v % 2
      v = math.floor(v / 2)
    end
    reverse[i + 1] = r + 1
  end
  local cos, sin = {}, {}
  for k = 0, n / 2 - 1 do
    local angle = -2 * math.pi * k / n
    cos[k + 1] = math.cos(angle)
    sin[k + 1] = math.sin(angle)
  end
  local window = {}
  for i = 0, n - 1 do
    window[i + 1] = 0.5 - 0.5 * math.cos(2 * math.pi * i / n)
  end
  plan = { n = n, reverse = reverse, cos = cos, sin = sin, window = window }
  plans[n] = plan
  return plan
end

---In-place forward transform of `re`/`im` (length `plan.n`).
---@param plan FftPlan
---@param re number[]
---@param im number[]
function M.forward(plan, re, im)
  local n, reverse = plan.n, plan.reverse
  for i = 1, n do
    local j = reverse[i]
    if j > i then
      re[i], re[j] = re[j], re[i]
      im[i], im[j] = im[j], im[i]
    end
  end
  local cos, sin = plan.cos, plan.sin
  local size = 2
  while size <= n do
    local half = size / 2
    local step = n / size
    for start = 1, n, size do
      local k = 1
      for i = start, start + half - 1 do
        local j = i + half
        local wr, wi = cos[k], sin[k]
        local xr, xi = re[j], im[j]
        local tr = wr * xr - wi * xi
        local ti = wr * xi + wi * xr
        local ur, ui = re[i], im[i]
        re[j] = ur - tr
        im[j] = ui - ti
        re[i] = ur + tr
        im[i] = ui + ti
        k = k + step
      end
    end
    size = size * 2
  end
end

return M
