--[[
  The "Music production tips" gist as data. Pure: no `renoise.*`.
  Source: https://gist.github.com/dac514/b8edec8dc61ffec787586380ef5074dc

  Every rule names the gist section it comes from. A rule is one of:

  * a **fault**: something a measurement can prove (`detect` says how). Fault
    moves are on by default when the measurement confirms them.
  * a **wish**: a taste move. Wish moves are switches that are off by default.

  The numbers are the gist's starting points. Where the gist gives a range,
  `range` holds it and the planner picks the frequency from the measurement.
  Where the gist gives no number (for example "slow attack"), the value here is
  this tool's reading of it, and the comment says so.
]]

local M = {}

M.source = "https://gist.github.com/dac514/b8edec8dc61ffec787586380ef5074dc"

---@alias RuleShape "bell"|"highpass"|"low_shelf"|"high_shelf"|"compressor"|"reverb"|"mono"
---@alias RuleDetect "excess"|"peak"|"low"|"stereo"

---@class Rule
---@field id string
---@field label string
---@field kind "fault"|"wish"
---@field shape RuleShape
---@field text string The gist's advice.
---@field section string? Gist section. Defaults to the role's section.
---@field freq number? Default frequency in Hz.
---@field range number[]? {lo, hi}: the measurement picks the frequency inside.
---@field gain number? dB at "By the book". Negative is a cut.
---@field q number?
---@field detect RuleDetect? How a measurement proves a fault.
---@field threshold number? dB; the meaning depends on `detect`.
---@field book boolean? A filter that is safe to apply without a measurement.
---@field ratio number? Compressor ratio.
---@field attack_ms number?
---@field release_ms number?
---@field room number? Reverb room size, 0 to 1.
---@field wet_db number? Reverb level.

---@class RoleRules
---@field label string Name shown in the dialog.
---@field section string Gist section.
---@field rules Rule[]

---@param id string
---@param label string
---@param freq number
---@param gain number
---@param q number
---@param text string
---@param extra table?
---@return Rule
local function wish(id, label, freq, gain, q, text, extra)
  local rule = {
    id = id,
    label = label,
    kind = "wish",
    shape = "bell",
    freq = freq,
    gain = gain,
    q = q,
    text = text,
  }
  for key, value in pairs(extra or {}) do
    rule[key] = value
  end
  return rule
end

---@param range number[]
---@param freq number
---@param text string
---@return Rule
local function mud(range, freq, text)
  return {
    id = "mud",
    label = "Mud",
    kind = "fault",
    shape = "bell",
    detect = "excess",
    threshold = 3,
    range = range,
    freq = freq,
    gain = -3,
    q = 1.4,
    text = text,
  }
end

-- The gist gives ratios, "slow attack" and "medium release". 30 ms and 150 ms
-- are this tool's reading of those words.
---@param ratio number
---@param text string
---@return Rule
local function compress(ratio, text)
  return {
    id = "compress",
    label = "Compress",
    kind = "wish",
    shape = "compressor",
    ratio = ratio,
    attack_ms = 30,
    release_ms = 150,
    text = text,
    section = "Drum compression and reverb",
  }
end

---@param label string
---@param room_size number
---@param wet_db number
---@param text string
---@return Rule
local function room(label, room_size, wet_db, text)
  return {
    id = "room",
    label = label,
    kind = "wish",
    shape = "reverb",
    room = room_size,
    wet_db = wet_db,
    text = text,
    section = "Drum compression and reverb",
  }
end

local MUD_AREA = "The muddiness area is 250 to 800 Hz. Cut around 300 Hz."

