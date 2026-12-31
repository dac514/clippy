# Clippy's rule book

Clippy's advice is data. It lives in two small Lua files that read almost like a table.
You can change a number, add a rule, or teach Clippy a new kind of track, without touching
the rest of the tool.

This page shows how. It is written for people and for coding assistants. If you use Claude
Code, start with: "Read `docs/rules.md`, then add this rule for me." Some prompts that work
are at the end.

## Where the rules live

| File | What it holds |
|---|---|
| `src/rules/mix.lua` | The rules for each kind of track, a few rules that fit any track, and the list of problems. |
| `src/rules/master.lua` | The loudness targets, the peak ceiling and the DC check for the master. |
| `src/roles.lua` | The words in a track name that tell Clippy what a track is. |
| `tests/rules_test.lua` | Checks that every rule is complete. It runs with `just test`. |

All paths are inside `com.dac514.Clippy.xrnx/`, except the tests.

## Faults and wishes

Every rule is one of two kinds, and the difference matters.

- A **fault** is something that a measurement can prove, such as rumble under a snare.
  Clippy puts the fix into the plan by itself, and tells the user what it measured.
- A **wish** is a matter of taste, such as more attack on a kick. Clippy never adds a wish
  by itself. The user picks it from a list.

So before you add a rule, ask one question. Can a measurement show that something is wrong?
If yes, it is a fault. If the answer is "it depends on the song", it is a wish.

## What a rule looks like

This is the rule for a ringing snare:

```lua
{
  id = "sharp",                  -- unique among the rules of this kind of track
  label = "Sharp peak",          -- shown in the dialog, so keep it short
  kind = "fault",
  shape = "bell",                -- what the device does
  detect = "peak",               -- how a measurement proves the fault
  threshold = 8,                 -- the peak must stand 8 dB above its surroundings
  range = { 800, 1250 },         -- where to look, in Hz
  freq = 1000,                   -- the frequency to use when nothing was measured
  gain = -3,                     -- dB at normal strength
  q = 4,
  text = "Sharp peak: cut at 1 kHz.",  -- the reason, shown to the user
}
```

A wish is shorter, so it has a helper. The arguments are the id, the label, the frequency,
the gain, the Q and the reason:

```lua
wish("attack", "More attack", 3000, 3, 1.4, "Boost 3 kHz with a Q of 1.4.")
```

A wish can search a range too. Then Clippy boosts where the track is strongest in that
range:

```lua
wish("fuller", "Fuller", 60, 3, 1.4, "Boost 60 Hz with a Q of 1.4.", { range = { 40, 80 } })
```

### The shapes

| `shape` | Device in Renoise | Fields it uses |
|---|---|---|
| `bell` | One band of the EQ 10 | `freq`, `gain`, `q`, and `range` if you like |
| `low_shelf`, `high_shelf` | The first or the last band of the EQ 10 | `freq`, `gain` |
| `highpass` | Digital Filter | `freq` |
| `compressor` | Bus Compressor | `ratio`, `attack_ms`, `release_ms` |
| `reverb` | Reverb | `room` from 0 to 1, `wet_db` |
| `mono` | Stereo Expander, set to mono | none |

### How a fault is detected

A fault needs `detect` and `threshold`. This table says what the threshold means.

| `detect` | The fault is there when | `threshold` |
|---|---|---|
| `excess` | The range is louder than the ranges on both sides of it. | How many dB louder. The mud rules use 3. |
| `peak` | A narrow peak in the range stands above what is around it. | How many dB above. The snare rule uses 8. |
| `low` | There is sound below `freq`. This is for high-pass rules. | The level of that sound against the whole track, in dB. With -35, the rule fires when the low end is less than 35 dB under the track. |
| `stereo` | Left and right differ below 150 Hz. | The lowest agreement that is still fine, from 0 to 1. The bass rule uses 0.7. |

The planner sets the exact frequency and the size of a cut from the measurement. `gain`
is the size that Clippy uses when nothing was measured. A measured cut is never deeper than
6 dB, also at Bold strength. Add `max_cut = 4` to a rule to make that limit 4 dB.

