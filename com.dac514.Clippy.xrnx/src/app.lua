--[[
  Application module. Owns everything the tool registers with Renoise (menu
  entries, key bindings, notifiers, timers, dialogs) so that it can be started
  and stopped cleanly. That is what makes the dev bridge's soft reload safe:
  `APP.stop()` on the old module, re-require `src/`, `APP.start()` on the new one.

  Rules:
  * Register only through `App.reg.*` and `App.register_dialog`.
  * No side effects at module level; do them in `App.start()`.
  * `App.start()` can run while Renoise is still starting, when reading
    `renoise.app().theme` raises an error. Register `renoise.app()`
    observables when a dialog first opens instead.
  * Wrap callbacks that Renoise invokes with `App.guard` so errors reach the
    dev log.
  * Inside song list notifiers, read dependents through `App.defer`.
]]

local App = {}

---@class ClippyPreferences : renoise.Document.DocumentNode
---@field boldness renoise.Document.ObservableString
---@field target renoise.Document.ObservableString
---@field range renoise.Document.ObservableString

App.name = "Clippy"
App.menu_entry = "Main Menu:Tools:" .. App.name .. "..."
App.track_menu_entries = { "Mixer:" .. App.name .. "...", "DSP Chain:" .. App.name .. "..." }
App.keybinding = "Global:Tools:Show " .. App.name

---@class AppDialogEntry
---@field dialog renoise.Dialog
---@field vb renoise.ViewBuilder
---@field root renoise.Views.View

---Registered dialogs by name. Read by the dev bridge's `views` command.
---@type table<string, AppDialogEntry>
App.dialogs = {}

---Log sink. The dev bridge replaces it to capture messages into its ring buffer.
---@type fun(kind: string, text: string)
App.log_sink = function(kind, text)
  print(("[%s] %s"):format(kind, text))
end

---Replace the log sink (used by the dev bridge).
---@param sink fun(kind: string, text: string)
function App.set_log_sink(sink)
  App.log_sink = sink
end

---@param text string
function App.log(text)
  App.log_sink("app", text)
end

---@return ClippyPreferences
function App.prefs()
  return renoise.tool().preferences --[[@as ClippyPreferences]]
end

---Wrap a callback so that errors are logged before being re-raised.
---@generic F : function
---@param fn F
---@return F
function App.guard(fn)
  return function(...)
    local n = select("#", ...)
    local args = { ... }
    local results = {
      xpcall(function()
        return fn(unpack(args, 1, n))
      end, function(err)
        return debug.traceback(tostring(err), 2)
      end),
    }
    if not results[1] then
      local message = results[2] and tostring(results[2]) or "unknown error"
      App.log_sink("error", message)
      error(message, 0)
    end
    return unpack(results, 2)
  end
end

-- Registration ---------------------------------------------------------------

---Registration helpers. Everything registered here is undone by `App.stop()`.
local reg = {
  ---@type string[]
  menus = {},
  ---@type string[]
  keys = {},
  ---@type { observable: renoise.Document.Observable|renoise.Document.ObservableList, fn: function }[]
  notifiers = {},
  ---@type function[]
  timers = {},
}
App.reg = reg

---@param entry ToolMenuEntry
function reg.menu(entry)
  local tool = renoise.tool()
  if tool:has_menu_entry(entry.name) then
    tool:remove_menu_entry(entry.name)
  end
  tool:add_menu_entry(entry)
  table.insert(reg.menus, entry.name)
end

---@param binding ToolKeybindingEntry
function reg.key(binding)
  local tool = renoise.tool()
  if tool:has_keybinding(binding.name) then
    tool:remove_keybinding(binding.name)
  end
  tool:add_keybinding(binding)
  table.insert(reg.keys, binding.name)
end

---@param observable renoise.Document.Observable|renoise.Document.ObservableList
---@param fn function
function reg.notifier(observable, fn)
  if observable:has_notifier(fn) then
    return -- already registered and tracked; safe to call again on refresh
  end
  observable:add_notifier(fn)
  table.insert(reg.notifiers, { observable = observable, fn = fn })
