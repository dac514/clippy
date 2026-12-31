# Clippy

> It looks like your master is clipping.

Clippy is a mix and master assistant for [Renoise](https://www.renoise.com). It listens to
your song, tells you what it finds, and shows a plan of native devices that fix it. You see
the plan before anything changes, and you can take it back.

[Watch the two-minute demo on YouTube](https://youtu.be/7po10GUJrb8).

![Clippy shows its plan for a song whose master clips](docs/images/plan.png)

## The idea

Clippy started as a list of mixing and mastering tips, collected over many years: where to
cut on a kick, what makes a mix muddy, how to set a compressor on a snare. The list is
[public](https://gist.github.com/dac514/b8edec8dc61ffec787586380ef5074dc), but a list does
not listen to your song.

So Clippy does. It carries the tips as a rule book, adds rules for loudness, and measures
the song before it suggests anything. It needs no internet connection and no AI service.

The name is a pun. It is an assistant like the paper clip in old office software, for audio
that clips.

## What it does

The dialog shows three steps, and one orange button is always the next thing to do.

1. **Listen.** Clippy renders each track alone and measures it: the spectrum, the loudness,
   the peaks and the stereo image.
2. **Review and apply.** The plan shows every track with its chain of devices. Clippy adds
   a fix only where a measurement proves a fault, and it says what it measured. Click a
   track to see its spectrum and the planned EQ curve.
3. **Check.** Clippy listens again and compares. On the master it sets the level until the
   loudness is on target.

![After Check: the user changed the EQ on the snare, and dots show which problem each change is for](docs/images/track.png)

Clippy also takes orders. Tell it that the mix is muddy and it adds the usual cuts. Tell it
that the kick needs more attack and it adds that boost. Matters of taste are yours, so it
never adds them by itself.

What it puts into your song are plain Renoise devices, such as EQ 10 and Maximizer, with
names that start with "Clippy". It never touches your own devices, and **Take it back**
removes its own.

You stay in charge of the mix. Change or delete any of its devices in Renoise, and Clippy
takes that into the plan and keeps it. One click brings its own proposal back.

The user guide is in [`com.dac514.Clippy.xrnx/README.md`](com.dac514.Clippy.xrnx/README.md).

## Install

Clippy needs Renoise 3.5 or newer.

- Download `com.dac514.Clippy.xrnx` from the
  [releases page](https://github.com/dac514/clippy/releases) and drag it onto the Renoise
  window.
- Or build it from this repository with `just package`. The file lands in `dist/`.

Then open **Tools > Clippy...**.

## Change the rules

Clippy's advice is data, in two small Lua files that read almost like a table. You can
change a number, add a rule, or teach Clippy a new kind of track.

[`docs/rules.md`](docs/rules.md) shows how, with a recipe for each case. A test reads every
rule and says in plain words what is missing. If you use Claude Code, this prompt is enough
to start:

> Read `docs/rules.md`. Add a wish for hi-hats: more air, a gentle boost at 12 kHz.

## How it is built

Clippy works in eight steps, and each step has its own module in
`com.dac514.Clippy.xrnx/src/`.

| Step | Module | What it does |
|---|---|---|
| Read | `song_reader.lua` | Reads the tracks, the groups, the device chains and the instrument names. |
| Guess | `roles.lua` | Works out what each track is: a kick, a bass, a vocal. |
| Listen | `listen.lua`, `dsp/` | Renders the master and each track, then measures the files. |
| Plan | `planner.lua`, `rules/` | Turns rules and measurements into a plan, which is plain data. |
| Show | `ui.lua`, `board.lua`, `flow.lua` | Draws the dialog: the steps, the mascot, the plan and the spectrum. |
| Apply | `apply.lua`, `devices.lua` | Turns the plan into native devices, and takes them back. |
| Follow | `hand.lua`, `notes.lua` | Takes the user's own changes into the plan, and remembers them in the song file. |
| Check | `session.lua` | Renders again, compares, and sets the level to the target. |

Only a few modules touch Renoise. The rest is plain Lua with unit tests, so the audio maths
and the rules can be tested without Renoise running.

## Work on it

This project was made with the [ReSlop](https://github.com/dac514/reslop) starter kit. The
kit gives a coding assistant eyes and hands inside the running Renoise: it can reload the
tool, run Lua in it, read the dialog and take screenshots.

```
just doctor         # lists what is missing on your machine, and where to get it
just install        # Renoise copies the tool into its Tools folder and loads it
just check          # formatting and types, checked against the Renoise API
just test           # unit tests under plain LuaJIT, without Renoise
just reload         # Renoise reinstalls the tool, in about a second
just eval 'APP.show_dialog()'
just screenshot     # a PNG of the Renoise window and of the dialog, in dist/
just package        # dist/com.dac514.Clippy.xrnx, ready to share
```

- [`CLAUDE.md`](CLAUDE.md) is the briefing for Claude Code: the design rules, the commands
  and what was learned about Renoise along the way.
- [`docs/setup.md`](docs/setup.md) sets up a fresh machine.
- [`docs/publishing.md`](docs/publishing.md) lists the rules of renoise.com.
- The [ReSlop README](https://github.com/dac514/reslop#readme) explains the tooling in
  full, including Windows, macOS and WSL.

## Limits

- Clippy hears only what it renders. It cannot hear a live signal.
- It can prove faults. It cannot judge taste, and it cannot fix an arrangement.
- Renoise freezes for a moment around every render, so the dialog stalls between two tracks
  while Clippy listens.
- It was built and tested on Linux.

The user guide lists the rest.

## Credits and license

MIT. The repository bundles the MIT-licensed
[renoise/definitions](https://github.com/renoise/definitions) and guide pages from
[renoise/xrnx](https://github.com/renoise/xrnx). The `UPSTREAM.md` files name the exact
commits.
