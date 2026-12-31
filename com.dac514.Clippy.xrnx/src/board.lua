--[[
  The plan as a picture. Pure: no `renoise.*`.

  The board has one row for each track. A row shows the track's chain of
  devices as blocks, in the order of the signal: the user's own devices, then
  the devices that Clippy adds, changes, keeps or removes, then the sends at
  the end. A block is "keep" only when the song holds what the plan asks for.
  `src/ui/board.lua` draws the rows.
]]

local devices = require "src.devices"
local plan_lib = require "src.plan"

local M = {}

---@class BoardBlock
---@field kind "yours"|"add"|"change"|"keep"|"remove"
---@field key string? Clippy's device key ("hp", "eq", ...). It picks the block's picture.
---@field title string
---@field detail string What the device does. Empty for a block of one line.
---@field short string? The same in a few characters, for a crowded row.
---@field moves Move[]? The moves that the device carries out.
---@field off boolean? The device is in the song and switched off.
---@field hand boolean? The device holds settings that the user made in Renoise.
---@field problems string[]? Ids of the problems that asked for something in this block.

---@class BoardRow
---@field track integer Track index.
---@field name string
---@field type "sequencer"|"group"|"send"|"master"
---@field role string Role id.
---@field depth integer
---@field to string Where the track's signal goes.
---@field blocks BoardBlock[]
---@field mine integer Clippy's devices on the track after Apply.
---@field pending integer Blocks that Apply would add, change or remove.
---@field soloed boolean

---@param n integer
---@param one string
---@param many string
---@return string
local function count(n, one, many)
  return ("%d %s"):format(n, n == 1 and one or many)
end

