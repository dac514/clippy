# CLAUDE.md

This repository is a [Renoise](https://www.renoise.com) tool written in Lua, plus the
command-line tooling to format, type-check, install, reload and inspect it while Renoise runs.

## What you are working on

- The tool is **Clippy**, a mix and master assistant. It is the single `*.xrnx/` folder in
  the repo root (`com.dac514.Clippy.xrnx/`). Everything else is tooling. Read "How Clippy
  works" below before changing it.
- Clippy applies a rule book of mixing and mastering tips, plus loudness rules, to a song
  that it measures first. When the task is to change or add a rule, read `docs/rules.md`
  and follow "Changing the rules" below. Such a task rarely needs more than the two rule
  files and a test.
- Lua dialect: **LuaJIT**, which is Lua 5.1 syntax. It has `unpack`, `loadstring` and
  `setfenv`, and `bit` is built in. It has no `goto`, no `//` and no integer subtype.
- Renoise API version **6.2** (Renoise 3.5). The API reference is vendored in
  `definitions/library/` and the guides in `docs/renoise/`. Prefer those over memory.
- Renoise must be running, with the tool installed, for every command that talks
  to the dev bridge (`ping`, `eval`, `reload`, `views`, `log`, `song`, `check`).

## Commands

All recipes wrap `python3 scripts/renoise.py <cmd>` (stdlib only), so the same
things work without `just`. `renoise.py` prints `ok ...` or `error ...` on the
first line. Its exit codes are 0 ok, 1 remote or Lua error, 2 usage, 3 cannot connect,
4 timeout, 5 unsupported on this platform. `--json` gives one JSON object.

| command | what it does |
|---|---|
| `just doctor` | check stylua, lua-language-server, just, luajit, Renoise folders, the bridge |
| `just check` | `stylua --check .` + `lua-language-server --check .` (+ Renoise's own parser via the bridge when reachable) |
| `just test` | run `tests/*_test.lua` under plain LuaJIT with the bundle on `package.path`; no Renoise needed. `just test tests/x_test.lua` runs one file, `-- ARGS` go to the test |
| `just fmt` | format all Lua in place |
| `just install` | install into Renoise through OSC `install_tool` (Renoise copies and loads the bundle); falls back to a symlink/copy that needs *Tools > Reload All Tools* once |
| `just reload` | **full reload** (default): zip the bundle (with `dev/`) and `install_tool` it through OSC; fresh Lua state, new `boot_id`, about a second |
| `just reload-soft` | quick reload of `src/` only: sync into the installed copy, `APP.stop()`, drop `src.*` from `package.loaded`, `APP.start()`. It keeps the Lua state, so closures registered outside `App.reg` stay. It does not touch `main.lua`, `manifest.xml` or `dev/`. After a Lua error the old module stays stopped (menus gone) until a reload succeeds |
| `just ping` | bridge alive? prints boot_id, bundle path, Renoise/API version |
| `just eval 'CODE'` | run Lua (an expression or statements) inside the tool's Lua state; prints captured `print` output and `=> value` per return value |
| `just views` | view tree of every open registered dialog: `Type #id WxH visible text=... value=...` |
| `just log` | last prints, errors, bridge messages from inside the tool (`-n 100`, `--clear`) |
| `just song` | one-screen summary of the current song |
| `just screenshot` | PNGs into `dist/`: on X11/XWayland one per Renoise window (dialogs are `-2`, `-3`...), whole screen elsewhere; then Read them |
| `just package` | distributable `dist/<Id>.xrnx` without `dev/` and `preferences.xml` |
| `just init com.you.Name "Name" ["You [you@x.com]"]` | rename the template placeholder once |
| `just update-defs` | refresh `definitions/` and `docs/renoise/` from GitHub |

### The development loop

1. Edit `src/*.lua` (behaviour and UI), `main.lua` (entry), `manifest.xml`, or `dev/*` (bridge).
2. `just check`, and `just test` when a pure module or a test changed. Fix everything they report before reloading.
3. `just reload`. `just reload-soft` is faster for `src/`-only edits, within the limits in the table.
4. Verify inside the running Renoise: `just eval 'APP.show_dialog()'`, `just views`,
   `just eval 'dev.set("move_1_on", false)'`, `just log`, `just screenshot`. Do not report a GUI
   change as working until `views` (and, for layout, a screenshot) shows it. Every action of
   the dialog is also a function of `APP.session`, for example
   `just eval 'return APP.session.listen()'`.
5. Test a change of the dialog or of Listen on songs of different sizes, not on one song.
   The demo songs in `/usr/local/share/renoise-3.5.5/Library/Songs/` cover the cases.
   "Sunjammer - I Understand Now" has one track. "Phobium - Abrupt" has 18 tracks with groups
   and sends. "Slujr - No Limitations" has 33 tracks in groups four levels deep. Also
   try a very long track name and a name with accents. Compare the per-track numbers:
   tracks that all measure the same were not soloed.
6. `just check` again, then commit.

Eval helpers available as the global `dev`: `dev.dialog([name])`, `dev.view(id)`,
`dev.set(id, value)` (assigning `.value` fires the control's notifier, the only way to
"click" programmatically), `dev.log(...)`. `APP` is the application module.

If `renoise.py` exits 3, Renoise is not running or the tool is not installed/loaded
(`just install`). If its message says it "found other tools instead", this tool's bridge is
still starting (retry in a moment) or not loaded. If it exits 4, Renoise is probably stuck on
a dialog: take a screenshot and tell the user instead of retrying blindly.

## Setting up a fresh machine

When asked to set the project up, read `docs/setup.md` and follow it in order.

## Updating a project made from an older ReSlop

When asked to bring in kit fixes, read `UPGRADING.md` in https://github.com/dac514/reslop (main)
and apply the entries newer than this project, following the rules at the top of that page.
Never rename this project's own `<Id>.xrnx` folder or ids.

## Directory map

```
CLAUDE.md, README.md          this file; human quick start
docs/setup.md                 setting up a fresh machine
docs/publishing.md            the renoise.com rules
docs/rules.md                 how to change or add a rule: the format, recipes, how to check
docs/images/                  the screenshots in README.md
art/                          make_art.py draws cover.png and thumbnail.png into the bundle
UPGRADING.md                  later kit fixes for projects made from an older ReSlop
justfile                      task runner (python3 on POSIX/WSL, python on Windows)
scripts/renoise.py            the CLI behind every recipe, plus paths, uninstall and sync
.luarc.json                   LuaLS: LuaJIT runtime, definitions as library, class plugin
stylua.toml                   2-space, 100 cols, double quotes, call_parentheses = None
definitions/                  vendored renoise/definitions (LuaCATS); UPSTREAM.md records the commit
docs/renoise/                 vendored xrnx guide pages (start/, guide/)
.github/workflows/ci.yml      stylua --check, lua-language-server --check, unit tests, package
.github/workflows/release.yml tag v* -> GitHub release with the .xrnx attached
<Id>.xrnx/manifest.xml        Id, Version, ApiVersion (rules under Hard constraints)
<Id>.xrnx/cover.png           the renoise.com cover (600x350), with thumbnail.png (120x45); made from art/
<Id>.xrnx/main.lua            thin entry: package.path, preferences, APP = require "src.app", APP.start(), dev bridge
<Id>.xrnx/src/app.lua         App.start/stop, App.reg (menu/key/notifier/timer), App.register_dialog, App.guard, App.defer
<Id>.xrnx/src/session.lua     the state and every action (listen, apply, check, take back); `APP.session`
<Id>.xrnx/src/ui.lua          ViewBuilder dialog; returns (vb, root). src/ui/: the mascot, board and curve canvases
<Id>.xrnx/src/song_reader.lua, listen.lua, solo.lua, apply.lua   the other modules that touch `renoise.*`
<Id>.xrnx/src/hand.lua        pure: what the user changed in Clippy's devices, as edits for the planner
<Id>.xrnx/src/notes.lua, json.lua   pure: what Clippy stores in the song file
<Id>.xrnx/Icons/              icons of the dialog, drawn by `python3 art/make_art.py icons`
<Id>.xrnx/src/rules/          pure: mix.lua (the mixing rule book as data), master.lua (loudness rules)
<Id>.xrnx/src/dsp/            pure: wav.lua, fft.lua, measure.lua, biquad.lua, match.lua
<Id>.xrnx/src/planner.lua, plan.lua, devices.lua, roles.lua   pure: from rules to a plan
<Id>.xrnx/src/flow.lua, board.lua, lines.lua, mascot_shape.lua, text.lua   pure: what the dialog shows
<Id>.xrnx/src/window.lua      pure: the busiest stretch of a song, which Listen renders
tests/helper.lua              test helpers for tests/*_test.lua
tests/rules_test.lua          reads every rule and says in plain words what is missing or wrong
tests/session_test.lua        Listen, Apply, Check and Listen again, with stand-ins for the modules that use Renoise
<Id>.xrnx/dev/                dev bridge (bridge.lua, commands.lua, serialize.lua, home_port.lua); never shipped
<Id>.xrnx/dev/testsong.lua    builds a test song with known faults: `just eval 'return require("dev.testsong").build()'`
```

## How Clippy works

The flow is read, guess roles, listen, plan, show, apply, check. `README.md` has the map of
modules. These rules hold the design together:

- **One plan format** (`src/plan.lua`). The planner returns plain data. The dialog shows it,
  `devices.lua` turns it into device specs, and `apply.lua` puts them into the song.
- **Faults are measured, wishes are picked.** A fault move is on when a measurement proves
  it. A wish move is off until the user picks it. A complaint switches on the rules that the
  rule book lists for that problem. Without measurements the dialog shows no plan.
- **A weak guess does not act.** Sometimes only the spectrum hints at what a track is, or
  nothing does. The plan then shows a yellow question mark, with the guess when there is one.
  The track gets the general rules until the user sets its role. The message and the marks
  both come from `roles.unsure`, so they always agree.
- **Ownership.** Clippy inserts and edits only devices with one of its own names, such as
  `Clippy EQ` (`devices.KEYS`), and only the first one with that name on a track. Every other
  device is the user's, copies of Clippy's included.
- **The song is the truth.** A block is solid only when the song holds what the plan asks for
  (`devices.same`). `flow` gets `pending` from the blocks. Never compare a plan with an
  earlier plan to find out whether the song is up to date.
- **The user's hand wins.** `session.sync` compares the song with the record of what Clippy
  wrote (`S.written`) and turns every difference into an edit (`S.edits`, `src/hand.lua`). The
  planner puts edits into the plan as moves with `hand = true` and keeps its own idea in
  `move.proposal`. Strength, limits, corrections and rules about the whole plan skip such
  moves. Apply writes only parameters that differ. Call `M.sync()` first in every new action
  that reads or changes the song.
- **Notes in the song file** are plain data from a file that anyone may have made. Read them
  only through `src/notes.lua`, which checks every field. Never load them as Lua code. A new
  field needs a check there and a case in `tests/notes_test.lua`.
- **Check does not end on a complaint.** It corrects the loudness and the peaks on the master
  itself (`master.miss`). When it cannot, `lines.checked` says why and what the user can do.
  The red face is only for a master that clips. Only the first pass of a Check renders the
  tracks. A correction changes only the master, and Clippy's devices there are off while a
  track is rendered, so the later passes render only the whole mix (`check_pass`).
- **What Check found stays.** Listen always hears the mix without Clippy's devices, so it
  cannot see what Check had to correct. `S.level` holds the correction and the loudness of
  each track that it was found for. `master.keep` keeps it after a new Listen when the mix is
  the same, and drops it when the mix changed. It is saved in the notes. Two renders of one
  song can differ a little, so never compare measurements for being exactly equal.
- **Old faults are not news.** When Clippy's devices are in the song, `lines.plan` says that
  it measured without them, how many changes the song holds already, and on which tracks
  something is left to apply.
- **Take it back** restores the tool's own record of its devices, each at the place in the
  chain that it had. It must not depend on Renoise's undo history.
- **The tool stands alone.** Nothing that the user sees names an outside source for the
  rules. `src/rules/mix.lua` is the mixing rule book and `src/rules/master.lua` holds the
  loudness rules. Where a rule's number is this tool's own reading, a comment says so.
- **The next step is always clear.** `src/flow.lua` turns the session state into a stage,
  the steps of the header, a main action and at most three others. New actions on the whole
  song go there, with a test. Only actions on one track sit elsewhere: the S on its row, the
  comparison next to its name, and the round arrow next to a change.
- **One meaning for each sign.** Dashed is not in the song yet. Grey is the user's. Yellow is
  a question. Blue is what can be heard now. The colours of the problems
  (`PROBLEM_COLORS` in `src/ui.lua`) stay clear of these. Their light blue comes last.
- **The plan is a picture.** `src/board.lua` turns the song and the plan into rows of
  blocks, and `src/ui/board.lua` draws them on one canvas with text views on top. Lists
  that used to be rows of buttons (problems, wishes) are popups.
- **What Listen renders.** By default it is the busiest stretch of the song
  (`src/window.lua`). That is one run of positions in the sequence, about 30 seconds long,
  in which the most different tracks play. It is one run because every separate render
  stalls Renoise. Check renders the same positions as the Listen before it (`S.listened`).
- **A problem has one clear scope.** Problems with the whole mix are picked at the top.
  Problems with one track and the wishes are picked in that track's own list. There is no
  free text input: without a language model it understood too little to be worth its place.
- **Pitched and unpitched.** On drums a narrow spectral peak is a resonance. On anything
  else it is usually a played note, so peak rules use a smoothed spectrum there.
- **No double cuts.** A group or the master does not repeat a cut that a member gets.
- After changing a device adapter, measure it: apply the move, run Check, and compare the
  measured change with the plan. This is how the filter resonance bug was found.

## Changing the rules

`docs/rules.md` is the guide, for people and for you. Read it first. In short:

1. The rules are data in `src/rules/mix.lua` (kinds of track, general rules, problems) and
   `src/rules/master.lua` (loudness). Words that name a kind of track are in `src/roles.lua`.
2. Decide whether the rule is a fault or a wish. A fault needs a measurement that proves
   it. Anything that depends on taste is a wish.
3. Change the data. Do not add a special case to `src/planner.lua` for one rule. If the
   rule needs something that the format cannot say, extend the format, document the new
   field in `docs/rules.md` and check it in `tests/rules_test.lua`.
4. Run `just test`. `tests/rules_test.lua` reads every rule. For a new fault, add a case to
   `tests/planner_test.lua` that feeds a spectrum with the fault and checks the move.
5. Reload, build the test song, and run Listen, Apply and Check. For a fault, compare what
   Check measured with what the rule planned.
6. Keep the texts free of outside sources. The user reads `label` and `text` in the dialog.

## Hard constraints

- Never hand-edit `definitions/` or `docs/renoise/`. Run `just update-defs`, which also
  applies the local patches again. `definitions/UPSTREAM.md` lists them.
- `dev/` is development only: `src/` must never `require` anything from `dev.*`,
  and `package` strips it. `tests/` lives outside the bundle and is never shipped.
- The bridge binds `127.0.0.1`. A non-loopback bind (`dev/bind`) requires the token in
  `dev/.token`. `install` writes both on WSL.
- Logic worth unit-testing goes in a pure module (like `src/planner.lua`): no `renoise.*`
  and no Renoise additions to the Lua stdlib (`table.find`, `oprint`, ...), because
  `just test` runs under plain LuaJIT where those do not exist. `src/app.lua` and
  `src/ui.lua` are not testable that way, so keep them thin and push logic into pure modules.
  A test is `tests/<name>_test.lua`: `local t = require "tests.helper"`, then `t.eq`,
  `t.check`, `t.fails`, and `t.done()` last (it exits non-zero on failure).
- `main.lua` stays thin and idempotent. Behaviour lives in `src/` behind
  `APP.start()` / `APP.stop()`. No module-level side effects.
- Register menu entries, key bindings, notifiers and timers only through
  `App.reg.*`, and every dialog through `App.register_dialog(name, dialog, vb, root)`.
  That is what makes `reload`, `views` and `dev.view` work.
- Wrap callbacks that Renoise invokes with `App.guard(fn)` so errors reach `just log`.
- Always `require "src.x"` (the `src.` prefix is what the soft reload clears).
- Never `local print = print` at module scope (the bridge hooks the global `print`).
- Never block Renoise's main thread: no `client:receive()`, `client:close()` or
  `server:wait()` inside socket callbacks, and no busy loops. Long jobs use coroutines
  (see `docs/renoise/guide/`) or `renoise.tool():add_timer`.
- `renoise.song()` can be nil (no song) and changes on load/new. Never cache it
  across documents. `App.close_dialogs` runs on `app_new_document_observable`.
- Song list notifiers (`tracks_observable`, `instruments_observable`,
  `sequencer.pattern_sequence_observable`, `phrase_mappings_observable`) fire *during* the edit:
  the list is updated, dependents (pattern tracks, sequence, selection) are not, and they also
  fire on undo/redo. Inside them never edit the song. Observe the dependent object if it has an
  observable, else use `App.defer(fn)`. Demo: the tracks row in `src/ui.lua`.
- ViewBuilder constructor tables accept only documented fields. A typo such as
  `vb:text { margin = 1 }` crashes at runtime, and LuaLS cannot catch it.
- Manifest: `Id` must equal the folder name without `.xrnx`. `Version` is a
  number like `1.02`, and `1.0.2` is invalid. `ApiVersion` is `6.2`.

## Conventions

- LuaCATS annotations (`---@param`, `---@return`, `---@class`) go on every public
  function and module table. Everything is `local` by default, and modules return a table.
- Luabind classes are written `class "Name"`, without parentheses, because the LuaLS plugin
  only recognises that form. That is why StyLua uses `call_parentheses = "None"`:
  `vb:text { ... }`, `require "src.app"`.
- Prefer `renoise.app():show_status(msg)` over modal dialogs while developing.
- User-visible strings and menu paths live in `src/app.lua` (`App.name`,
  `App.menu_entry`, `App.keybinding`).

## API knowledge

- Reference: `definitions/library/renoise/**/*.lua`. Grep for the class, e.g. `---@class renoise.Song`, `---@class renoise.Views.Button`,
  `function renoise.ScriptingTool:add_menu_entry`. Constructor property tables are the
  `*Properties` classes (`ButtonProperties`, `TextFieldProperties`, ...).
- Renoise's additions to the Lua stdlib are in `definitions/library/standard.lua`:
  `class`, `oprint`, `rprint`, `objinfo`, `ripairs`, `table.create/copy/rcopy/count/find/keys/values/clear/is_empty`,
  `os.platform/currentdir/dirnames/filenames/mkdir/move`, `io.exists/stat/chmod`,
  `math.lin2db/db2lin`, `_AUTO_RELOAD_DEBUG`. `type(obj)` returns the class name for API objects
  (`"Song"`, `"Button"`). `rawequal` compares API objects, and `==` does not work on views.
- Guides: `docs/renoise/start/*.md` (tool structure, debugging, distribution) and
  `docs/renoise/guide/*.md` (application, song, document/observables, midi, osc, sockets, sqlite).
  Online: https://renoise.github.io/xrnx/ . Links to `../API/...` in the vendored pages are not
  vendored, so use the definitions instead.
- Example tools worth copying patterns from: https://github.com/renoise/xrnx/tree/master/tools
  (`ExampleToolGui` for every ViewBuilder control, `ExampleToolSlicedProcess` for coroutines).
- Known gaps in the definitions (upstream README): `__eq/__lt/__le/__index` metamethods are not
  annotated, and constructors return the class rather than an instance.

## Renoise facts learned while building this kit

- Several tools in development can be installed at once, each with its own bridge. Each bridge
  listens on a **home port** from its tool id (`dev/home_port.lua`). `home_port()` in
  `scripts/renoise.py` must compute the same number, and `tests/home_port_test.lua` pins both.
  `renoise.py` pings candidate ports and only uses the one whose `tool_id` matches this project.
  The bridge refuses requests whose `tool` record names another tool. `--port N` skips the check.
  Never "fix" a clash by uninstalling another tool.
- A program started with `os.execute` inherits Renoise's open sockets, including every bridge's
  listening port: while it runs, a reloaded tool cannot bind its port again. Programs a tool
  launches should close inherited descriptors (or be started through the OS shell).
- `print` goes only to Renoise's Scripting Terminal, not to Log.txt and not to stdout. The
  bridge captures it, so `just eval`/`just log` is the way to read it.
- Renoise runs a tool's code, callbacks included, with the tool's folder as the current folder.
  Tools inherit the `LUA_PATH` environment variable, which replaces Lua's built-in
  `package.path`. `main.lua` puts `<bundle>/?.lua` and `<bundle>/?/init.lua` first, so
  `require "src.x"` finds `src/x.lua` and `src/x/init.lua` whatever `LUA_PATH` holds.
  `tests/module_path_test.lua` keeps the test runner's patterns the same as `main.lua`'s.
- `renoise.app():install_tool(path)` with a *directory* nests a copy inside an existing install.
  With a `.xrnx` zip it upgrades in place. `renoise.py` always sends a zip.
- The OSC `/renoise/evaluate` endpoint runs in a sandbox (no `io`, `os`, `require`) and never
  replies. It is only used to trigger `install_tool`. All feedback comes through the bridge.
- When a full reload fails to load, Renoise shows an error popup and keeps the old tool instance
  running. The bridge reports the load error for `src/` modules, and `just check` catches syntax
  errors before that.
- `_AUTO_RELOAD_DEBUG = true` makes Renoise reload the tool whenever its window regains focus
  after a file changed, and *opening a dialog counts as regaining focus*. That is why
  `just reload` goes through OSC. `main.lua` leaves the global unset: the 3.5.5 release notes
  say older versions treated any non-nil value as on, `false` included.
- A tool's custom dialog is a separate OS window. `just screenshot` captures it as its own PNG.
- Renoise loads tools before it has finished starting. In that phase `renoise.app().theme` and
  `renoise.app().theme_observable` raise "can not access the application theme while the
  application initializes", and the tool fails to load. `just install` and `just reload` run
  on a Renoise that is already up, so they never show it: only a fresh Renoise start does.
  Keep `App.start` to menus, key bindings and `renoise.tool()` observables. Register
  `renoise.app()` observables when a dialog first opens (in `App.show_dialog`).

- Solo works through the mute states and is exclusive. Soloing a track leaves it on with its
  group and the sends that it feeds, and switches every other track off. The members of a
  soloed group read as soloed too, and un-soloing one of them leaves the rest in a new solo
  state. To clear solo, scan the tracks again after every change until none is soloed
  (`clear` in `src/solo.lua`). One pass is not enough: it left every track flagged as
  soloed, the next `solo_state = true` then did nothing, and tracks were measured as the
  whole mix. Un-soloing unmutes every track, so save and restore `mute_state` yourself. The
  master has no mute state. After soloing, check that the other tracks are really muted.
- Renoise reports a solo for more tracks than the one that was picked: the group and the sends
  of a soloed track, the members of a soloed group, and the tracks that feed a soloed send.
  `solo.chosen` works out which one the user meant.
- A soloed track still runs through the devices of its group and of the master. A soloed
  send still carries the tracks that feed it.
- Renoise stops its audio device before every render and starts it again after. Its whole
  window is frozen for about 1.5 seconds each time, and no timer or canvas runs then. A tool
  cannot animate through it. Render as little as possible: `src/listen.lua` skips tracks
  that hold no notes in the rendered part (`pattern_track.is_empty`).
- `Song:render` blocks before it returns, and its callback runs only on success. Its output is clipped at 0 dBFS even at 32 bit float. `os.tmpname "wav"`
  gives a temp path that Renoise cleans up.
- Changes made from the dev bridge or from a timer were sometimes not recorded in Renoise's
  undo history (`can_undo()` stayed false). The cause was not found. When they were
  recorded, one `describe_undo` plus many changes in one callback was a single undo step.
- With a real click in the dialog, an Apply is one undo step. To test that, send a mouse event
  to the dialog's window. Ctrl+Z then puts all devices back at once, and `hand.was_undone`
  tells it apart from a deletion.
- A custom dialog without a key handler swallows the keys. A handler that returns the key
  passes it on, so Space plays the song. Then the handler must close the dialog on `esc`.
- `renoise.song().tool_data` holds one text for each tool and is saved with the song. Clippy
  writes it in `app_will_save_document_observable`.
- Lua's `assert` returns all of its arguments. A helper that ends in `return assert(x, "text")`
  passes the text on as an extra argument to a call such as `f(helper())`.
- Reading a parameter takes about 1.4 microseconds.
- The volume fader of a track (`postfx_volume`) comes after all of its devices. On the master
  a fader above 0 dB lifts the peaks over the ceiling of any limiter in the chain.
  `src/rules/master.lua` therefore sets Clippy's limiter lower by the same amount.
- Device parameters are addressed by index, because EQ parameter names contain the
  frequency. EQ 10: gain 1-10, frequency 11-20 in Hz, bandwidth 21-30 in octaves. Band 1 is a
  low shelf and band 10 a high shelf. Digital Filter: type 3 is high-pass, and resonance
  0.125 gives the flat 12 dB per octave response. At 0 it also dulls two octaves above the
  cutoff. `src/devices.lua` has the curves of the other devices.
- Walking through pattern lines from Lua is slow. Reading up to 4000 lines of each track
  took 3.8 seconds on a song with 33 tracks, on every Listen and Apply. Skip empty pattern
  tracks with `is_empty`, stop after a few notes, and keep the result
  (`src/song_reader.lua`). One callback that runs for about ten seconds makes Renoise show a
  script error, and it makes `renoise.py` give up on the bridge. `renoise.py --timeout N eval`
  waits longer.
- `App.guard` logs an error and raises it again, so Renoise still shows its popup. A timer
  that fails would show one on every tick: catch the error in the timer function and stop
  (`tick` in `src/listen.lua`, `animate` in `src/ui.lua`).
- Reading a global that was never assigned raises an error inside Renoise. Use
  `rawget(_G, "NAME")` in `just eval` scripts.
- Redrawing a small canvas nine times a second costs no measurable CPU.
- A `vb:text` grows with its text and widens the dialog, whatever `width` says. Cut long
  texts and put the full text in the tooltip. Hidden views take no space, so a row that
  must keep its place stays visible with empty text.
- A text view never shrinks by itself, and a new `font` makes it grow for the text it still
  holds. To measure a text, empty the view, set the font, set `width = 4`, then set the
  text and read `width`. `src/ui/board.lua` sizes its blocks this way.
- `vb:horizontal_aligner` ignored its `width` in a test. To put a view at the right edge, use a
  `vb:stack` with `autosize = false` and an `origin` (the row with the track name).
- A `vb:bitmap` with a notifier is a button without a frame. With `mode = "body_color"` it
  takes the colour of the theme's text. Icons are white PNG files, with an `@4x` version.
- A canvas takes child views (`views = {...}`), placed with `origin`. A canvas cannot draw
  text, so labels are `vb:text` children with `style = "custom"` and a `color`. Its
  `mouse_handler` gets positions in the canvas's own coordinates.
- Renoise renames a track with a default name ("Track 06") when its index changes.
- Rendering a pattern range moves `selected_sequence_index`. A run that renders several
  times must fix the position at its start, use it for every render and restore the user's
  position at the end. Check must render what Listen rendered, or the two cannot be compared.
- Renoise once crashed with a segfault in its own render code (`TAudioPlayer::CalcBuffer`).
  A render had started right after many solo, mute and device state changes, on a song with
  33 tracks and 28 devices switched. `src/listen.lua` therefore sets the states, waits
  (`SETTLE_TICKS`), and only then renders. Do not remove that wait. The crash log is the end of
  `~/.config/Renoise/V3.5.5/Log.txt`.
- Never change the track list from a script while Renoise renders. `insert_track_at` during
  a render crashed Renoise in its own window code (`TScopeTrackView::SendTrackString`) when
  the render ended. A person cannot do this, because Renoise blocks its window while it
  renders. In a test, wait until `renoise.song().rendering` is false before you edit the
  song.
- `renoise.app():load_song` shows a "Save changes?" prompt when the song was modified, and
  only the user can answer it. Listen does not mark a song as modified. Apply does.
- A `dev.set` on a popup picks an entry, which is how to test the problem and wish lists:
  `just eval 'dev.set("problem", 2)'`. A button has no value, so call the session function.

## Git

- Tags `vX.YY` must match `manifest.xml` `<Version>`. Pushing one publishes a GitHub release.
- Commit only formatted (`just fmt`) and type-clean code. CI must be green.
- Before tagging, quit Renoise, start it again and check that the tool loads without a
  "Scripting Tool Error".

## Publishing on renoise.com

Read `docs/publishing.md` before uploading to renoise.com, and before changing the bundle's
`README.md`, the manifest `<Description>`, `cover.png` or `thumbnail.png`.
