--[[
  Tests for src/dsp: the FFT, the WAV reader, the measurements and the filter
  curves. Signals are generated here, so the expected values are known.
]]

local t = require "tests.helper"
local fft = require "src.dsp.fft"
local wav = require "src.dsp.wav"
local measure = require "src.dsp.measure"
local biquad = require "src.dsp.biquad"

---@param got number
---@param want number
---@param tolerance number
---@param msg string
local function near(got, want, tolerance, msg)
  t.check(
    math.abs(got - want) <= tolerance,
    ("%s: got %.3f, want %.3f +/- %.3f"):format(msg, got, want, tolerance)
  )
end

local RATE = 44100

---@param seconds number
---@param fn fun(time: number): number, number
---@return number[] left, number[] right
local function signal(seconds, fn)
  local left, right = {}, {}
  for i = 1, math.floor(seconds * RATE) do
    left[i], right[i] = fn((i - 1) / RATE)
  end
  return left, right
end

-- FFT -------------------------------------------------------------------------

do
  local n = 64
  local plan = fft.plan(n)
  local re, im = {}, {}
  for i = 1, n do
    re[i] = math.cos(2 * math.pi * 5 * (i - 1) / n)
    im[i] = 0
  end
  fft.forward(plan, re, im)
  near(re[6], n / 2, 1e-9, "fft: a cosine at bin 5 lands in bin 5")
  near(re[n - 5 + 1], n / 2, 1e-9, "fft: and in its mirror bin")
  near(re[4], 0, 1e-9, "fft: other bins are empty")
  t.fails(function()
    fft.plan(100)
  end, "power of two", "fft: sizes that are not a power of two are refused")
end

-- WAV -------------------------------------------------------------------------

