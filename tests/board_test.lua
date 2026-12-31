--[[
  Tests for the plan as a picture (src/board.lua), and for the short texts and
  the signature of a plan (src/plan.lua).
]]

local t = require "tests.helper"
local board = require "src.board"
local plan_lib = require "src.plan"

---A move for tests, with the required fields filled in.
---@param fields table
---@return Move
local function mv(fields)
  ---@type Move
  local move =
    { id = "m", kind = "fault", device = "eq", on = true, label = "", rule = "", reason = "" }
  for key, value in pairs(fields) do
    move[key] = value
  end
  return move
end

---A device of the song for tests.
---@param name string
---@param owned boolean?
---@param active boolean?
---@return SongDevice
local function dev(name, owned, active)
  return {
    name = name,
    display_name = name,
    path = "Audio/Effects/Native/" .. name,
    owned = owned == true,
    active = active ~= false,
  }
end

---A track of the song for tests.
---@param index integer
---@param name string
---@param fields table?
---@return SongTrack
local function track(index, name, fields)
  ---@type SongTrack
  local entry = {
    index = index,
    name = name,
    type = "sequencer",
    depth = 0,
    instruments = {},
    samples = {},
    has_reverb = false,
    devices = {},
  }
  for key, value in pairs(fields or {}) do
    entry[key] = value
  end
  return entry
end

---@param blocks BoardBlock[]
---@return string kinds and titles, for a quick comparison
local function shape(blocks)
  local out = {}
  for i, block in ipairs(blocks) do
    out[i] = block.kind .. ":" .. block.title
  end
  return table.concat(out, " | ")
end

local cut = mv { id = "mud", shape = "bell", freq = 323, gain = -6, q = 3 }
local boost = mv { id = "air", shape = "high_shelf", freq = 10000, gain = 2 }
local highpass = mv { id = "rumble", device = "filter", shape = "highpass", freq = 80 }
local limiter = mv { id = "loudness", device = "maximizer", boost_db = 3.2, ceiling_db = -1 }
local trim = mv { id = "trim", device = "gainer", gain_db = -4 }

-- Short texts -----------------------------------------------------------------

do
  t.eq(plan_lib.brief(cut), "cut 323 Hz by 6 dB", "brief: a cut, without a needless decimal")
  t.eq(
    plan_lib.brief(mv { shape = "bell", freq = 5000, gain = 2.5 }),
    "boost 5 kHz by 2.5 dB",
    "brief: a boost"
  )
  t.eq(plan_lib.brief(boost), "boost above 10 kHz by 2 dB", "brief: a high shelf")
  t.eq(
    plan_lib.brief(mv { shape = "low_shelf", freq = 100, gain = -3 }),
    "cut below 100 Hz by 3 dB",
    "brief: a low shelf"
  )
  t.eq(plan_lib.brief(highpass), "remove what is below 80 Hz", "brief: a high-pass")
  t.eq(plan_lib.brief(trim), "lower the level by 4 dB", "brief: a trim")
  t.eq(
    plan_lib.brief(mv { device = "compressor", ratio = 4 }),
    "compress 4:1",
    "brief: a compressor"
  )
  t.eq(plan_lib.brief(limiter), "limit at -1.0 dB, boost 3.2 dB", "brief: a limiter")
  t.eq(
    plan_lib.brief(mv { device = "maximizer", boost_db = 0, ceiling_db = -1 }),
    "keep the peaks under -1.0 dB",
    "brief: a limiter that only catches peaks"
  )
  t.eq(plan_lib.brief(mv { device = "dc" }), "remove the DC offset", "brief: DC")
  t.eq(plan_lib.brief(mv { device = "stereo" }), "make it mono", "brief: mono")
end

-- Signature -------------------------------------------------------------------