end

---@param fn function
---@param interval_ms integer
function reg.timer(fn, interval_ms)
  local tool = renoise.tool()
  if tool:has_timer(fn) then
    tool:remove_timer(fn)
  end
  tool:add_timer(fn, interval_ms)
  table.insert(reg.timers, fn)
end

---Stop a timer that `reg.timer` started.
---@param fn function
function reg.stop_timer(fn)
  local tool = renoise.tool()
  if tool:has_timer(fn) then
    tool:remove_timer(fn)
  end
  for i = #reg.timers, 1, -1 do
    if reg.timers[i] == fn then
      table.remove(reg.timers, i)
    end
  end
end

-- Deferral -------------------------------------------------------------------

---@type fun()[]
local deferred = {}

local function run_deferred()
  renoise.tool().app_idle_observable:remove_notifier(run_deferred)
  local queue = deferred
  deferred = {}
  for _, fn in ipairs(queue) do
    pcall(App.guard(fn)) -- guard logs the error, pcall keeps the queue going
  end
end

---Queue `fn` (once) for the next idle tick, after Renoise has finished the
---current operation. Song list notifiers (`tracks_observable`,
---`instruments_observable`, `sequencer.pattern_sequence_observable`,
---`phrase_mappings_observable`) fire *during* the edit: inside them the list is
---updated but patterns, sequence and selection are not, and the song must not
---be modified. Observe the dependent object when it has an observable;
---otherwise defer the work with this.
---https://forum.renoise.com/t/79511  https://forum.renoise.com/t/33796/11
---@param fn fun()
function App.defer(fn)
  if table.find(deferred, fn) then
    return
  end
  table.insert(deferred, fn)
  local idle = renoise.tool().app_idle_observable
  if not idle:has_notifier(run_deferred) then
    idle:add_notifier(run_deferred)
  end
end

-- Dialogs --------------------------------------------------------------------

---@param name string
---@param dialog renoise.Dialog
---@param vb renoise.ViewBuilder
---@param root renoise.Views.View
function App.register_dialog(name, dialog, vb, root)
  App.dialogs[name] = { dialog = dialog, vb = vb, root = root }
end

function App.close_dialogs()
  for name, entry in pairs(App.dialogs) do
    if entry.dialog.visible then
      entry.dialog:close()
    end
    App.dialogs[name] = nil
  end
end

---The working session (src/session.lua). `just eval` reaches it as `APP.session`.
App.session = require "src.session"

-- Why the session has to be read again before it is used: another song was
-- loaded, or tracks changed while the dialog was closed.
local stale ---@type "song"|"tracks"|nil

---Tracks were added, removed or moved. The measurements belong to track
---numbers that no longer fit, so Clippy has to listen again.
local function resync()
  local entry = App.dialogs.main
  if entry and entry.dialog.visible and renoise.song() then
    App.session.refresh "tracks"
  else
    -- A run can go on while the dialog is closed. It must not go on with
    -- track numbers that no longer fit.
    pcall(App.session.cancel)
    stale = stale or "tracks"
  end
end

-- `tracks_observable` fires during the edit, so the work is deferred.
local function on_tracks_changed()
  App.defer(resync)
end

---The user selected another track in Renoise: the dialog follows. This is
---one function for the whole life of the tool, so that it is added only once.
local on_track_selected = App.guard(function()
  local entry = App.dialogs.main
  local song = renoise.song()
  if entry and entry.dialog.visible and song then
    local index = song.selected_track_index
    if App.session.state.selected ~= index then
      App.session.select(index)
    end
  end
end)

---Escape closes the dialog. Every other key goes on to Renoise, so that Space
---starts and stops the song while Clippy has the focus.
---@param dialog renoise.Dialog
---@param key KeyEvent
---@return KeyEvent?
local function on_key(dialog, key)
  if key.name == "esc" then
    dialog:close()
    return nil
  end
  return key
