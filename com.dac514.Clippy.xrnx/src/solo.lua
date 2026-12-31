--[[
  Solo, for Listen (src/listen.lua) and for the user (`set`).

  Renoise's solo works through the mute states: a soloed track is the one that
  is left on, together with its group and the sends that it feeds. Solo is
  exclusive, and ending it unmutes every track. So the mute states of the user
  are saved before a solo starts and are put back when it ends.
]]

local M = {}

---@class SavedMute
---@field track renoise.Track
---@field state renoise.Track.MuteState

---The mute states from before the solo that `set` started.
---@type SavedMute[]?
local before = nil
---The track that `set` soloed.
---@type renoise.Track?
local picked = nil

---@param tracks SongTrack[]
---@param index integer
---@param group integer
---@return boolean
local function is_inside(tracks, index, group)
  local parent = tracks[index].parent
  while parent do
    if parent == group then
      return true
    end
    parent = tracks[parent] and tracks[parent].parent
  end
  return false
end

---The tracks that were soloed on purpose. Renoise also reports a solo for the
---group and the sends of a soloed track, and for the members of a soloed
---group. Those can be heard, but nobody picked them.
---@param tracks SongTrack[] With `soloed` as Renoise reports it.
---@param last integer? The track that Clippy soloed last. It settles what is
---not clear, such as a group with one member.
---@return table<integer, boolean> chosen By track index.
function M.chosen(tracks, last)
  if last and tracks[last] and tracks[last].soloed then
    local only = true
    for index, track in ipairs(tracks) do
      -- A soloed send also reports the tracks that feed it.
      local fed = tracks[last].type == "send"
      if track.type == "sequencer" and track.soloed and index ~= last and not fed then
        only = only and is_inside(tracks, index, last)
      end
    end
    if only then
      return { [last] = true }
    end
  end
  local whole = {} ---@type table<integer, boolean> Groups with every member soloed.
  local notes = false
  for index, track in ipairs(tracks) do
    notes = notes or (track.type == "sequencer" and track.soloed == true)
    if track.type == "group" and track.soloed then
      whole[index] = true
      for other in ipairs(tracks) do
        if is_inside(tracks, other, index) and not tracks[other].soloed then
          whole[index] = nil
        end
      end
    end
  end
  local chosen = {}
  for index, track in ipairs(tracks) do
    local covered = false
    for group in pairs(whole) do
      covered = covered or is_inside(tracks, index, group)
    end
    if track.soloed and not covered then
      if track.type == "sequencer" or whole[index] then
        chosen[index] = true
      elseif track.type == "send" then
        chosen[index] = not notes or nil
      end
    end
  end
  return chosen
end

---The index of the track that `set` soloed last, if it is still there.
---@param song renoise.Song
---@return integer?
function M.last(song)
  for index, track in ipairs(picked and song.tracks or {}) do
    if rawequal(track, picked) then
      return index
    end
  end
  return nil
end

---Switch every solo off. Un-soloing one track changes the solo state of
---others: the members of a soloed group read as soloed too, and un-soloing
---one of them leaves the rest in a new solo state. So the tracks are scanned
---again after every change, until none is soloed. One pass over the tracks is
---not enough: it once left every track flagged as soloed, and the next solo
---then did nothing, so that tracks were measured as the whole mix.
---@param song renoise.Song
---@return boolean clear
function M.clear(song)
  for _ = 1, 4 * #song.tracks do
    local found = false
    for _, track in ipairs(song.tracks) do
      if track.type ~= renoise.Track.TRACK_TYPE_MASTER and track.solo_state then
        track.solo_state = false
        found = true
        break
      end
    end
    if not found then
      return true
    end
  end
  return false
end

---The mute state of every track. The master has none.
---@param song renoise.Song
---@return SavedMute[]
function M.mutes(song)
  local mutes = {}
  for _, track in ipairs(song.tracks) do
    if track.type ~= renoise.Track.TRACK_TYPE_MASTER then
      mutes[#mutes + 1] = { track = track, state = track.mute_state }
    end
  end
  return mutes
end

---Clear any solo, then give every track the mute state it had. A state belongs
---to its track, not to a track number: tracks can be added or removed in the
---meantime, and the numbers then point at other tracks.
---@param song renoise.Song
---@param mutes SavedMute[]
function M.restore(song, mutes)
  M.clear(song)
  for _, track in ipairs(song.tracks) do
    if track.type ~= renoise.Track.TRACK_TYPE_MASTER then
      for _, saved in ipairs(mutes) do
        if rawequal(saved.track, track) then
          if track.mute_state ~= saved.state then
            track.mute_state = saved.state
          end
          break
        end
      end
    end
  end
end

---@param song renoise.Song
---@return boolean
function M.any(song)
  for _, track in ipairs(song.tracks) do
    if track.type ~= renoise.Track.TRACK_TYPE_MASTER and track.solo_state then
      return true
    end
  end
  return false
end

---Solo a track, or end its solo. Going from one soloed track to another keeps
---the mute states from before the first one.
---@param song renoise.Song
---@param index integer
---@param on boolean
function M.set(song, index, on)
  local track = song.tracks[index]
  if not track or track.type == renoise.Track.TRACK_TYPE_MASTER then
    return
  end
  if not M.any(song) then
    before = M.mutes(song)
  end
  if before then
    M.restore(song, before)
  else
    M.clear(song) -- the solo was started in Renoise
  end
  if on then
    track.solo_state, picked = true, track
  else
    before, picked = nil, nil
  end
end

---End any solo, for example before Clippy listens. Mute states that `set`
---saved come back.
---@param song renoise.Song
function M.finish(song)
  if before and M.any(song) then
    M.restore(song, before)
  else
    M.clear(song)
  end
  before, picked = nil, nil
end

---Another song was loaded.
function M.forget()
  before, picked = nil, nil
end

return M
