--[[
  Small helpers for texts in the dialog. Pure: no `renoise.*`.

  Track and device names come from the song and can hold any UTF-8 text. A
  text that is cut in the middle of a character is not valid any more, so
  every cut goes through `M.cut`.
]]

local M = {}

---The first `n` bytes of a text, or fewer: a UTF-8 character is never split.
---@param text string
---@param n integer
---@return string
function M.cut(text, n)
  if n >= #text then
    return text
  end
  n = math.max(0, n)
  -- A byte from 128 to 191 continues a character that started before it.
  while n > 0 do
    local byte = text:byte(n + 1)
    if byte < 128 or byte >= 192 then
      break
    end
    n = n - 1
  end
  return text:sub(1, n)
end

---Shorten a text to at most `max` bytes. A text that was cut ends in "...".
---@param text string
---@param max integer At least 4.
---@return string
function M.fit(text, max)
  if #text <= max then
    return text
  end
  return M.cut(text, max - 3) .. "..."
end

return M