---Rules that fit any track. Complaints use them, and some roles include them.
---@type table<string, Rule>
M.generic = {
  mud = mud({ 250, 500 }, 300, MUD_AREA),
  boxy = {
    id = "boxy",
    label = "Boxiness",
    kind = "fault",
    shape = "bell",
    detect = "excess",
    threshold = 3,
    range = { 150, 400 },
    freq = 250,
    gain = -3,
    q = 1.4,
    text = "Boxiness is in 150 to 400 Hz.",
    section = "Fixing common problems",
  },
  standout = wish(
    "standout",
    "Stand out",
    2000,
    2,
    1.0,
    "1 to 3 kHz is the range most often used to make an instrument stand out in a mix.",
    { range = { 1000, 3000 }, section = "Frequency ranges" }
  ),
  duller = wish("duller", "Less bright", 5500, -3, 1.4, "Cut 5 to 6 kHz to dull a part.", {
    range = { 5000, 6000 },
    section = "Fixing common problems",
  }),
  bass_room = wish(
    "bass_room",
    "Room for the bass",
    600,
    -2,
    1.0,
    "Cut 400 to 800 Hz on some of the other instruments to make the bass clearer.",
    { range = { 400, 800 }, section = "Tips for the whole mix" }
  ),
  vocal_room = wish(
    "vocal_room",
    "Room for the vocal",
    2500,
    -2.5,
    1.0,
    "Cut somewhere in 1 to 5 kHz to bring the vocal to the front.",
    { range = { 1000, 5000 }, section = "Tips for the whole mix" }
  ),
}