A high-pass rule can also have `book = true`. Then Clippy applies it without a measurement,
for example on a send track, which it cannot measure.

### Drums and pitched tracks

On drums, a narrow peak is a resonance, and Clippy cuts it with a narrow band. On any other
track, a narrow peak is usually a note that somebody played. So Clippy looks at a smoothed
spectrum there, and an `excess` rule never becomes a narrow cut. You do not set this in a
rule. It follows from the kind of track.

## Recipes

### Change a number

Open `src/rules/mix.lua`, find the kind of track, and change the number. The reason in
`text` is shown to the user, so change it too when the number is in it.

### Add a wish

Add one line to the `rules` list of the kind of track:

```lua
wish("air", "More air", 12000, 2, 1.0, "A gentle boost at 12 kHz adds air.")
```

It then shows up in the list "Add to this track..." for tracks of that kind.

### Add a fault

Add a table with `kind = "fault"`, as in the snare example above. Choose the `detect` that
fits, and start with a careful threshold. A fault that fires too easily puts changes into
the plan that nobody asked for.

### Add a kind of track

1. In `src/rules/mix.lua`, add an entry to `M.roles` with a `label`, a `section` and its
   `rules`.
2. Add its id to `M.role_order`. That list sets the order in the dialog.
3. In `src/roles.lua`, add the words that name it to `KEYWORDS`. The first entry that
   matches wins, so put a specific kind before a general one.
4. If it is a drum, add it to `DRUM_ROLES` in the same file.

### Add a problem to "Something sounds wrong in the mix?"

Add an entry to `M.problems` in `src/rules/mix.lua`:

```lua
{
  id = "honky",
  label = "Honky",
  scope = "mix",                        -- "track" puts it in the track's own list
  text = "Cut around 1 kHz on guitars and pianos.",
  remedies = {                          -- which rules to switch on, for which kind of track
    guitar = { "honk" },
    piano = { "honk" },
  },
}
```

The dialog gives each picked problem a colour and marks what it changed, so there is
nothing to do for that. Each id under `remedies` must be a rule of that kind of track. A problem can also name
rules from `M.generic`, which fit any track, with `generic = { "boxy" }`.

### Add a loudness target

Add a line to `M.targets` in `src/rules/master.lua`. The dialog lists it by itself.

```lua
{ id = "club", label = "Club, -8 LUFS", lufs = -8 },
```

## Check your change

1. Run `just test`. The file `tests/rules_test.lua` reads every rule and says in plain
   words what is missing or wrong, for example "role snare: fault sharp says how it is
   measured".
2. Add a test for a new fault in `tests/planner_test.lua`. The tests there build a spectrum
   with a bump or a peak in it and check that the right move comes out. Copy one that is
   close to your rule.
3. Try it in Renoise. `just reload`, open Clippy, and press **Listen to my song**.
   `just eval 'return require("dev.testsong").build()'` turns an empty song into a small
   test song with known faults.
4. For a new fault, press **Apply the plan** and then **Check the result**. Check compares
   what was measured with what was planned, which is the real proof that the rule works.

## House rules

- **A fault needs evidence.** If no measurement can prove it, make it a wish.
- **Numbers are starting points.** Say in a comment where a number comes from when it is
  your own reading of a general tip.
- **Keep labels short.** One or two words. They show in a narrow list and in the plan.
- **Write the reason as a sentence.** The user reads `text` as Clippy's explanation.
- **The tool stands alone.** Do not name a book, a site or a person in a text that the
  user sees.

## Prompts for Claude Code

These work as they are, from the root of the repository:

- "Read `docs/rules.md`. Add a wish for hi-hats: more air, a gentle boost at 12 kHz."
- "Read `docs/rules.md`. The mud cut on guitars is too strong for me. Make it at most 4 dB."
- "Read `docs/rules.md`. Add a kind of track for brass sections, with these rules: ..."
- "Read `docs/rules.md`. Add a loudness target for club music at -8 LUFS."

Claude will change the data, run the tests, reload the tool in Renoise and show you the
plan.
