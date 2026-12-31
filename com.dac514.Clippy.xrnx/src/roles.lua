--[[
  Guesses what each track is: kick, bass, vocal and so on. Pure: no `renoise.*`.

  The guess uses the track name first, then the names of the instruments and
  samples that the track plays, then the measured spectrum. Each guess has a
  confidence. Below `M.ASK_BELOW` the dialog asks the user to confirm.
]]

local measure = require "src.dsp.measure"

local M = {}

M.ASK_BELOW = 0.6

---@class RoleGuess
---@field role string
---@field confidence number 0 to 1
---@field why string What the guess is based on, as a sentence.

-- Checked in this order: the first role with a matching word wins. A phrase
-- ("bass drum") is checked before single words.
---@type { role: string, phrases: string[]?, words: string[] }[]
local KEYWORDS = {
  {
    role = "kick",
    phrases = { "bass drum", "bassdrum" },
    words = { "kick", "kik", "kck", "bd", "kickdrum" },
  },
  { role = "snare", words = { "snare", "snr", "sd", "clap", "rim", "rimshot" } },
  {
    role = "hats",
    phrases = { "hi hat" },
    words = {
      "hat",
      "hats",
      "hh",
      "hihat",
      "hihats",
      "chh",
      "ohh",
      "cymbal",
      "cymbals",
      "ride",
      "crash",
    },
  },
  { role = "toms", words = { "tom", "toms" } },
  {
    role = "percussion",
    words = {
      "perc",
      "percussion",
      "conga",
      "congas",
      "bongo",
      "bongos",
      "shaker",
      "tamb",
      "tambourine",
      "clave",
      "cowbell",
    },
  },
  {
    role = "drums",
    words = { "drum", "drums", "kit", "drumkit", "break", "breakbeat", "beat", "beats" },
  },
  { role = "bass", words = { "bass", "sub", "reese", "bassline", "303" } },
  {
    role = "vocal",
    words = {
      "vox",
      "vocal",
      "vocals",
      "voice",
      "voices",
      "sing",
      "singer",
      "acapella",
      "choir",
      "rap",
    },
  },
  { role = "acoustic", phrases = { "ac gtr", "ac guitar" }, words = { "acoustic", "nylon" } },
  { role = "guitar", words = { "guitar", "guitars", "gtr", "guit" } },
  { role = "piano", words = { "piano", "keys", "rhodes", "epiano", "wurli", "organ" } },
  { role = "strings", words = { "strings", "string", "violin", "viola", "cello", "orchestra" } },
  { role = "horns", words = { "horn", "horns", "brass", "trumpet", "sax", "trombone", "tuba" } },
  { role = "pad", words = { "pad", "pads", "atmo", "atmos", "ambient", "drone" } },
  { role = "synth", words = { "synth", "lead", "arp", "pluck", "saw", "stab", "chord", "chords" } },
}

local REVERB_WORDS = { "reverb", "verb", "room", "hall", "plate", "rvb" }

local DRUM_ROLES =
  { kick = true, snare = true, hats = true, toms = true, percussion = true, drums = true }