---@type table<string, RoleRules>
M.roles = {
  kick = {
    label = "Kick",
    section = "Kick drum",
    rules = {
      mud(
        { 200, 500 },
        300,
        "Cut a little at 300 Hz. If it is still muddy, cut somewhere in 100 to 500 Hz."
      ),
      wish("fuller", "Fuller", 60, 3, 1.4, "Boost 60 Hz with a Q of 1.4.", { range = { 40, 80 } }),
      wish("thump", "Thump", 250, -3, 4, "A notch at 250 Hz can add thump."),
      wish("knock", "Knock", 1000, 2, 1.4, "A boost at 1 kHz adds knock."),
      wish(
        "attack",
        "More attack",
        5000,
        3,
        2.8,
        "Boost 5 kHz with a Q of 2.8, or boost in 3 to 5 kHz for slap.",
        { range = { 3000, 6000 } }
      ),
      compress(4, "Ratio 4:1 to 6:1, slow attack, medium release."),
    },
  },
  snare = {
    label = "Snare",
    section = "Snare",
    rules = {
      {
        id = "rumble",
        label = "Rumble",
        kind = "fault",
        shape = "highpass",
        detect = "low",
        threshold = -35,
        freq = 80,
        book = true,
        text = "Rumble: cut at 80 Hz.",
      },
      {
        id = "sharp",
        label = "Sharp peak",
        kind = "fault",
        shape = "bell",
        detect = "peak",
        threshold = 8,
        range = { 800, 1250 },
        freq = 1000,
        gain = -3,
        q = 4,
        text = "Sharp peak: cut at 1 kHz.",
      },
      wish(
        "fuller",
        "Fuller",
        100,
        3,
        1.0,
        "Boost 100 Hz with a Q of 1.0.",
        { range = { 100, 250 } }
      ),
      wish(
        "wood",
        "Wood",
        225,
        2,
        1.4,
        "Boost 200 to 250 Hz with a Q of 1.4.",
        { range = { 200, 250 } }
      ),
      wish("attack", "More attack", 3000, 3, 1.4, "Boost 3 kHz with a Q of 1.4."),
      wish("snap", "Snap", 7000, 2, 2.8, "Boost 7 kHz with a Q of 2.8 for sharpness."),
      compress(4, "Ratio 4:1, slow attack, medium release."),
      room("Tight room", 0.15, -18, "Tight room reverb. Keep it very short."),
    },
  },
  hats = {
    label = "Hi-hats",
    section = "Hi-hats and cymbals",
    rules = {
      {
        id = "definition",
        label = "Definition",
        kind = "fault",
        shape = "highpass",
        detect = "low",
        threshold = -35,
        freq = 600,
        book = true,
        text = "Remove everything below 600 Hz with a high-pass filter.",
      },
      {
        id = "clang",
        label = "Jangle and clang",
        kind = "fault",
        shape = "bell",
        detect = "peak",
        threshold = 8,
        range = { 1000, 4000 },
        freq = 1000,
        gain = -3,
        q = 2,
        text = "Cut at 1 kHz, or cut across 1 to 4 kHz.",
      },
      wish("thinner", "Thinner", 300, -3, 1.4, "Cut in 200 to 400 Hz.", { range = { 200, 400 } }),
      wish("brighter", "Brighter", 10000, 3, 1.0, "Boost 10 kHz with a Q of 1.0."),
      wish("sparkle", "Sparkle", 5000, 2, 1.0, "Boost above 5 kHz for sharp sparkle.", {
        shape = "high_shelf",
      }),
      compress(8, "Often none. For a high-energy feel, use a high ratio."),
      room("Loose room", 0.35, -15, "Looser than the kick and snare. Let the hats ring a little."),
    },
  },
  toms = {
    label = "Toms",
    section = "Toms",
    rules = {
      wish(
        "fuller",
        "Fuller",
        180,
        3,
        1.4,
        "Fullness is at 120 to 240 Hz.",
        { range = { 80, 240 } }
      ),
      wish(
        "warmth",
        "Warmth",
        600,
        2,
        1.0,
        "Boost in 400 to 800 Hz to add warmth.",
        { range = { 400, 800 } }
      ),
      wish("attack", "More attack", 5000, 3, 1.4, "Attack is at 5 kHz."),
    },
  },
  percussion = {
    label = "Percussion",
    section = "Congas, bongos and other percussion",
    rules = {
      wish("thinner", "Thinner", 300, -3, 1.4, "Cut in 200 to 400 Hz to thin higher percussion.", {
        range = { 200, 400 },
      }),
      wish("slap", "Slap", 5000, 3, 1.4, "Slap on congas and bongos is at 5 kHz."),
      wish("sharp", "Sharpness", 7000, 2, 2.8, "Sharpness is at 7 kHz. Use a Q of 2.8."),
      wish(
        "crisp",
        "Crisp",
        10000,
        2,
        1.0,
        "Boost in 6 to 16 kHz to make percussion crisp.",
        { range = { 6000, 16000 } }
      ),
    },
  },
  bass = {
    label = "Bass",
    section = "Bass",
    rules = {
      mud({ 200, 500 }, 300, "Cut around 300 Hz."),
      {
        id = "centre",
        label = "Centre the bass",
        kind = "fault",
        shape = "mono",
        detect = "stereo",
        threshold = 0.7,
        text = "Keep the bass fairly centred.",
        section = "Tips for the whole mix",
      },
      wish("body", "Body", 60, 3, 1.4, "Boost around 60 Hz.", { range = { 50, 100 } }),
      wish("attack", "More attack", 850, 2, 1.4, "Attack is at 700 Hz to 1 kHz.", {
        range = { 700, 1000 },
      }),
      wish(
        "cutting",
        "More cutting",
        2500,
        2,
        1.0,
        "Boost in 1 to 5 kHz.",
        { range = { 1000, 5000 } }
      ),
      wish(
        "plucked",
        "More plucked",
        4500,
        2,
        1.4,
        "Boost in 3 to 6 kHz.",
        { range = { 3000, 6000 } }
      ),
      wish("presence", "Presence", 6000, 2, 1.4, "Boost around 6 kHz."),
      compress(4, "Compress the bass."),
    },
  },
  vocal = {
    label = "Vocal",
    section = "Vocals",
    rules = {
      {
        id = "cleanup",
        label = "Clean up",
        kind = "fault",
        shape = "highpass",
        detect = "low",
        threshold = -45,
        freq = 60,
        book = true,
        text = "Remove everything below 60 Hz with a high-pass filter.",
      },
      {
        id = "boom",
        label = "Boominess",
        kind = "fault",
        shape = "bell",
        detect = "excess",
        threshold = 4,
        range = { 180, 260 },
        freq = 220,
        gain = -3,
        q = 2,
        text = "Boominess is at 200 to 240 Hz.",
      },
      mud({ 250, 500 }, 300, MUD_AREA),
      {
        id = "harsh",
        label = "Harshness",
        kind = "fault",
        shape = "bell",
        detect = "peak",
        threshold = 8,
        range = { 2500, 4000 },
        freq = 3000,
        gain = -3,
        q = 4,
        text = "Cut in a narrow band somewhere in 2.5 to 4 kHz.",
      },
      wish("fuller", "Fuller", 120, 2, 1.4, "Fullness is at 120 Hz."),
      wish("warmth", "Warmth", 300, 2, 1.4, "Boost 200 to 400 Hz for warmth.", {
        range = { 200, 400 },
      }),
      wish(
        "thicker",
        "Thicker",
        900,
        2,
        1.4,
        "Boost 800 Hz to 1 kHz to thicken the vocal.",
        { range = { 800, 1000 } }
      ),
      wish("smoother", "Smoother", 1500, -2, 4, "Cut in a narrow band in 1 to 2 kHz.", {
        range = { 1000, 2000 },
      }),
      wish("clarity", "Clarity", 6000, 1.5, 1.4, "Add a very small boost around 6 kHz."),
      wish("open", "Open", 6000, 2, 1.0, "Add a gentle shelf boost above 6 kHz.", {
        shape = "high_shelf",
      }),
      wish("air", "Air", 12000, 2, 1.0, "10 to 16 kHz makes vocals more airy.", {
        range = { 10000, 16000 },
      }),
      wish(
        "sibilance",
        "Less sibilant",
        6000,
        -3,
        4,
        "De-ess at 5 to 7 kHz. Renoise has no de-esser, so this is a fixed cut.",
        { range = { 5000, 7000 } }
      ),
    },
  },
  guitar = {
    label = "Electric guitar",
    section = "Electric guitar",
    rules = {
      mud({ 250, 500 }, 300, MUD_AREA),
      wish(
        "body",
        "Body",
        175,
        2,
        1.4,
        "Boost a little in 100 to 250 Hz.",
        { range = { 100, 250 } }
      ),
      wish("thicker", "Thicker", 600, 2, 1.0, "Boost in 400 to 800 Hz.", { range = { 400, 800 } }),
      wish("edge", "Edge", 3000, 2, 1.4, "Boost around 3 kHz to add edge."),
      wish("presence", "Presence", 6000, 2, 1.4, "Boost around 6 kHz."),
      wish("brighter", "Brighter", 10000, 2, 1.0, "Boost around 10 kHz."),
    },
  },
  acoustic = {
    label = "Acoustic guitar",
    section = "Acoustic guitar",
    rules = {
      mud({ 100, 300 }, 200, "Cut between 100 and 300 Hz."),
      {
        id = "harsh",
        label = "Harshness",
        kind = "fault",
        shape = "bell",
        detect = "peak",
        threshold = 8,
        range = { 1600, 2500 },
        freq = 2000,
        gain = -3,
        q = 4,
        text = "Harshness is at 2 kHz.",
      },
      wish(
        "higher",
        "Push the image higher",
        2000,
        -1.5,
        1.0,
        "Cut a small amount around 1 to 3 kHz.",
        {
          range = { 1000, 3000 },
        }
      ),
      wish("presence", "Presence", 5000, 1.5, 1.4, "Boost a small amount around 5 kHz."),
      wish(
        "definition",
        "Definition",
        8000,
        2,
        1.4,
        "Boost in 6 to 10 kHz.",
        { range = { 6000, 10000 } }
      ),
      wish("sparkle", "Sparkle", 10000, 2, 1.0, "Add a gentle boost at 10 kHz with a bell."),
    },
  },
  piano = {
    label = "Piano",
    section = "Piano",
    rules = {
      mud({ 250, 1000 }, 300, "Cut around 300 Hz."),
      wish(
        "aggressive",
        "More aggressive",
        2000,
        2,
        1.0,
        "Boost in 1 to 3 kHz.",
        { range = { 1000, 3000 } }
      ),
      wish("clarity", "Clarity", 6000, 1.5, 1.4, "Add a very small boost around 6 kHz."),
    },
  },
  strings = {
    label = "Strings",
    section = "Strings",
    rules = {
      mud({ 250, 500 }, 300, MUD_AREA),
      {
        id = "scratchy",
        label = "Scratchiness",
        kind = "fault",
        shape = "bell",
        detect = "peak",
        threshold = 8,
        range = { 7500, 10000 },
        freq = 8500,
        gain = -3,
        q = 4,
        text = "Scratchiness is at 7.5 to 10 kHz.",
      },
      wish("edge", "Edge", 8000, 2, 1.4, "Boost in 6 to 10 kHz to add edge.", {
        range = { 6000, 10000 },
      }),
    },
  },
  horns = {
    label = "Horns",
    section = "Horns",
    rules = {
      {
        id = "shrill",
        label = "Shrillness",
        kind = "fault",
        shape = "bell",
        detect = "peak",
        threshold = 8,
        range = { 5000, 7500 },
        freq = 6000,
        gain = -3,
        q = 2,
        text = "Shrillness is at 5 to 7.5 kHz.",
      },
      wish(
        "fuller",
        "Fuller",
        180,
        2,
        1.4,
        "Fullness is at 120 to 240 Hz.",
        { range = { 120, 240 } }
      ),
    },
  },
  synth = {
    label = "Synth",
    section = "Synths and pads",
    rules = {
      mud({ 250, 500 }, 300, MUD_AREA),
      wish("edge", "Edge", 8000, 2, 1.4, "Boost in 6 to 10 kHz to add edge.", {
        range = { 6000, 10000 },
      }),
    },
  },
  pad = {
    label = "Pad",
    section = "Synths and pads",
    rules = {
      mud({ 250, 500 }, 300, MUD_AREA),
      wish(
        "sparkle",
        "Sparkle",
        12000,
        2,
        1.0,
        "Boost in 10 to 16 kHz, but only if those frequencies are in the sound.",
        { range = { 10000, 16000 } }
      ),
    },
  },
  drums = {
    label = "Drums",
    section = "Tips for the whole mix",
    rules = {
      mud({ 250, 500 }, 300, MUD_AREA),
      compress(4, "Ratio 4:1, slow attack, medium release."),
    },
  },
  other = {
    label = "Other",
    section = "Frequency ranges",
    rules = {
      mud({ 250, 500 }, 300, MUD_AREA),
    },
  },
  bus = {
    label = "Group",
    section = "Tips for the whole mix",
    rules = {
      mud({ 250, 500 }, 300, MUD_AREA),
    },
  },
  reverb = {
    label = "Reverb send",
    section = "Drum compression and reverb",
    rules = {
      {
        id = "lowcut",
        label = "Low cut",
        kind = "fault",
        shape = "highpass",
        detect = "low",
        threshold = -35,
        freq = 200,
        book = true,
        text = "Reverb on low frequencies makes a mix muddy.",
      },
    },
  },
  send = {
    label = "Send",
    section = "Tips for the whole mix",
    rules = {},
  },
  master = {
    label = "Master",
    section = "Tips for the whole mix",
    rules = {
      {
        id = "sub",
        label = "Below 20 Hz",
        kind = "fault",
        shape = "highpass",
        detect = "low",
        threshold = -50,
        freq = 20,
        book = true,
        text = "Remove everything below 20 Hz. It cannot be heard and it lowers the level of the track.",
      },
      {
        id = "tiring",
        label = "Tiring",
        kind = "fault",
        shape = "bell",
        detect = "excess",
        threshold = 3,
        range = { 4000, 5000 },
        freq = 4500,
        gain = -2,
        q = 4,
        text = "4.5 kHz is very tiring to listen to. Add a slight notch here.",
        section = "Frequency ranges",
      },
      wish("smoother", "Smoother", 9000, -2, 1.0, "A cut in 9 to 15 kHz smooths harshness.", {
        shape = "high_shelf",
        section = "Frequency ranges",
      }),
      wish(
        "brighter",
        "Brighter",
        9000,
        2,
        1.0,
        "A boost in 9 to 15 kHz adds sparkle and shimmer.",
        {
          shape = "high_shelf",
          range = { 9000, 15000 },
          section = "Frequency ranges",
        }
      ),
    },
  },
}

