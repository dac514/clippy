--[[
  WAV file reader (and a small writer for tests). Pure: no `renoise.*`.

  The reader never loads the whole file: `reader:read(first, count)` decodes
  one block of frames, so a long reference track costs no memory.
  Supported: PCM 8, 16, 24 and 32 bit, and 32 bit float; one or two channels
  are used (more channels are read, only the first two are returned).
]]

local M = {}

local byte, char, floor, ldexp, frexp = string.byte, string.char, math.floor, math.ldexp, math.frexp

---@param s string
---@param pos integer
---@return integer
local function u16(s, pos)
  local a, b = byte(s, pos, pos + 1)
  return a + b * 256
end

---@param s string
---@param pos integer
---@return integer
local function u32(s, pos)
  local a, b, c, d = byte(s, pos, pos + 3)
  return a + b * 256 + c * 65536 + d * 16777216
end

---@class WavReader
---@field path string
---@field sample_rate integer
---@field channels integer
---@field frames integer
---@field bits integer
---@field float boolean
---@field private file file*
---@field private data_offset integer
---@field private block_align integer
local Reader = {}
Reader.__index = Reader

---Open a WAV file and read its header.
---@param path string
---@return WavReader? reader, string? error
function M.open(path)
  local file = io.open(path, "rb")
  if not file then
    return nil, "cannot open " .. path
  end
  local head = file:read(12)
  if not head or #head < 12 or head:sub(1, 4) ~= "RIFF" or head:sub(9, 12) ~= "WAVE" then
    file:close()
    return nil, "not a WAV file"
  end
  local format, channels, rate, block_align, bits
  local data_offset, data_size
  local pos = 12
  while true do
    file:seek("set", pos)
    local chunk = file:read(8)
    if not chunk or #chunk < 8 then
      break
    end
    local id, size = chunk:sub(1, 4), u32(chunk, 5)
    if id == "fmt " then
      local body = file:read(math.min(size, 40))
      if not body or #body < 16 then
        break
      end
      format, channels, rate = u16(body, 1), u16(body, 3), u32(body, 5)
      block_align, bits = u16(body, 13), u16(body, 15)
      if format == 0xFFFE and #body >= 26 then
        format = u16(body, 25) -- WAVE_FORMAT_EXTENSIBLE: the real tag starts the sub-format
      end
    elseif id == "data" then
      data_offset, data_size = pos + 8, size
      break
    end
    pos = pos + 8 + size + size % 2
  end
  if not format or not data_offset then
    file:close()
    return nil, "WAV file has no fmt or data chunk"
  end
  local is_float = format == 3
  local supported = (format == 1 and (bits == 8 or bits == 16 or bits == 24 or bits == 32))
    or (is_float and bits == 32)
  if not supported or channels < 1 or block_align < 1 then
    file:close()
    return nil, ("unsupported WAV format (tag %d, %d bit)"):format(format, bits)
  end
  local file_size = file:seek "end"
  local available = math.min(data_size, file_size - data_offset)
  local reader = setmetatable({
    path = path,
    sample_rate = rate,
    channels = channels,
    frames = floor(available / block_align),
    bits = bits,
    float = is_float,
    file = file,
    data_offset = data_offset,
    block_align = block_align,
  }, Reader)
  return reader
end