end

---Show the main dialog, creating it if needed.
function App.show_dialog()
  local existing = App.dialogs.main
  if existing and existing.dialog.visible then
    existing.dialog:show()
    return
  end
  local song = renoise.song()
  if not song then
    renoise.app():show_status "Clippy needs a song."
    return
  end
  local session = App.session
  local prefs = App.prefs()
  -- A value that an older version saved counts as "normal".
  local boldness = prefs.boldness.value
  session.state.boldness = (boldness == "gentle" or boldness == "bold") and boldness or "normal"
  session.state.target = prefs.target.value
  local range = prefs.range.value
  session.state.range = (range == "song" or range == "pattern") and range or "busy"
  session.state.selected = song.selected_track_index
  session.on_change = nil
  session.refresh(stale)
  stale = nil
  reg.notifier(song.tracks_observable, on_tracks_changed)
  reg.notifier(song.selected_track_index_observable, on_track_selected)
  local ui = require "src.ui"
  local vb, root = ui.build(App)
  local dialog = renoise.app():show_custom_dialog(App.name, root, App.guard(on_key))
  App.register_dialog("main", dialog, vb, root)
end

---Another song was loaded: stop what is running and close the dialog.
local function on_new_document()
  App.session.on_change = nil
  pcall(App.session.cancel)
  stale = "song"
  App.close_dialogs()
end

---The song is about to be saved: put Clippy's notes into it. When Clippy was not
---opened for this song, the notes that are in it stay as they are. An error
---here must never get in the way of saving.
local function on_will_save()
  local song = renoise.song()
  local session = App.session
  if not song or stale == "song" or not session.state.info then
    return
  end
  local ok, problem = pcall(function()
    if stale == "tracks" then
      session.refresh "tracks"
      stale = nil
    end
    song.tool_data = session.notes()
  end)
  if not ok then
    App.log_sink("error", "the notes were not saved: " .. tostring(problem))
  end
end

-- Lifecycle ------------------------------------------------------------------

function App.start()
  require("src.listen").setup(reg.timer, reg.stop_timer)
  reg.menu {
    name = App.menu_entry,
    invoke = App.guard(App.show_dialog),
  }
  for _, name in ipairs(App.track_menu_entries) do
    reg.menu { name = name, invoke = App.guard(App.show_dialog) }
  end
  reg.key {
    name = App.keybinding,
    invoke = App.guard(App.show_dialog),
  }
  -- Close dialogs when the song changes so no view keeps stale song references.
  reg.notifier(renoise.tool().app_new_document_observable, on_new_document)
  reg.notifier(renoise.tool().app_will_save_document_observable, on_will_save)
  App.log "started"
end

function App.stop()
  App.session.on_change = nil
  pcall(App.session.cancel) -- a running Listen restores the solo states
  App.close_dialogs()
  local tool = renoise.tool()
  for _, name in ipairs(reg.menus) do
    if tool:has_menu_entry(name) then
      tool:remove_menu_entry(name)
    end
  end
  for _, name in ipairs(reg.keys) do
    if tool:has_keybinding(name) then
      tool:remove_keybinding(name)
    end
  end
  for _, n in ipairs(reg.notifiers) do
    -- The observable may belong to a song that no longer exists.
    pcall(function()
      if n.observable:has_notifier(n.fn) then
        n.observable:remove_notifier(n.fn)
      end
    end)
  end
  for _, fn in ipairs(reg.timers) do
    if tool:has_timer(fn) then
      tool:remove_timer(fn)
    end
  end
  deferred = {}
  if tool.app_idle_observable:has_notifier(run_deferred) then
    tool.app_idle_observable:remove_notifier(run_deferred)
  end
  reg.menus, reg.keys, reg.notifiers, reg.timers = {}, {}, {}, {}
  App.log "stopped"
end

return App
