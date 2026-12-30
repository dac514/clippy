--[[
  Measurements of one piece of audio. Pure: no `renoise.*`.

  `analyze` reads a WAV through `src/dsp/wav.lua` and returns a `Measurement`:
  level, peak, loudness, stereo correlation and a spectrum in twelfth-octave
  bands. The helpers below it answer the questions that the rules ask, such as
  "is 250 to 500 Hz louder than its neighbours?".

  All band levels are in dB relative to full scale. A full scale sine reads
  -3 dB, in the band that holds it.
]]

local fft = require "src.dsp.fft"

local M = {}

M.BANDS_PER_OCTAVE = 12
M.FIRST_BAND_HZ = 16
M.FLOOR_DB = -120

local log10, sqrt, floor, abs, max, min =
  math.log10, math.sqrt, math.floor, math.abs, math.max, math.min

---@param power number
---@return number
local function to_db(power)
  if power <= 1e-12 then
    return M.FLOOR_DB
  end
  return 10 * log10(power)
end

---@class Measurement
---@field sample_rate integer
---@field seconds number
---@field peak_db number sample peak
---@field rms_db number
---@field crest_db number peak minus RMS
---@field dc number mean sample value, -1 to 1
---@field lufs number integrated loudness (BS.1770 K-weighting and gating)
---@field corr number stereo correlation, 1 when both channels are equal
---@field corr_low number stereo correlation below 150 Hz
---@field clipped integer samples at full scale
---@field total_db number level of the audible spectrum
---@field freqs number[] band centres in Hz
---@field db number[] band levels
---@field silent boolean

---@class Biquad
---@field b0 number
---@field b1 number
---@field b2 number
---@field a1 number
---@field a2 number

---The two K-weighting filters of ITU-R BS.1770 for any sample rate.
---@param rate number
---@return Biquad shelf, Biquad highpass
local function k_weighting(rate)
  local f0, gain, q = 1681.974450955533, 3.999843853973347, 0.7071752369554196
  local k = math.tan(math.pi * f0 / rate)
  local vh = 10 ^ (gain / 20)
  local vb = vh ^ 0.4996667741545416
  local a0 = 1 + k / q + k * k
  local shelf = {
    b0 = (vh + vb * k / q + k * k) / a0,
    b1 = 2 * (k * k - vh) / a0,
    b2 = (vh - vb * k / q + k * k) / a0,
    a1 = 2 * (k * k - 1) / a0,
    a2 = (1 - k / q + k * k) / a0,
  }
  f0, q = 38.13547087602444, 0.5003270373238773
  k = math.tan(math.pi * f0 / rate)
  a0 = 1 + k / q + k * k
  local highpass = {
    b0 = 1,
    b1 = -2,
    b2 = 1,
    a1 = 2 * (k * k - 1) / a0,
    a2 = (1 - k / q + k * k) / a0,
  }
  return shelf, highpass
end

---A 12 dB per octave low-pass, used for the correlation of the low end.
---@param rate number
---@param freq number
---@return Biquad
local function lowpass(rate, freq)
  local w = 2 * math.pi * freq / rate
  local alpha = math.sin(w) / (2 * 0.7071)
  local cosw = math.cos(w)
  local a0 = 1 + alpha
  return {
    b0 = (1 - cosw) / 2 / a0,
    b1 = (1 - cosw) / a0,
    b2 = (1 - cosw) / 2 / a0,
    a1 = -2 * cosw / a0,
    a2 = (1 - alpha) / a0,
  }
end

---@class AnalyzeOptions
---@field fft_size integer? Default 16384.
---@field step fun(fraction: number)? Called after every block, for progress or to yield.