---Decode `count` frames starting at frame `first` (1-based) into the arrays
---`left` and `right` (created when nil). A mono file fills both with the same
---values. Returns the number of frames decoded.
---@param first integer
---@param count integer
---@param left number[]?
---@param right number[]?
---@return number[] left, number[] right, integer decoded
function Reader:read(first, count, left, right)
  left, right = left or {}, right or {}
  count = math.max(0, math.min(count, self.frames - first + 1))
  if count == 0 then
    return left, right, 0
  end
  local align = self.block_align
  self.file:seek("set", self.data_offset + (first - 1) * align)
  local s = self.file:read(count * align)
  count = floor(#s / align)
  local bytes = self.bits / 8
  local stereo = self.channels >= 2
  local second = bytes -- byte offset of the second channel inside a frame
  if self.float then
    for i = 1, count do
      local p = (i - 1) * align + 1
      for c = 1, stereo and 2 or 1 do
        local b1, b2, b3, b4 = byte(s, p, p + 3)
        local exponent = (b4 % 128) * 2 + floor(b3 / 128)
        local mantissa = (b3 % 128) * 65536 + b2 * 256 + b1
        local v
        if exponent == 0 then
          v = ldexp(mantissa, -149)
        elseif exponent == 255 then
          v = 0
        else
          v = ldexp(1 + mantissa / 8388608, exponent - 127)
        end
        if b4 >= 128 then
          v = -v
        end
        if c == 1 then
          left[i] = v
        else
          right[i] = v
        end
        p = p + second
      end
      if not stereo then
        right[i] = left[i]
      end
    end
  elseif bytes == 2 then
    for i = 1, count do
      local p = (i - 1) * align + 1
      local a, b = byte(s, p, p + 1)
      local v = a + b * 256
      if v >= 32768 then
        v = v - 65536
      end
      left[i] = v / 32768
      if stereo then
        a, b = byte(s, p + 2, p + 3)
        v = a + b * 256
        if v >= 32768 then
          v = v - 65536
        end
        right[i] = v / 32768
      else
        right[i] = left[i]
      end
    end
  else
    local scale = 2 ^ (self.bits - 1)
    local wrap = 2 ^ self.bits
    for i = 1, count do
      local p = (i - 1) * align + 1
      for c = 1, stereo and 2 or 1 do
        local v
        if bytes == 1 then
          v = byte(s, p) - 128 -- 8 bit WAV is unsigned
        elseif bytes == 3 then
          local b1, b2, b3 = byte(s, p, p + 2)
          v = b1 + b2 * 256 + b3 * 65536
          if v >= scale then
            v = v - wrap
          end
        else
          local b1, b2, b3, b4 = byte(s, p, p + 3)
          v = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
          if v >= scale then
            v = v - wrap
          end
        end
        v = v / scale
        if c == 1 then
          left[i] = v
        else
          right[i] = v
        end
        p = p + second
      end
      if not stereo then
        right[i] = left[i]
      end
    end
  end
  return left, right, count
end

function Reader:close()
  if self.file then
    self.file:close()
    self.file = nil
  end
end

---@param v integer
---@return string
local function le16(v)
  return char(v % 256, floor(v / 256) % 256)
end

---@param v integer
---@return string
local function le32(v)
  return char(v % 256, floor(v / 256) % 256, floor(v / 65536) % 256, floor(v / 16777216) % 256)
end

---@param v number
---@return string
local function float32(v)
  if v == 0 or v ~= v then
    return "\0\0\0\0"
  end
  local sign = 0
  if v < 0 then
    sign, v = 128, -v
  end
  local m, e = frexp(v) -- v = m * 2^e, 0.5 <= m < 1
  local exponent = e - 1 + 127
  if exponent <= 0 then
    return "\0\0\0\0"
  end
  local mantissa = floor((m * 2 - 1) * 8388608 + 0.5)
  if mantissa >= 8388608 then
    mantissa, exponent = 0, exponent + 1
  end
  return char(
    mantissa % 256,
    floor(mantissa / 256) % 256,
    floor(mantissa / 65536) % 128 + (exponent % 2) * 128,
    floor(exponent / 2) + sign
  )
end

---Write a WAV file. Used by the tests and by nothing in the tool.
---@param path string
---@param sample_rate integer
---@param left number[]
---@param right number[]? nil writes a mono file
---@param format "pcm16"|"float32"|nil Default: "pcm16"
function M.write(path, sample_rate, left, right, format)
  format = format or "pcm16"
  local channels = right and 2 or 1
  local bytes = format == "float32" and 4 or 2
  local parts = {}
  local function encode(v)
    if format == "float32" then
      return float32(v)
    end
    local i = floor(math.max(-1, math.min(1, v)) * 32767 + 0.5)
    if i < 0 then
      i = i + 65536
    end
    return le16(i)
  end
  for i = 1, #left do
    parts[#parts + 1] = encode(left[i])
    if right then
      parts[#parts + 1] = encode(right[i])
    end
  end
  local data = table.concat(parts)
  local file = assert(io.open(path, "wb"))
  file:write("RIFF", le32(36 + #data), "WAVE")
  file:write("fmt ", le32(16), le16(format == "float32" and 3 or 1), le16(channels))
  file:write(le32(sample_rate), le32(sample_rate * channels * bytes))
  file:write(le16(channels * bytes), le16(bytes * 8))
  file:write("data", le32(#data), data)
  file:close()
end

return M
