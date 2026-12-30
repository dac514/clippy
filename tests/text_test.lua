--[[
  Tests for the text helpers: cuts never split a UTF-8 character.
]]

local t = require "tests.helper"
local text = require "src.text"

t.eq(text.cut("Kick", 10), "Kick", "cut: a short text stays")
t.eq(text.cut("Kick drum", 4), "Kick", "cut: plain letters are cut at the byte")
t.eq(text.cut("Kick", 0), "", "cut: nothing is left at zero")
t.eq(text.cut("Kick", -3), "", "cut: a negative length gives an empty text")

-- "ö" and "ß" take two bytes each, "•" takes three.
local name = "Böse Größe"
t.eq(text.cut(name, 1), "B", "cut: before a two-byte character")
t.eq(text.cut(name, 2), "B", "cut: not in the middle of a two-byte character")
t.eq(text.cut(name, 3), "Bö", "cut: after it")
t.eq(text.cut("•KICK•", 1), "", "cut: not after the first byte of three")
t.eq(text.cut("•KICK•", 2), "", "cut: not after the second byte of three")
t.eq(text.cut("•KICK•", 3), "•", "cut: after the whole character")
t.eq(text.cut("støy", 3), "st", "cut: a two-byte character at the cut goes as a whole")

for n = 0, #name do
  local part = text.cut(name, n)
  local following = name:byte(#part + 1)
  t.check(
    following == nil or following < 128 or following >= 192,
    ("cut: at %d bytes the next byte starts a character"):format(n)
  )
  t.check(#part <= n, ("cut: at %d bytes the result is not longer"):format(n))
end

t.eq(text.fit("Kick", 10), "Kick", "fit: a short text stays")
t.eq(text.fit("A very long track name", 10), "A very ...", "fit: a long text ends in dots")
t.eq(#text.fit("A very long track name", 10), 10, "fit: and has the wanted length")
t.eq(text.fit("Größe und Höhe", 7), "Grö...", "fit: the cut does not split a character")

t.done()
