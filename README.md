# Flat Top

Flat Top is a mix and master assistant for [Renoise](https://www.renoise.com). It measures
your song, tells you what it finds, and proposes chains of native devices that fix it. You
see the plan before anything changes, and you can take it back.

The rules come from a collection of
[music production tips](https://gist.github.com/dac514/b8edec8dc61ffec787586380ef5074dc).
Flat Top needs no internet connection and no AI service. The repository is named `clippy`
after the idea that started it: a cheesy assistant, but for mixing.

The user guide is [`com.dac514.FlatTop.xrnx/README.md`](com.dac514.FlatTop.xrnx/README.md).

## How it works

```
Read     src/song_reader.lua   tracks, groups, device chains, instrument names
Guess    src/roles.lua         what each track is: kick, bass, vocal ...
Listen   src/listen.lua        render the master and each track, then measure (src/dsp/)
Plan     src/planner.lua       rules (src/rules/) + measurements -> a plan (src/plan.lua)
Show     src/ui.lua            the dialog, the spectrum and EQ curve, the mascot
Apply    src/apply.lua         the plan as native devices (src/devices.lua), and Take it back
Check    src/session.lua       render again and compare, and set the limiter to the target
```

Everything except the modules that touch Renoise is plain Lua with unit tests
(`just test`). The plan is plain data, so another planner can produce it later.

`dev/testsong.lua` builds a small song with known faults:
`just eval 'return require("dev.testsong").build()'`. Run it on an empty song only.

## What's in the box

This project was made from the [ReSlop](https://github.com/dac514/reslop) starter kit. The
rest of this page is the kit's guide to the tooling.

```
com.dac514.FlatTop.xrnx/   the tool: manifest.xml, main.lua, src/, dev/ (the bridge)
scripts/renoise.py    one small Python script that does all the chores below
justfile              short names for the chores, so you can type `just reload`
tests/                unit tests that run without Renoise (`just test`)
definitions/          the Renoise API, annotated, for the type checker and coding assistants
docs/                 setup steps and renoise.com rules, for your assistant
docs/renoise/         the Renoise scripting guide, offline
CLAUDE.md             the canonical briefing for Claude Code
UPGRADING.md          bring later kit fixes into a project made from an older ReSlop
.github/              instructions for GitHub Copilot and Copilot CLI
.github/workflows/    checks on every push; a release with the .xrnx on every tag
.vscode/              VS Code: recommended extensions (Lua, StyLua, just) and format on save
```

## Doing it by hand

If you would rather type the commands yourself, this is what the setup prompt
does for you.

Install five things: [just](https://github.com/casey/just) (runs the chores),
[StyLua](https://github.com/JohnnyMorganz/StyLua) (formats Lua),
[lua-language-server](https://github.com/LuaLS/lua-language-server) 3.13.6 or
newer (checks Lua against the Renoise API),
[LuaJIT](https://luajit.org/download.html) (runs the unit tests), and
[Python 3.8 or newer](https://www.python.org/downloads/) (runs the script; no
packages needed).

- macOS: `brew install just stylua lua-language-server luajit`
- Windows: `winget install Casey.Just JohnnyMorganz.StyLua LuaLS.lua-language-server Python.Python.3.13`
  and `scoop install luajit` (or work inside WSL and follow the Linux line)
- Fedora, Ubuntu, WSL: `just` and `luajit` from your package manager, StyLua and
  lua-language-server from their GitHub release archives, unpacked into `~/.local/bin`

Then:

```
just doctor      # lists what is missing and where to get it
just init com.yourname.ToolName "Tool Name" "Your Name [you@example.com]"
just install     # Renoise copies the tool into its Tools folder and loads it
just ping        # ok bridge at 127.0.0.1:18xxx, tool_id=com.yourname.ToolName ...
```

No `just` yet? Every recipe is a one-liner around the script, so
`python3 scripts/renoise.py doctor` works just as well.

## Day to day

```
just check          # formatting + type check against the Renoise API
just test           # unit tests under plain LuaJIT, no Renoise needed
just reload         # full reload: zip the tool and have Renoise reinstall it (about a second)
just reload-soft    # quicker: swap in src/ without restarting the tool
just eval 'return renoise.song().transport.bpm'
just eval 'APP.show_dialog()' && just views
just log            # prints and errors from inside the tool
just screenshot     # PNG of the Renoise window and any open dialog, into dist/
just package        # dist/<Id>.xrnx, ready to share (the dev bridge is left out)
```

To publish on renoise.com, upload `dist/<Id>.xrnx` at
[renoise.com/submit/tool](https://www.renoise.com/submit/tool). The tool page
shows your tool's `README.md`, plus a `cover.png` (600x350) and a
`thumbnail.png` (120x45) from the tool folder. `docs/publishing.md` lists the
site's other rules.

## How your assistant sees Renoise

Renoise has no command line, and `print` only reaches its Scripting Terminal.
So the kit ships a small **dev bridge** inside the tool (`dev/bridge.lua`): a
TCP server on `127.0.0.1` with its own port (shown by `just ping`), living in
the tool's own Lua state. It is loaded only while `dev/` exists and never
included by `just package`. The `scripts/renoise.py` CLI talks to the bridge:

- `eval` runs Lua with full access to the tool (`APP`, `renoise`, `io`), captures
  `print` output and returns values as text.
- `views` walks the dialog tree of every registered dialog, so layout and
  state can be verified without a screenshot.
- `reload` re-zips the tool and asks Renoise to reinstall it through the OSC
  server, giving a fresh Lua state in about a second; `reload --soft` swaps in
  `src/` in place instead.
- `log` keeps the last 500 prints and errors; `check` parses the sources with
  Renoise's own LuaJIT.

Renoise's OSC server is used only as a trigger (`/renoise/evaluate` →
`renoise.app():install_tool(zip)`), because it cannot send anything back.
Screenshots are best effort per OS: on X11 every Renoise window is captured,
so an open tool dialog lands in its own PNG; elsewhere you get the whole screen
(`spectacle`, `gnome-screenshot`, `grim`, `screencapture`, PowerShell).

## Upgrading

Projects created from ReSlop don't receive later kit updates automatically.
To bring a project up to date, ask your coding assistant:

> Check the latest upgrade instructions in
> [ReSlop's UPGRADING.md](https://github.com/dac514/reslop/blob/main/UPGRADING.md)
> and apply all updates relevant to this project. Preserve project-specific
> changes and verify the result.

## Platform notes

| | Linux | macOS | Windows (native) | WSL (Linux tools, Windows Renoise) |
|---|---|---|---|---|
| Tools folder | `~/.config/Renoise/V*/Scripts/Tools` | `~/Library/Preferences/Renoise/V*/Scripts/Tools` | `%APPDATA%\Renoise\V*\Scripts\Tools` | found via `powershell.exe $env:APPDATA` |
| `just install` | OSC, else symlink | OSC, else symlink | OSC, else copy (`--link` = junction) | OSC, else copy |
| Bridge bind | 127.0.0.1 | 127.0.0.1 | 127.0.0.1 | `0.0.0.0` + token (NAT mode cannot reach the host's loopback) |
| Screenshot | window or screen | screen | screen | screen via `powershell.exe` |

WSL: `just install` writes `dev/bind` (`0.0.0.0`) and `dev/.token` so the bridge
is reachable from the WSL network namespace and still refuses unauthenticated
peers; the client tries `127.0.0.1`, the default gateway and the resolv.conf
nameserver as hosts. With mirrored networking (`.wslconfig`), pass
`--loopback` to keep everything on localhost. Paths handed to Renoise are
converted with `wslpath -w`.

Environment overrides: `RENOISE_PREFS_DIR`, `RENOISE_VERSION`, `RENOISE_HOST`,
`RENOISE_DEV_PORT`, `RENOISE_OSC_PORT`.

## Credits and license

MIT. Bundles the MIT-licensed
[renoise/definitions](https://github.com/renoise/definitions) and guide pages from
[renoise/xrnx](https://github.com/renoise/xrnx); see the `UPSTREAM.md` files for
the exact commits.
