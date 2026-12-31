--[[
  A small JSON reader and writer for the notes that Clippy keeps in the song
  file. Pure: no `renoise.*`.

  A song file can come from anyone. So the notes are read as plain data, with
  this parser, and never as Lua code. The parser fails on anything that is not
  JSON, and on data that is nested too deep.
]]

local M = {}

local MAX_DEPTH = 32

---@param text string
---@return string
local function quote(text)
  text = text:gsub('[%c"\\\127]', function(char)
    return ("\\u%04x"):format(char:byte())
  end)
  return '"' .. text .. '"'
end

---Write plain data as JSON. A table is written as a list when its keys are 1
---to n, and as an object otherwise. An empty table is an empty object.
---@param value any
---@return string
function M.encode(value)
  local kind = type(value)
  if kind == "table" then
    local parts = {}
    if #value > 0 then
      for i = 1, #value do
        parts[i] = M.encode(value[i])
      end
      return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for key in pairs(value) do
      if type(key) ~= "string" then
        error("only text keys can be written, not " .. tostring(key))
      end
      keys[#keys + 1] = key
    end
    table.sort(keys)
    for i, key in ipairs(keys) do
      parts[i] = quote(key) .. ":" .. M.encode(value[key])
    end
    return "{" .. table.concat(parts, ",") .. "}"
  elseif kind == "string" then
    return quote(value)
  elseif kind == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      error "a number that JSON does not have"
    end
    return ("%.9g"):format(value)
  elseif kind == "boolean" then
    return tostring(value)
  end
  error("cannot write a " .. kind)
end

local ESCAPES = {
  ['"'] = '"',
  ["\\"] = "\\",
  ["/"] = "/",
  b = "\b",
  f = "\f",
  n = "\n",
  r = "\r",
  t = "\t",
}

---@param code integer
---@return string utf8
local function utf8(code)
  if code < 128 then
    return string.char(code)
  elseif code < 2048 then
    return string.char(192 + math.floor(code / 64), 128 + code % 64)
  end
  return string.char(
    224 + math.floor(code / 4096),
    128 + math.floor(code / 64) % 64,
    128 + code % 64
  )
end

---Read JSON. `null` is not supported, because the notes never hold it.
---@param text string
---@return any value nil when the text is not valid.
---@return string? problem
function M.decode(text)
  local at = 1
  local value ---@type fun(depth: integer): any

  local function skip()
    at = text:find("[^ \t\r\n]", at) or #text + 1
  end
  ---@param char string
  local function expect(char)
    skip()
    if text:sub(at, at) ~= char then
      error(("expected %s at %d"):format(char, at), 0)
    end
    at = at + 1
  end
  ---@return string
  local function read_text()
    expect '"'
    local parts = {}
    while true do
      local stop = text:find('["\\%c]', at)
      if not stop then
        error("a text does not end", 0)
      end
      parts[#parts + 1] = text:sub(at, stop - 1)
      local char = text:sub(stop, stop)
      if char == '"' then
        at = stop + 1
        return table.concat(parts)
      elseif char ~= "\\" then
        error("a control character in a text", 0)
      end
      local escape = text:sub(stop + 1, stop + 1)
      if escape == "u" then
        local digits = text:match("^%x%x%x%x", stop + 2)
        if not digits then
          error("a bad escape", 0)
        end
        parts[#parts + 1] = utf8(tonumber(digits, 16) --[[@as integer]])
        at = stop + 6
      elseif ESCAPES[escape] then
        parts[#parts + 1] = ESCAPES[escape]
        at = stop + 2
      else
        error("a bad escape", 0)
      end
    end
  end

  ---@param close string
  ---@param item fun()
  local function items(close, item)
    skip()
    if text:sub(at, at) == close then
      at = at + 1
      return
    end
    while true do
      item()
      skip()
      local char = text:sub(at, at)
      at = at + 1
      if char == close then
        return
      elseif char ~= "," then
        error(("expected , or %s at %d"):format(close, at - 1), 0)
      end
    end
  end

  function value(depth)
    if depth > MAX_DEPTH then
      error("nested too deep", 0)
    end
    skip()
    local char = text:sub(at, at)
    if char == "{" then
      at = at + 1
      local out = {}
      items("}", function()
        local key = read_text()
        expect ":"
        out[key] = value(depth + 1)
      end)
      return out
    elseif char == "[" then
      at = at + 1
      local out = {}
      items("]", function()
        out[#out + 1] = value(depth + 1)
      end)
      return out
    elseif char == '"' then
      skip()
      return read_text()
    end
    local word = text:match("^%a+", at)
    if word == "true" or word == "false" then
      at = at + #word
      return word == "true"
    end
    local digits = text:match("^%-?%d+%.?%d*[eE]?[%+%-]?%d*", at)
    local number = digits and tonumber(digits)
    if not number then
      error(("nothing to read at %d"):format(at), 0)
    end
    at = at + #digits
    return number
  end

  local ok, result = pcall(function()
    local out = value(1)
    skip()
    if at <= #text then
      error("text after the end", 0)
    end
    return out
  end)
  if not ok then
    return nil, tostring(result)
  end
  return result, nil
end

return M