do
  ---@param moves Move[]
  ---@return Plan
  local function plan_of(moves)
    return {
      listened = true,
      notes = {},
      tracks = { { track = 1, name = "Kick", type = "sequencer", role = "kick", moves = moves } },
    }
  end
  local a = plan_lib.signature(plan_of { cut, highpass })
  t.eq(
    a,
    plan_lib.signature(plan_of { cut, highpass }),
    "signature: the same plan gives the same text"
  )
  local off = mv { id = "mud", shape = "bell", freq = 323, gain = -6, q = 3, on = false }
  t.check(
    a ~= plan_lib.signature(plan_of { off, highpass }),
    "signature: unticking a move changes it"
  )
  local stronger = mv { id = "mud", shape = "bell", freq = 323, gain = -8.4, q = 3 }
  t.check(
    a ~= plan_lib.signature(plan_of { stronger, highpass }),
    "signature: another gain changes it"
  )
  t.eq(plan_lib.signature(plan_of {}), "", "signature: an empty plan is an empty text")
  t.eq(plan_lib.signature(plan_of { off }), "", "signature: moves that are off do not count")
end

-- Blocks ----------------------------------------------------------------------

do
  ---@param moves Move[]
  ---@return TrackPlan
  local function tp(moves)
    return { track = 1, name = "Kick", type = "sequencer", role = "kick", moves = moves }
  end

  -- New devices go after the user's devices and before the sends at the end.
  local kick = track(1, "Kick", {
    devices = { dev "Delay", dev "#Send", dev "Reverb", dev "#Send", dev "#Multiband Send" },
  })
  local blocks = board.blocks(kick, tp { cut, highpass })
  t.eq(
    shape(blocks),
    "yours:3 devices | add:High-pass | add:EQ | yours:#Send, #Multiband Send",
    "blocks: yours, then mine, then the sends at the end"
  )
  t.eq(blocks[2].key, "hp", "blocks: the high-pass has its key")
  t.eq(blocks[2].detail, "cut everything below 80 Hz", "blocks: the high-pass says what it does")
  t.eq(blocks[2].short, "below 80 Hz", "blocks: and has a short form")
  t.eq(blocks[3].detail, "cut 323 Hz by 6 dB", "blocks: one EQ move is spelled out")
  t.eq(blocks[3].short, "cut 323 Hz", "blocks: and has a short form")
  t.eq(#blocks[3].moves, 1, "blocks: the EQ block carries its moves")

  -- One device keeps its name, two short names are both shown.
  t.eq(
    shape(board.blocks(track(1, "A", { devices = { dev "Reverb" } }), tp {})),
    "yours:Reverb",
    "blocks: one device shows its name"
  )
  t.eq(
    shape(board.blocks(track(1, "A", { devices = { dev "Gate", dev "Delay" } }), tp {})),
    "yours:Gate, Delay",
    "blocks: two short names are both shown"
  )
  t.eq(#board.blocks(track(1, "A"), tp {}), 0, "blocks: an empty chain has no blocks")

  -- EQ texts.
  local two = board.blocks(track(1, "A"), tp { cut, boost })
  t.eq(
    two[1].detail,
    "cut 323 Hz by 6 dB, boost above 10 kHz by 2 dB",
    "blocks: two EQ moves are spelled out"
  )
  t.eq(two[1].short, "1 cut, 1 boost", "blocks: and counted in the short form")
  local many = board.blocks(
    track(1, "A"),
    tp {
      cut,
      mv { id = "b", shape = "bell", freq = 1000, gain = -3 },
      mv { id = "c", shape = "bell", freq = 3000, gain = -3 },
      boost,
    }
  )
  t.eq(many[1].detail, "3 cuts, 1 boost", "blocks: many EQ moves are counted")

  -- The master's devices.
  local master_blocks = board.blocks(
    track(3, "Mst", { type = "master" }),
    { track = 3, name = "Mst", type = "master", role = "master", moves = { trim, limiter } }
  )
  t.eq(shape(master_blocks), "add:Trim | add:Limiter", "blocks: trim, then the limiter")
  t.eq(master_blocks[1].detail, "lower the level, -4.0 dB", "blocks: the trim says how much")
  t.eq(master_blocks[2].detail, "+3.2 dB louder, peaks at -1.0 dB", "blocks: the limiter too")
  t.eq(master_blocks[2].short, "+3.2 dB louder", "blocks: the limiter's short form")
  local quiet = board.blocks(track(3, "Mst", { type = "master" }), {
    track = 3,
    name = "Mst",
    type = "master",
    role = "master",
    moves = { mv { id = "loudness", device = "maximizer", boost_db = 0, ceiling_db = -1 } },
  })
  t.eq(quiet[1].detail, "keep the peaks under -1.0 dB", "blocks: a limiter without a boost")

  -- After Apply the devices are in the song.
  local applied = track(1, "Kick", {
    devices = {
      dev "Delay",
      dev("Clippy High-pass", true),
      dev("Clippy EQ", true, false),
      dev "#Send",
    },
  })
  blocks = board.blocks(applied, tp { cut, highpass })
  t.eq(
    shape(blocks),
    "yours:Delay | keep:High-pass | keep:EQ | yours:#Send",
    "blocks: devices in the song are kept"
  )
  t.eq(blocks[2].off, false, "blocks: a device that is on")
  t.eq(blocks[3].off, true, "blocks: a device that is switched off")

  -- Unticking a move makes its device go away with the next Apply.
  blocks = board.blocks(applied, tp { cut })
  t.eq(
    shape(blocks),
    "yours:Delay | keep:EQ | remove:High-pass | yours:#Send",
    "blocks: a device that is no longer wanted is marked"
  )

  -- Without a plan the chain is shown as it is.
  blocks = board.blocks(applied, nil)
  t.eq(
    shape(blocks),
    "yours:Delay | keep:High-pass | keep:EQ | yours:#Send",
    "blocks: without a plan, my devices in the song are shown as they are"
  )
  t.eq(blocks[2].key, "hp", "blocks: and they still get their picture")
  t.eq(blocks[3].key, "eq", "blocks: for every device")
end

-- Rows ------------------------------------------------------------------------

do
  ---@type SongInfo
  local info = {
    bpm = 120,
    tracks = {
      track(1, "Kick", { parent = 3, depth = 1, devices = { dev "Gate" } }),
      track(2, "Snare", { parent = 3, depth = 1 }),
      track(3, "Drums", { type = "group" }),
      track(4, "Bass"),
      track(5, "Mst", { type = "master" }),
      track(6, "Reverb", { type = "send", devices = { dev "Reverb" } }),
    },
  }
  ---@type Plan
  local plan = {
    listened = true,
    notes = {},
    tracks = {
      { track = 1, name = "Kick", type = "sequencer", role = "kick", moves = { cut, highpass } },
      { track = 2, name = "Snare", type = "sequencer", role = "snare", moves = {} },
      { track = 3, name = "Drums", type = "group", role = "drums", moves = {} },
      { track = 4, name = "Bass", type = "sequencer", role = "bass", moves = {} },
      { track = 5, name = "Mst", type = "master", role = "master", moves = { limiter } },
      { track = 6, name = "Reverb", type = "send", role = "reverb", moves = {} },
    },
  }
  local rows = board.rows(info, plan)
  local order = {}
  for i, row in ipairs(rows) do
    order[i] = row.name
  end
  t.eq(
    table.concat(order, " "),
    "Kick Snare Drums Bass Reverb Mst",
    "rows: tracks and groups, then sends, then the master"
  )
  t.eq(rows[1].to, "Drums", "rows: a member goes to its group")
  t.eq(rows[3].to, "Master", "rows: a group goes to the master")
  t.eq(rows[5].to, "Master", "rows: a send goes to the master")
  t.eq(rows[6].to, "Out", "rows: the master goes out")
  t.eq(rows[1].depth, 1, "rows: a member keeps its depth")
  t.eq(rows[1].role, "kick", "rows: the role comes from the plan")
  t.eq(rows[1].mine, 2, "rows: two devices of mine on the kick")
  t.eq(rows[1].pending, 2, "rows: both are still to be applied")
  t.eq(rows[2].mine, 0, "rows: none on the snare")
  t.eq(rows[6].track, 5, "rows: a row knows its track index")

  rows = board.rows(info, plan, function(index)
    return index == 4 and "synth" or "other"
  end)
  t.eq(rows[4].role, "synth", "rows: the role can come from the session")

  rows = board.rows(info, nil)
  t.eq(#rows, 6, "rows: without a plan every track still has a row")
  t.eq(shape(rows[1].blocks), "yours:Gate", "rows: with its present chain")
  t.eq(rows[1].pending, 0, "rows: and nothing to apply")
end

t.done()