for _, format in ipairs { "pcm16", "float32" } do
  local path = os.tmpname()
  local left, right = signal(0.01, function(time)
    return 0.5 * math.sin(2 * math.pi * 440 * time), -0.25
  end)
  wav.write(path, RATE, left, right, format)
  local reader = assert(wav.open(path))
  t.eq(reader.sample_rate, RATE, format .. ": sample rate")
  t.eq(reader.channels, 2, format .. ": channels")
  t.eq(reader.frames, #left, format .. ": frame count")
  local l, r, got = reader:read(1, #left)
  t.eq(got, #left, format .. ": all frames are decoded")
  local worst = 0
  for i = 1, #left do
    worst = math.max(worst, math.abs(l[i] - left[i]), math.abs(r[i] - right[i]))
  end
  near(worst, 0, format == "pcm16" and 1e-4 or 1e-7, format .. ": samples survive a round trip")
  local _, _, tail = reader:read(#left - 9, 100)
  t.eq(tail, 10, format .. ": a read past the end is cut short")
  reader:close()
  os.remove(path)
end

do
  local path = os.tmpname()
  local file = assert(io.open(path, "wb"))
  file:write "this is not audio"
  file:close()
  local reader, err = wav.open(path)
  t.check(reader == nil and err ~= nil, "wav: a file that is not a WAV is refused")
  os.remove(path)
end

-- Measurements of real signals ------------------------------------------------

---@param fn fun(time: number): number, number
---@param seconds number
---@return Measurement
local function analyze(seconds, fn)
  local path = os.tmpname()
  local left, right = signal(seconds, fn)
  wav.write(path, RATE, left, right, "float32")
  local reader = assert(wav.open(path))
  local m = measure.analyze(reader)
  reader:close()
  os.remove(path)
  return m
end

do
  local m = analyze(3, function(time)
    local v = 0.5 * math.sin(2 * math.pi * 1000 * time)
    return v, v
  end)
  near(m.peak_db, -6.02, 0.05, "sine: peak")
  near(m.rms_db, -9.03, 0.05, "sine: RMS")
  near(m.crest_db, 3.01, 0.1, "sine: crest factor")
  near(m.lufs, -6.02, 0.15, "sine: a 1 kHz stereo sine at -6 dBFS reads -6 LUFS")
  near(m.corr, 1, 1e-6, "sine: equal channels correlate fully")
  near(m.total_db, -9.03, 0.1, "sine: the spectrum adds up to the RMS level")
  local freq, level = measure.strongest(m, 100, 10000)
  near(freq or 0, 1000, 40, "sine: the loudest band is the one at 1 kHz")
  near(level, -9.03, 1.5, "sine: and it holds nearly all of the level")
  t.check(measure.level(m, 100, 500) < -60, "sine: the bands far below are empty")
  t.check(not m.silent, "sine: not silent")
  t.eq(m.clipped, 0, "sine: no clipping")
  local peak_freq, prominence = measure.peak(m, 500, 2000)
  near(peak_freq or 0, 1000, 40, "sine: the peak is found at 1 kHz")
  t.check(prominence > 30, "sine: and it stands far above its surroundings")
end

do
  local m = analyze(1, function(time)
    local v = math.sin(2 * math.pi * 80 * time)
    return v, -v
  end)
  near(m.corr, -1, 1e-6, "stereo: inverted channels correlate at -1")
  near(m.corr_low, -1, 0.01, "stereo: also in the low end")
  t.check(m.clipped > 0, "clipping: samples at full scale are counted")
end

do
  local m = analyze(1, function(time)
    return 0.25 + 0.1 * math.sin(2 * math.pi * 500 * time), 0.25
  end)
  near(m.dc, 0.25, 0.001, "dc: the offset is measured")
  near(measure.level(m, 400, 630), -26.02, 0.5, "dc: the offset stays out of the audible bands")
end

do
  local m = analyze(0.5, function()
    return 0, 0
  end)
  t.check(m.silent, "silence: is reported as silent")
  t.eq(m.lufs, measure.FLOOR_DB, "silence: loudness is the floor")
end

-- Questions about a spectrum --------------------------------------------------

do
  local flat = measure.from_curve(function()
    return -30
  end)
  near(measure.bump(flat, 250, 500), 0, 0.01, "bump: a flat spectrum has none")

  local tilted = measure.from_curve(function(freq)
    return -20 - 4.5 * math.log(freq / 100) / math.log(2)
  end)
  near(measure.bump(tilted, 250, 500), 0, 0.3, "bump: a tilted spectrum has none")

  local muddy = measure.from_curve(function(freq)
    return (freq >= 250 and freq <= 500) and -24 or -30
  end)
  near(measure.bump(muddy, 250, 500), 6, 0.01, "bump: a 6 dB hump reads 6 dB")
  near(measure.mean_db(muddy, 250, 500) or 0, -24, 0.01, "mean_db: inside the hump")
  t.eq(measure.mean_db(muddy, 30000, 40000), nil, "mean_db: no band, no value")

  local ringing = measure.from_curve(function(freq)
    return (math.abs(freq - 3044) < 60) and -20 or -30
  end)
  local freq, prominence = measure.peak(ringing, 2500, 4000)
  near(freq or 0, 3044, 100, "peak: the ringing band is found")
  near(prominence, 10, 0.01, "peak: it stands 10 dB above the rest")
  local _, none = measure.peak(flat, 2500, 4000)
  near(none, 0, 0.01, "peak: a flat spectrum has none")

  local dark = measure.from_curve(function(freq)
    return freq < 2000 and -20 or -110
  end)
  t.check(measure.has_energy(dark, 60, 120), "has_energy: the low end holds sound")
  t.check(not measure.has_energy(dark, 9000, 15000), "has_energy: the top is empty")

  local thin = measure.from_curve(function(freq)
    return freq < 200 and -100 or -20
  end)
  near(measure.low_edge(thin) or 0, 200, 15, "low_edge: where the signal starts")
  t.check(measure.centroid(thin) > measure.centroid(dark), "centroid: bright sounds sit higher")
end

-- Filter curves ---------------------------------------------------------------

do
  near(
    biquad.response_db(biquad.bell(1000, 6, 1.4), 1000),
    6,
    0.001,
    "bell: full gain at its centre"
  )
  near(biquad.response_db(biquad.bell(1000, -4, 2), 100), 0, 0.1, "bell: no effect far away")
  near(biquad.response_db(biquad.highpass(100), 100), -3.01, 0.05, "highpass: -3 dB at the cutoff")
  near(biquad.response_db(biquad.highpass(100), 50), -12.3, 0.5, "highpass: 12 dB per octave")
  near(biquad.response_db(biquad.high_shelf(6000, 3), 18000), 3, 0.2, "high shelf: full gain above")
  near(biquad.response_db(biquad.high_shelf(6000, 3), 200), 0, 0.1, "high shelf: none below")
  near(biquad.response_db(biquad.low_shelf(100, -3), 20), -3, 0.3, "low shelf: full gain below")
  near(biquad.q_to_octaves(1.414), 1, 0.01, "q: 1.41 is one octave")
  near(biquad.octaves_to_q(biquad.q_to_octaves(2.8)), 2.8, 1e-6, "q: the conversion reverses")

  local curve = biquad.curve({
    { device = "eq", shape = "bell", freq = 300, gain = -3, q = 1.4 },
    { device = "filter", shape = "highpass", freq = 60 },
    { device = "compressor", ratio = 4 },
  }, { 60, 300, 5000 })
  near(curve[1], -3.1, 0.2, "curve: the high-pass acts at 60 Hz")
  near(curve[2], -3, 0.1, "curve: the bell acts at 300 Hz")
  near(curve[3], 0, 0.05, "curve: nothing acts at 5 kHz")
end

do -- A track that plays nothing.
  local nothing = measure.silence()
  t.eq(nothing.silent, true, "silence: it is silent")
  t.check(nothing.lufs <= -100, "silence: no loudness")
  t.check(#nothing.freqs > 50 and #nothing.db == #nothing.freqs, "silence: it has every band")
  t.eq(measure.has_energy(nothing, 20, 20000, 25), false, "silence: no band has energy")
end

t.done()