---The second line of one of Clippy's blocks: what the device does.
---@param spec DeviceSpec
---@return string long What it does, with the numbers.
---@return string short The same in a few characters, for a crowded row.
function M.detail(spec)
  local first = spec.moves[1]
  if first.shape == "other" then
    return "set by you", "set by you"
  elseif spec.key == "hp" then
    local freq = 0
    for _, move in ipairs(spec.moves) do
      if move.hand or not first.hand then
        freq = math.max(freq, move.freq or 0)
      end
    end
    return "cut everything below " .. plan_lib.hz(freq), "below " .. plan_lib.hz(freq)
  elseif spec.key == "eq" then
    local cuts, boosts = 0, 0
    for _, move in ipairs(spec.moves) do
      if (move.gain or 0) < 0 then
        cuts = cuts + 1
      else
        boosts = boosts + 1
      end
    end
    local parts = {}
    if cuts > 0 then
      parts[#parts + 1] = count(cuts, "cut", "cuts")
    end
    if boosts > 0 then
      parts[#parts + 1] = count(boosts, "boost", "boosts")
    end
    local short = table.concat(parts, ", ")
    if cuts + boosts == 1 then
      short = (cuts == 1 and "cut " or "boost ") .. plan_lib.hz(first.freq)
    end
    if cuts + boosts > 2 then
      return short, short
    end
    local briefs = {}
    for i, move in ipairs(spec.moves) do
      briefs[i] = plan_lib.brief(move)
    end
    return table.concat(briefs, ", "), short
  elseif spec.key == "comp" then
    local short = ("%g:1"):format(first.ratio or 4)
    if first.threshold_db then
      return ("ratio %s, above %.0f dB"):format(short, first.threshold_db), short
    end
    return "ratio " .. short, short
  elseif spec.key == "dc" then
    return "remove the DC offset", "no offset"
  elseif spec.key == "mono" then
    return "make it mono", "mono"
  elseif spec.key == "room" then
    local short = ("%.0f dB"):format(first.wet_db or -18)
    return "a small room at " .. short, short
  elseif spec.key == "trim" then
    local gain = first.gain_db or 0
    local short = plan_lib.db(gain)
    return ("%s the level, %s"):format(gain < 0 and "lower" or "raise", short), short
  elseif spec.key == "max" then
    local boost, ceiling = first.boost_db or 0, first.ceiling_db or 0
    if boost < 0.05 then
      return ("keep the peaks under %.1f dB"):format(ceiling), ("peaks %.1f dB"):format(ceiling)
    end
    local short = plan_lib.db(boost)
    return ("%s louder, peaks at %.1f dB"):format(short, ceiling), short .. " louder"
  end
  return "", ""
end

---@param device SongDevice
---@return boolean
local function is_send(device)
  return device.name:sub(1, 1) == "#" and device.name:find("Send", 1, true) ~= nil
end

---One block for a run of the user's own devices.
---@param list SongDevice[]
---@return BoardBlock?
local function yours(list)
  if #list == 0 then
    return nil
  end
  local names = {}
  for i, device in ipairs(list) do
    names[i] = device.display_name
  end
  local title = names[1]
  if #list == 2 and #names[1] + #names[2] <= 20 then
    title = names[1] .. ", " .. names[2]
  elseif #list > 1 then
    title = ("%d devices"):format(#list)
  end
  return { kind = "yours", title = title, detail = "" }
end

---The blocks of one track, as the chain will be after Apply. Without a plan
---they show the chain as it is now.
---@param track SongTrack
---@param track_plan TrackPlan?
---@param written table<string, WrittenDevice>? What the last Apply put on the track, by device name.
---@return BoardBlock[]
function M.blocks(track, track_plan, written)
  local specs = track_plan and devices.build(track_plan) or {}
  local wanted = {} ---@type table<string, boolean>
  for _, spec in ipairs(specs) do
    wanted[spec.name] = true
  end
  -- The user's devices. Sends at the very end stay behind Clippy's devices, and so
  -- does everything that the user put behind them.
  local head, tail = {}, {} ---@type SongDevice[], SongDevice[]
  local present = {} ---@type table<string, SongDevice>
  local removed = {} ---@type SongDevice[]
  local owned = {} ---@type SongDevice[]
  local function not_at_the_end()
    for _, send in ipairs(tail) do
      head[#head + 1] = send
    end
    tail = {}
  end
  for _, device in ipairs(track.devices) do
    if device.owned then
      if #owned == 0 then
        not_at_the_end()
      end
      present[device.display_name] = device
      if not wanted[device.display_name] then
        removed[#removed + 1] = device
      end
      owned[#owned + 1] = device
    elseif is_send(device) or #owned > 0 then
      tail[#tail + 1] = device
    else
      not_at_the_end() -- a send in the middle of the chain
      head[#head + 1] = device
    end
  end

  local blocks = {} ---@type BoardBlock[]
  blocks[#blocks + 1] = yours(head)
  if not track_plan then
    for _, device in ipairs(owned) do
      local title = device.display_name:sub(#devices.MARK + 1)
      blocks[#blocks + 1] = {
        kind = "keep",
        key = devices.key_of(device.display_name),
        title = title,
        detail = "",
        off = not device.active,
      }
    end
    blocks[#blocks + 1] = yours(tail)
    return blocks
  end
  for _, spec in ipairs(specs) do
    local device = present[spec.name]
    local long, short = M.detail(spec)
    local kind = "add"
    if device then
      kind = devices.same(spec, device, (written or {})[spec.name]) and "keep" or "change"
    end
    local hand, problems, seen = false, {}, {}
    for _, move in ipairs(spec.moves) do
      hand = hand or move.hand == true
      for _, problem in ipairs(move.problems or {}) do
        if not seen[problem] then
          seen[problem] = true
          problems[#problems + 1] = problem
        end
      end
    end
    blocks[#blocks + 1] = {
      kind = kind,
      hand = hand,
      problems = problems,
      key = spec.key,
      title = spec.name:sub(#devices.MARK + 1),
      detail = long,
      short = short,
      moves = spec.moves,
      off = device ~= nil and not device.active,
    }
  end
  for _, device in ipairs(removed) do
    blocks[#blocks + 1] = {
      kind = "remove",
      title = device.display_name:sub(#devices.MARK + 1),
      detail = "goes away",
    }
  end
  blocks[#blocks + 1] = yours(tail)
  return blocks
end

---The rows of the board, in the order of the signal: the tracks and groups
---as they are in the song, then the sends, then the master.
---@param info SongInfo
---@param plan Plan?
---@param role_of (fun(index: integer): string)? Default: the role in the plan.
---@param written Written? What the last Apply put into the song.
---@return BoardRow[]
function M.rows(info, plan, role_of, written)
  local ordered = {} ---@type SongTrack[]
  for _, wanted_type in ipairs { "tracks", "send", "master" } do
    for _, track in ipairs(info.tracks) do
      local is_track = track.type == "sequencer" or track.type == "group"
      if (wanted_type == "tracks" and is_track) or track.type == wanted_type then
        ordered[#ordered + 1] = track
      end
    end
  end
  local rows = {} ---@type BoardRow[]
  for _, track in ipairs(ordered) do
    local track_plan = plan and plan_lib.find(plan, track.index)
    local to = "Master"
    if track.type == "master" then
      to = "Out"
    elseif track.parent and info.tracks[track.parent] then
      to = info.tracks[track.parent].name
    end
    ---@type BoardRow
    local row = {
      track = track.index,
      name = track.name,
      type = track.type,
      role = role_of and role_of(track.index) or (track_plan and track_plan.role) or "other",
      depth = track.depth,
      to = to,
      blocks = M.blocks(track, track_plan, (written or {})[track.index]),
      mine = 0,
      pending = 0,
      soloed = track.soloed == true,
    }
    for _, block in ipairs(row.blocks) do
      if block.kind ~= "yours" and block.kind ~= "remove" then
        row.mine = row.mine + 1
      end
      if block.kind ~= "yours" and block.kind ~= "keep" then
        row.pending = row.pending + 1
      end
    end
    rows[#rows + 1] = row
  end
  return rows
end

---The tracks that a problem changed something on, in the order of the rows.
---@param rows BoardRow[]
---@param plan Plan
---@param problem string Problem id.
---@return BoardRow[]
function M.touched(rows, plan, problem)
  local out = {}
  for _, row in ipairs(rows) do
    local track_plan = plan_lib.find(plan, row.track)
    for _, move in ipairs(track_plan and track_plan.moves or {}) do
      local here = false
      for _, id in ipairs(move.problems or {}) do
        here = here or id == problem
      end
      -- A problem can also take a change out, which leaves it disabled.
      if here and (move.on or move.disabled) then
        out[#out + 1] = row
        break
      end
    end
  end
  return out
end

---The moves that the song holds already, as the plan asks for them.
---@param rows BoardRow[]
---@return table<string, boolean> By track index and move id: "3 mud".
function M.in_song(rows)
  local out = {}
  for _, row in ipairs(rows) do
    for _, block in ipairs(row.blocks) do
      for _, move in ipairs(block.kind == "keep" and block.moves or {}) do
        out[row.track .. " " .. move.id] = true
      end
    end
  end
  return out
end

---True when Apply would change the song.
---@param rows BoardRow[]
---@return boolean
function M.pending(rows)
  for _, row in ipairs(rows) do
    if row.pending > 0 then
      return true
    end
  end
  return false
end

return M