---Measure a whole WAV file.
---@param reader WavReader
---@param opts AnalyzeOptions?
---@return Measurement
function M.analyze(reader, opts)
  opts = opts or {}
  local rate = reader.sample_rate
  local n = opts.fft_size or 16384
  local hop = n / 2
  local plan = fft.plan(n)
  local window = plan.window
  local total = reader.frames

  local re, im, acc = {}, {}, {}
  for i = 1, n do
    re[i], im[i] = 0, 0
  end
  for k = 1, hop do
    acc[k] = 0
  end
  local prev_l, prev_r, cur_l, cur_r = {}, {}, {}, {}
  for i = 1, hop do
    prev_l[i], prev_r[i], cur_l[i], cur_r[i] = 0, 0, 0, 0
  end

  -- Time domain sums.
  local peak, sum_l, sum_r, sum_ll, sum_rr, sum_lr, clipped = 0, 0, 0, 0, 0, 0, 0
  local low_ll, low_rr, low_lr = 0, 0, 0

  -- K-weighting state per channel (two filters in series) and the low-pass.
  local shelf, highpass = k_weighting(rate)
  local sb0, sb1, sb2, sa1, sa2 = shelf.b0, shelf.b1, shelf.b2, shelf.a1, shelf.a2
  local hb0, hb1, hb2, ha1, ha2 = highpass.b0, highpass.b1, highpass.b2, highpass.a1, highpass.a2
  local lp = lowpass(rate, 150)
  local lb0, lb1, lb2, la1, la2 = lp.b0, lp.b1, lp.b2, lp.a1, lp.a2
  local s1l, s2l, h1l, h2l, s1r, s2r, h1r, h2r = 0, 0, 0, 0, 0, 0, 0, 0
  local p1l, p2l, p1r, p2r = 0, 0, 0, 0

  -- Loudness: energy of the K-weighted signal in 100 ms segments.
  local segment_len = floor(rate / 10)
  local segments_l, segments_r = {}, {}
  local seg_l, seg_r, seg_count = 0, 0, 0

  -- One spectrum frame is two blocks, `a` then `b`, under a Hann window. Each
  -- channel's mean is removed first, so that a DC offset does not leak into
  -- the bands. One complex FFT holds both channels: left in the real part,
  -- right in the imaginary part. |X[k]|^2 + |X[n-k]|^2 is then twice the sum
  -- of the two channel spectra.
  local function add_frame(a_l, a_r, a_count, a_sum_l, a_sum_r, b_l, b_r, b_count, b_sum_l, b_sum_r)
    local samples = a_count + b_count
    if samples == 0 then
      return
    end
    local mean_l = (a_sum_l + b_sum_l) / samples
    local mean_r = (a_sum_r + b_sum_r) / samples
    for i = 1, hop do
      if i <= a_count then
        local w = window[i]
        re[i] = (a_l[i] - mean_l) * w
        im[i] = (a_r[i] - mean_r) * w
      else
        re[i], im[i] = 0, 0
      end
      if i <= b_count then
        local w = window[i + hop]
        re[i + hop] = (b_l[i] - mean_l) * w
        im[i + hop] = (b_r[i] - mean_r) * w
      else
        re[i + hop], im[i + hop] = 0, 0
      end
    end
    fft.forward(plan, re, im)
    for k = 1, hop - 1 do
      local a, b = re[k + 1], im[k + 1]
      local c, d = re[n - k + 1], im[n - k + 1]
      acc[k] = acc[k] + a * a + b * b + c * c + d * d
    end
  end

  local first = 1
  local frames_done = 0
  local blocks_read = 0
  local frames_added = 0
  local prev_count, prev_sum_l, prev_sum_r = 0, 0, 0
  while first <= total do
    local _, _, got = reader:read(first, hop, cur_l, cur_r)
    if got == 0 then
      break
    end
    local block_sum_l, block_sum_r = 0, 0

    for i = 1, got do
      local l, r = cur_l[i], cur_r[i]
      local al, ar = abs(l), abs(r)
      if al > peak then
        peak = al
      end
      if ar > peak then
        peak = ar
      end
      if al >= 0.999 or ar >= 0.999 then
        clipped = clipped + 1
      end
      block_sum_l = block_sum_l + l
      block_sum_r = block_sum_r + r
      sum_ll = sum_ll + l * l
      sum_rr = sum_rr + r * r
      sum_lr = sum_lr + l * r

      -- Transposed direct form II biquads.
      local y = sb0 * l + s1l
      s1l = sb1 * l - sa1 * y + s2l
      s2l = sb2 * l - sa2 * y
      local kl = hb0 * y + h1l
      h1l = hb1 * y - ha1 * kl + h2l
      h2l = hb2 * y - ha2 * kl
      y = sb0 * r + s1r
      s1r = sb1 * r - sa1 * y + s2r
      s2r = sb2 * r - sa2 * y
      local kr = hb0 * y + h1r
      h1r = hb1 * y - ha1 * kr + h2r
      h2r = hb2 * y - ha2 * kr
      seg_l = seg_l + kl * kl
      seg_r = seg_r + kr * kr
      seg_count = seg_count + 1
      if seg_count == segment_len then
        segments_l[#segments_l + 1] = seg_l / segment_len
        segments_r[#segments_r + 1] = seg_r / segment_len
        seg_l, seg_r, seg_count = 0, 0, 0
      end

      local ll = lb0 * l + p1l
      p1l = lb1 * l - la1 * ll + p2l
      p2l = lb2 * l - la2 * ll
      local lr = lb0 * r + p1r
      p1r = lb1 * r - la1 * lr + p2r
      p2r = lb2 * r - la2 * lr
      low_ll = low_ll + ll * ll
      low_rr = low_rr + lr * lr
      low_lr = low_lr + ll * lr
    end

    sum_l = sum_l + block_sum_l
    sum_r = sum_r + block_sum_r
    blocks_read = blocks_read + 1
    -- Only full frames go into the spectrum. A frame that ends in the middle
    -- of the sound would add a click that is not in the audio.
    if blocks_read >= 2 and got == hop then
      frames_added = frames_added + 1
      add_frame(
        prev_l,
        prev_r,
        prev_count,
        prev_sum_l,
        prev_sum_r,
        cur_l,
        cur_r,
        got,
        block_sum_l,
        block_sum_r
      )
    end

    prev_l, cur_l = cur_l, prev_l
    prev_r, cur_r = cur_r, prev_r
    prev_count, prev_sum_l, prev_sum_r = got, block_sum_l, block_sum_r
    first = first + got
    frames_done = frames_done + got
    if opts.step then
      opts.step(frames_done / total)
    end
  end

  if frames_added == 0 and blocks_read >= 1 then
    -- Audio shorter than one frame: use what there is, padded with silence.
    -- After the loop, `prev` holds the last block and `cur` the one before it.
    if blocks_read == 1 then
      add_frame(prev_l, prev_r, prev_count, prev_sum_l, prev_sum_r, cur_l, cur_r, 0, 0, 0)
    else
      local a_sum_l, a_sum_r = sum_l - prev_sum_l, sum_r - prev_sum_r
      add_frame(
        cur_l,
        cur_r,
        hop,
        a_sum_l,
        a_sum_r,
        prev_l,
        prev_r,
        prev_count,
        prev_sum_l,
        prev_sum_r
      )
    end
  end

  local count = max(1, frames_done)
  local dc_l, dc_r = sum_l / count, sum_r / count
  local dc = (dc_l + dc_r) / 2
  local mean_square = (sum_ll + sum_rr) / (2 * count)

  -- Calibrate the spectrum so that it adds up to the measured AC power. This
  -- also corrects the last frame, which is partly empty.
  local spectrum_sum = 0
  for k = 1, hop - 1 do
    spectrum_sum = spectrum_sum + acc[k]
  end
  local ac_power = max(0, mean_square - (dc_l * dc_l + dc_r * dc_r) / 2)
  local scale = spectrum_sum > 0 and (ac_power / spectrum_sum) or 0

  local freqs, db = {}, {}
  local df = rate / n
  local half_step = 2 ^ (1 / (2 * M.BANDS_PER_OCTAVE))
  local top = min(rate / 2, 22000)
  local band_sum = 0
  local index = 0
  while true do
    local centre = M.FIRST_BAND_HZ * 2 ^ (index / M.BANDS_PER_OCTAVE)
    local lo, hi = centre / half_step, centre * half_step
    if hi > top then
      break
    end
    local power = 0
    local k_lo = max(1, floor(lo / df + 0.5))
    local k_hi = min(hop - 1, floor(hi / df + 0.5))
    for k = k_lo, k_hi do
      -- Bin k covers (k - 0.5) df to (k + 0.5) df. Take the part inside the band.
      local overlap = min(hi, (k + 0.5) * df) - max(lo, (k - 0.5) * df)
      if overlap > 0 then
        power = power + acc[k] * scale * overlap / df
      end
    end
    index = index + 1
    freqs[index] = centre
    db[index] = to_db(power)
    band_sum = band_sum + power
  end

  -- Gated loudness.
  if seg_count > 0 and #segments_l < 4 then
    segments_l[#segments_l + 1] = seg_l / seg_count
    segments_r[#segments_r + 1] = seg_r / seg_count
  end
  local blocks = {}
  if #segments_l >= 4 then
    for j = 1, #segments_l - 3 do
      local z = 0
      for s = j, j + 3 do
        z = z + segments_l[s] + segments_r[s]
      end
      blocks[#blocks + 1] = z / 4
    end
  else
    local z = 0
    for s = 1, #segments_l do
      z = z + segments_l[s] + segments_r[s]
    end
    blocks[1] = z / max(1, #segments_l)
  end
  local function gated_mean(threshold_db)
    local z, used = 0, 0
    for _, block in ipairs(blocks) do
      if -0.691 + to_db(block) > threshold_db then
        z = z + block
        used = used + 1
      end
    end
    return used > 0 and (z / used) or 0
  end
  local absolute = gated_mean(-70)
  local lufs = M.FLOOR_DB
  if absolute > 0 then
    local relative = gated_mean(-0.691 + to_db(absolute) - 10)
    if relative > 0 then
      lufs = -0.691 + to_db(relative)
    end
  end

  local peak_db = peak > 0 and 20 * log10(peak) or M.FLOOR_DB
  local rms_db = to_db(mean_square)
  local function correlation(lr, ll, rr)
    local denominator = sqrt(ll * rr)
    if denominator <= 1e-12 then
      return 1
    end
    return lr / denominator
  end

  ---@type Measurement
  return {
    sample_rate = rate,
    seconds = frames_done / rate,
    peak_db = peak_db,
    rms_db = rms_db,
    crest_db = peak_db - rms_db,
    dc = dc,
    lufs = lufs,
    corr = correlation(sum_lr, sum_ll, sum_rr),
    corr_low = correlation(low_lr, low_ll, low_rr),
    clipped = clipped,
    total_db = to_db(band_sum),
    freqs = freqs,
    db = db,
    silent = rms_db < -80,
  }
end

---Build a measurement from a curve, for tests and for drawing.
---@param curve fun(freq: number): number band level in dB at `freq`
---@param fields table? other fields to set
---@return Measurement
function M.from_curve(curve, fields)
  local freqs, db = {}, {}
  local sum = 0
  local index = 0
  while true do
    local centre = M.FIRST_BAND_HZ * 2 ^ (index / M.BANDS_PER_OCTAVE)
    if centre > 20000 then
      break
    end
    index = index + 1
    freqs[index] = centre
    db[index] = max(M.FLOOR_DB, curve(centre))
    sum = sum + 10 ^ (db[index] / 10)
  end
  local total = to_db(sum)
  local m = {
    sample_rate = 44100,
    seconds = 10,
    peak_db = total + 12,
    rms_db = total,
    crest_db = 12,
    dc = 0,
    lufs = total,
    corr = 1,
    corr_low = 1,
    clipped = 0,
    total_db = total,
    freqs = freqs,
    db = db,
    silent = total < -80,
  }
  for key, value in pairs(fields or {}) do
    m[key] = value
  end
  return m
end

---The measurement of a track that plays nothing. Listen uses it for a track
---without notes, which it does not render.
---@return Measurement
function M.silence()
  return M.from_curve(
    function()
      return M.FLOOR_DB
    end,
    { peak_db = M.FLOOR_DB, rms_db = M.FLOOR_DB, lufs = M.FLOOR_DB, crest_db = 0, silent = true }
  )
end

-- Questions about the spectrum -----------------------------------------------

---Index range of the bands whose centre lies in `lo`..`hi`.
---@param m Measurement
---@param lo number
---@param hi number
---@return integer first, integer last last < first when no band matches
local function band_range(m, lo, hi)
  local freqs = m.freqs
  local first, last = 1, 0
  for i = 1, #freqs do
    if freqs[i] < lo then
      first = i + 1
    elseif freqs[i] <= hi then
      last = i
    else
      break
    end
  end
  return first, last
end

---Level of everything between `lo` and `hi`, as one number in dB.
---@param m Measurement
---@param lo number
---@param hi number
---@return number
function M.level(m, lo, hi)
  local first, last = band_range(m, lo, hi)
  local sum = 0
  for i = first, last do
    sum = sum + 10 ^ (m.db[i] / 10)
  end
  return to_db(sum)
end

---Average band level between `lo` and `hi`, or nil when no band lies there.
---@param m Measurement
---@param lo number
---@param hi number
---@return number?
function M.mean_db(m, lo, hi)
  local first, last = band_range(m, lo, hi)
  if last < first then
    return nil
  end
  local sum = 0
  for i = first, last do
    sum = sum + m.db[i]
  end
  return sum / (last - first + 1)
end

---How far the range `lo`..`hi` stands above the ranges on both sides of it,
---in dB. Each side is as wide (in octaves) as the range. A smooth spectrum
---gives about 0, whatever its tilt.
---@param m Measurement
---@param lo number
---@param hi number
---@return number
function M.bump(m, lo, hi)
  local inside = M.mean_db(m, lo, hi)
  if not inside then
    return 0
  end
  local width = max(hi / lo, 2 ^ 0.5)
  local below = M.mean_db(m, lo / width, lo * 0.999)
  local above = M.mean_db(m, hi * 1.001, hi * width)
  local outside
  if below and above then
    outside = (below + above) / 2
  else
    outside = below or above
  end
  if not outside then
    return 0
  end
  return inside - outside
end

---Band levels, each averaged with `reach` neighbours on both sides.
---@param m Measurement
---@param reach integer
---@return number[]
local function smoothed(m, reach)
  if reach <= 0 then
    return m.db
  end
  local values = {}
  for i = 1, #m.db do
    local sum, count = 0, 0
    for j = max(1, i - reach), min(#m.db, i + reach) do
      sum = sum + m.db[j]
      count = count + 1
    end
    values[i] = sum / count
  end
  return values
end

---The band between `lo` and `hi` that stands out most above its surroundings.
---The surroundings are the bands up to two thirds of an octave away, without
---the nearest neighbours.
---
---`smooth` averages each band with that many neighbours on each side first.
---Use it for pitched sounds: the harmonics of a played note are single narrow
---lines, and a real resonance is wider. With smoothing, a single line counts
---for little and a resonance still shows.
---@param m Measurement
---@param lo number
---@param hi number
---@param smooth integer? Default 0.
---@return number? freq, number prominence in dB
function M.peak(m, lo, hi, smooth)
  local first, last = band_range(m, lo, hi)
  smooth = smooth or 0
  local values = smoothed(m, smooth)
  local gap = 2 + smooth
  local reach = floor(M.BANDS_PER_OCTAVE * 2 / 3) + smooth
  local best_freq, best = nil, -math.huge
  local around = {}
  for i = first, last do
    local count = 0
    for j = i - reach, i + reach do
      if abs(j - i) > gap and values[j] then
        count = count + 1
        around[count] = values[j]
      end
    end
    if count > 0 then
      for j = count + 1, #around do
        around[j] = nil
      end
      table.sort(around)
      local median = around[floor((count + 1) / 2)]
      local prominence = values[i] - median
      if prominence > best then
        best_freq, best = m.freqs[i], prominence
      end
    end
  end
  if not best_freq then
    return nil, 0
  end
  return best_freq, best
end

---Centre of the loudest band between `lo` and `hi`. With `smooth`, the
---loudest region counts, and not a single note that happens to be loud.
---@param m Measurement
---@param lo number
---@param hi number
---@param smooth integer? Default 0.
---@return number? freq, number level
function M.strongest(m, lo, hi, smooth)
  local first, last = band_range(m, lo, hi)
  local values = smoothed(m, smooth or 0)
  local best_freq, best = nil, -math.huge
  for i = first, last do
    if values[i] > best then
      best_freq, best = m.freqs[i], values[i]
    end
  end
  return best_freq, best
end

---True when the range holds sound worth boosting: it is not more than
---`below_total` dB under the level of the whole track, and not near silence.
---@param m Measurement
---@param lo number
---@param hi number
---@param below_total number? Default 45.
---@return boolean
function M.has_energy(m, lo, hi, below_total)
  local level = M.level(m, lo, hi)
  return level > -90 and level >= m.total_db - (below_total or 45)
end

---The lowest frequency that still carries real signal: the first band within
---`below_peak` dB of the loudest band.
---@param m Measurement
---@param below_peak number? Default 30.
---@return number?
function M.low_edge(m, below_peak)
  local loudest = -math.huge
  for i = 1, #m.db do
    loudest = max(loudest, m.db[i])
  end
  for i = 1, #m.db do
    if m.db[i] >= loudest - (below_peak or 30) then
      return m.freqs[i]
    end
  end
  return nil
end

---Spectral centre of gravity in Hz, on a logarithmic frequency axis.
---@param m Measurement
---@return number
function M.centroid(m)
  local weight, sum = 0, 0
  for i = 1, #m.db do
    local power = 10 ^ (m.db[i] / 10)
    weight = weight + power
    sum = sum + power * math.log(m.freqs[i])
  end
  if weight <= 0 then
    return 0
  end
  return math.exp(sum / weight)
end

return M