---Role ids in the order the dialog lists them.
M.role_order = {
  "kick",
  "snare",
  "hats",
  "toms",
  "percussion",
  "drums",
  "bass",
  "vocal",
  "guitar",
  "acoustic",
  "piano",
  "strings",
  "horns",
  "synth",
  "pad",
  "other",
  "bus",
  "reverb",
  "send",
  "master",
}

---@class Problem
---@field id string
---@field label string
---@field scope "mix"|"track" A track problem needs a selected track.
---@field text string The gist's advice.
---@field remedies table<string, string[]>? role -> rule ids to switch on
---@field generic string[]? ids of generic rules to switch on
---@field generic_except table<string, boolean>? roles that the generic rules skip
---@field special "fewer_low_boosts"|"no_hiss_boosts"|nil

---The "Fixing common problems" table.
---@type Problem[]
M.problems = {
  {
    id = "muddy",
    label = "Muddy",
    scope = "mix",
    text = "Cut around 300 Hz on kick, bass, hi-hats and piano.",
    remedies = {
      kick = { "mud" },
      bass = { "mud" },
      piano = { "mud" },
      hats = { "definition" },
      vocal = { "mud" },
      guitar = { "mud" },
      acoustic = { "mud" },
      strings = { "mud" },
      synth = { "mud" },
      pad = { "mud" },
      drums = { "mud" },
      other = { "mud" },
    },
  },
  {
    id = "boxy",
    label = "Boxy",
    scope = "mix",
    text = "Boxiness is in 150 to 400 Hz.",
    generic = { "boxy" },
    generic_except = { kick = true, bass = true, master = true, send = true, reverb = true },
  },
  {
    id = "boomy",
    label = "Boomy",
    scope = "mix",
    text = "Boominess is at 200 to 240 Hz on vocals and 120 to 200 Hz on acoustic guitar.",
    remedies = { vocal = { "boom" }, acoustic = { "mud" } },
  },
  {
    id = "rumble",
    label = "Rumble",
    scope = "mix",
    text = "Remove everything below 20 Hz. High-pass vocals at 50 to 60 Hz. Cut a snare at 80 Hz.",
    remedies = { master = { "sub" }, vocal = { "cleanup" }, snare = { "rumble" } },
  },
  {
    id = "bass_weak",
    label = "Bass gets weaker",
    scope = "mix",
    text = "Too many tracks have a bass boost and they cancel each other. Remove some of the boosts.",
    special = "fewer_low_boosts",
  },
  {
    id = "bass_unclear",
    label = "Bass unclear",
    scope = "mix",
    text = "Cut 400 to 800 Hz on some of the other instruments.",
    generic = { "bass_room" },
    generic_except = {
      kick = true,
      bass = true,
      hats = true,
      master = true,
      send = true,
      reverb = true,
      bus = true,
      drums = true,
    },
  },
  {
    id = "thin",
    label = "Thin",
    scope = "mix",
    text = "Boost the body of each instrument: kick 60 to 80 Hz, snare 100 to 250 Hz, bass 60 Hz.",
    remedies = {
      kick = { "fuller" },
      snare = { "fuller" },
      bass = { "body" },
      vocal = { "fuller" },
      guitar = { "body" },
      toms = { "fuller" },
      horns = { "fuller" },
    },
  },
  {
    id = "no_punch",
    label = "No punch",
    scope = "mix",
    text = "On a kick, try a notch at 250 Hz for thump or a boost at 1 kHz for knock.",
    remedies = { kick = { "thump", "knock" } },
  },
  {
    id = "no_attack",
    label = "No attack",
    scope = "mix",
    text = "Boost the attack: kick 2.5 to 6 kHz, snare 3 kHz, toms 5 kHz, bass 700 Hz to 1 kHz.",
    remedies = {
      kick = { "attack" },
      snare = { "attack" },
      toms = { "attack" },
      bass = { "attack" },
    },
  },
  {
    id = "buried",
    label = "Does not stand out",
    scope = "track",
    text = "Boost in 1 to 3 kHz.",
    generic = { "standout" },
  },
  {
    id = "harsh",
    label = "Harsh",
    scope = "mix",
    text = "Vocals: a narrow cut in 2.5 to 4 kHz. Acoustic guitar: 2 kHz. Whole mix: cut in 9 to 15 kHz.",
    remedies = { vocal = { "harsh" }, acoustic = { "harsh" }, master = { "smoother" } },
  },
  {
    id = "tiring",
    label = "Tiring",
    scope = "mix",
    text = "Add a slight notch at 4.5 kHz.",
    remedies = { master = { "tiring" } },
  },
  {
    id = "sibilant",
    label = "Sibilant",
    scope = "mix",
    text = "De-ess at 5 to 7 kHz.",
    remedies = { vocal = { "sibilance" } },
  },
  {
    id = "dull",
    label = "Dull",
    scope = "mix",
    text = "Boost in 9 to 15 kHz. Vocals: a gentle shelf above 6 kHz. Hats: boost at 10 kHz.",
    remedies = { master = { "brighter" }, vocal = { "open" }, hats = { "brighter" } },
  },
  {
    id = "hissy",
    label = "Hissy",
    scope = "mix",
    text = "Reduce any boosts in 8 to 12 kHz. They add hiss.",
    special = "no_hiss_boosts",
  },
  {
    id = "vocals_hidden",
    label = "Vocals buried",
    scope = "mix",
    text = "Cut guitars in 1 to 5 kHz. Cut the mid-range of the rhythm section. Add a very small boost to the vocal around 6 kHz.",
    remedies = { vocal = { "clarity" } },
    generic = { "vocal_room" },
    generic_except = {
      vocal = true,
      kick = true,
      bass = true,
      hats = true,
      master = true,
      send = true,
      reverb = true,
      bus = true,
    },
  },
  {
    id = "clangy_hats",
    label = "Clangy hats",
    scope = "mix",
    text = "Cut in 1 to 4 kHz. A high-pass filter at 600 Hz adds definition.",
    remedies = { hats = { "clang", "definition" } },
  },
  {
    id = "too_bright",
    label = "Too bright",
    scope = "track",
    text = "Cut 5 to 6 kHz to dull a part.",
    generic = { "duller" },
  },
}

---@param role string
---@param id string
---@return Rule?
function M.rule(role, id)
  local entry = M.roles[role]
  if entry then
    for _, rule in ipairs(entry.rules) do
      if rule.id == id then
        return rule
      end
    end
  end
  return M.generic[id]
end

---@param id string
---@return Problem?
function M.problem(id)
  for _, problem in ipairs(M.problems) do
    if problem.id == id then
      return problem
    end
  end
  return nil
end

return M