---Lower-case words of a name. "HiHat_closed02" gives { "hi", "hat", "closed", "02" }
---and the joined form "hi hat closed 02".
---@param name string
---@return string[] words, string joined
local function words_of(name)
  local spaced = name:gsub("(%l)(%u)", "%1 %2"):lower()
  spaced = spaced:gsub("(%a)(%d)", "%1 %2"):gsub("(%d)(%a)", "%1 %2")
  local words = {}
  for word in spaced:gmatch "%w+" do
    words[#words + 1] = word
  end
  return words, table.concat(words, " ")
end

---@param list string[]
---@param value string
---@return boolean
local function contains(list, value)
  for _, item in ipairs(list) do
    if item == value then
      return true
    end
  end
  return false
end

---The role that a name points to, or nil.
---@param name string?
---@return string? role, string? word the word that matched
function M.from_name(name)
  if not name or name == "" then
    return nil
  end
  local words, joined = words_of(name)
  local padded = " " .. joined .. " "
  for _, entry in ipairs(KEYWORDS) do
    for _, phrase in ipairs(entry.phrases or {}) do
      if padded:find(" " .. phrase .. " ", 1, true) then
        return entry.role, phrase
      end
    end
  end
  -- "303" is a number, so numbers are matched too.
  for _, entry in ipairs(KEYWORDS) do
    for _, word in ipairs(words) do
      if contains(entry.words, word) then
        return entry.role, word
      end
    end
  end
  -- Words that are glued together, such as "kickdrum2" or "mysnare".
  for _, entry in ipairs(KEYWORDS) do
    for _, word in ipairs(words) do
      for _, key in ipairs(entry.words) do
        if #key >= 4 and #word > #key and word:find(key, 1, true) then
          return entry.role, key
        end
      end
    end
  end
  return nil
end

---@param name string
---@return boolean
local function is_reverb_name(name)
  for _, word in ipairs((words_of(name))) do
    if contains(REVERB_WORDS, word) then
      return true
    end
  end
  return false
end

---@param m Measurement
---@return RoleGuess
local function from_spectrum(m)
  local low = measure.level(m, 20, 150)
  local centroid = measure.centroid(m)
  if low >= m.total_db - 3 then
    if m.crest_db >= 14 then
      return {
        role = "kick",
        confidence = 0.4,
        why = "Most of its energy is below 150 Hz, in short hits.",
      }
    end
    return {
      role = "bass",
      confidence = 0.4,
      why = "Most of its energy is below 150 Hz, and it sustains.",
    }
  end
  if centroid >= 5000 then
    return { role = "hats", confidence = 0.4, why = "Nearly all of its energy is above 5 kHz." }
  end
  return { role = "other", confidence = 0.2, why = "No name gives a hint." }
end

---Guess the role of every track.
---@param info SongInfo
---@param measurements table<integer, Measurement>?
---@return table<integer, RoleGuess>
function M.guess_all(info, measurements)
  local guesses = {}
  -- Sequencer tracks first, because a group is judged by its members.
  for _, track in ipairs(info.tracks) do
    if track.type == "sequencer" then
      local role, word = M.from_name(track.name)
      local guess
      if role then
        guess =
          { role = role, confidence = 0.9, why = ('The track name contains "%s".'):format(word) }
      end
      if not guess then
        for _, name in ipairs(track.instruments or {}) do
          role, word = M.from_name(name)
          if role then
            guess = {
              role = role,
              confidence = 0.75,
              why = ('The instrument "%s" contains "%s".'):format(name, word),
            }
            break
          end
        end
      end
      if not guess then
        for _, name in ipairs(track.samples or {}) do
          role, word = M.from_name(name)
          if role then
            guess = {
              role = role,
              confidence = 0.6,
              why = ('The sample "%s" contains "%s".'):format(name, word),
            }
            break
          end
        end
      end
      if not guess then
        local m = measurements and measurements[track.index]
        if m and not m.silent then
          guess = from_spectrum(m)
        else
          guess = { role = "other", confidence = 0.2, why = "No name gives a hint." }
        end
      end
      guesses[track.index] = guess
    end
  end
  for _, track in ipairs(info.tracks) do
    if track.type == "master" then
      guesses[track.index] = { role = "master", confidence = 1, why = "This is the master track." }
    elseif track.type == "send" then
      if track.has_reverb or is_reverb_name(track.name) then
        guesses[track.index] =
          { role = "reverb", confidence = 0.9, why = "This send track holds a reverb." }
      else
        guesses[track.index] = { role = "send", confidence = 0.9, why = "This is a send track." }
      end
    elseif track.type == "group" then
      local role, word = M.from_name(track.name)
      if role and DRUM_ROLES[role] then
        guesses[track.index] =
          { role = "drums", confidence = 0.9, why = ('The group name contains "%s".'):format(word) }
      else
        local members, drums = 0, 0
        for _, other in ipairs(info.tracks) do
          if other.parent == track.index and guesses[other.index] then
            members = members + 1
            -- A weak guess does not count: it would turn a group of unnamed
            -- tracks into a drum group, and drum rules cut narrow peaks.
            local guess = guesses[other.index]
            if DRUM_ROLES[guess.role] and guess.confidence >= M.ASK_BELOW then
              drums = drums + 1
            end
          end
        end
        if members > 0 and drums == members then
          guesses[track.index] =
            { role = "drums", confidence = 0.8, why = "All of its members are drums." }
        else
          guesses[track.index] = { role = "bus", confidence = 0.9, why = "This is a group track." }
        end
      end
    end
  end
  return guesses
end

---The tracks whose role is a weak guess that the user has not settled. They get
---the general rules. A track that Clippy did not hear is left out, because its
---role does not matter yet. What Clippy says and what the plan marks both come from
---here, so the two always agree.
---@param info SongInfo
---@param guesses table<integer, RoleGuess>
---@param chosen table<integer, string> Roles that the user set.
---@param measurements table<integer, Measurement>?
---@return { track: integer, name: string, guess: string? }[] unsure In song order. `guess` is nil when nothing gives a hint.
function M.unsure(info, guesses, chosen, measurements)
  local out = {}
  for _, track in ipairs(info.tracks) do
    local guess = guesses[track.index]
    local m = (measurements or {})[track.index]
    local heard = m ~= nil and not m.silent
    if heard and guess and chosen[track.index] == nil and guess.confidence < M.ASK_BELOW then
      out[#out + 1] = {
        track = track.index,
        name = track.name,
        guess = guess.role ~= "other" and guess.role or nil,
      }
    end
  end
  return out
end

---@param role string
---@return boolean
function M.is_drum(role)
  return DRUM_ROLES[role] == true
end

return M
