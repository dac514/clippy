# Flat Top

Flat Top is a mix and master assistant for Renoise. It measures your song, tells you what it
finds, and proposes chains of native devices that fix it. You see the plan before anything
changes, and you can take it back.

The rules come from a collection of
[music production tips](https://gist.github.com/dac514/b8edec8dc61ffec787586380ef5074dc):
where to cut or boost on each instrument, drum compression, and what makes a mix muddy, boxy
or harsh. Flat Top needs no internet connection and no AI service.

Flat Top is also the mascot. It is a sine wave with clipped peaks. Its shape shows the state
of your mix: a flat top when all is calm, a smooth wave when it is happy, and a red square
wave when your master clips.

## How to use it

1. Open **Tools > Flat Top...**. The same entry is in the context menus of the mixer and of
   the DSP chain.
2. Press **Listen**. Flat Top renders the song, then each track with solo, and measures the
   files. Renoise is busy while it renders.
3. Read the plan. Select a track on the left. On the right you see its role, its device
   chain after Apply, its spectrum with the EQ curve on top, and the list of moves.
4. Tick or untick moves. Then press **Apply**.
5. Press **Check**. Flat Top renders again and shows the measured change next to each move.
   On the master it adjusts the limiter until the loudness is on target.
6. Press **A/B** to bypass all of Flat Top's devices and compare by ear.
7. Press **Take it back** to restore the state before the last Apply.

## Faults, wishes and complaints

- A **fault** is something that a measurement proves. Examples are rumble below a vocal, a
  ringing peak in a snare, a bass that is not centred, and a master that clips. Fault moves
  are ticked for you. Each one says what was measured.
- A **wish** is a matter of taste, such as fuller, more attack or brighter. Wishes are not
  ticked. A boost is greyed out when the track has almost nothing at that frequency, because
  boosting it would only add hiss.
- A **complaint** is what you tell Flat Top. The buttons under the speech bubble are the
  rows of the tips' problem table: Muddy, Boxy, Harsh, Vocals buried and so on. You can also
  type a sentence such as "the kick has no punch" and press Enter. Flat Top matches words
  against the same table. It does not understand free conversation.

Before Listen, the plan holds only filters, by the book. Cuts wait for a measurement, and
boosts are not offered.

## Roles

The rules depend on what a track is. Flat Top guesses the role from the track name, then
from the names of the instruments and samples that the track plays, then from the spectrum.
A weak guess is marked with **?** in the track list, and Flat Top asks you. You can set the
role of any track yourself.

## Settings

- **How bold** scales every cut and boost: Gentle is 60%, By the book is 100%, Bold is 140%.
- **Loudness** is the target for the master: Streaming (-14 LUFS), Loud (-9 LUFS) or Dynamic
  (-18 LUFS). The peak ceiling is -1 dB.
- **Reference track**: choose a finished song that you like, as a WAV file or as the
  selected sample. Flat Top then matches the tone of the master to it with up to six broad
  EQ bands, and uses its loudness as the target.
- **Whole song / Current pattern** sets what Listen and Check render.

The loudness and reference rules are Flat Top's own. They are not in the tips.

## What Flat Top does to your song

- It inserts native devices only: EQ 10, Digital Filter, Bus Compressor, Stereo Expander,
  Reverb, DC Offset, Gainer and Maximizer.
- Its devices have names that start with **FT**, for example "FT EQ".
- It never changes or deletes your own devices. It adds its devices at the end of a chain,
  before any send device at the end.
- A second Apply updates its devices. It does not add copies.
- To remove everything, untick all moves and press Apply.
- **Take it back** uses Flat Top's own record of its devices. It does not depend on
  Renoise's undo history.
- During Listen and Check, Flat Top solos tracks and bypasses its own devices. It restores
  the mute states afterwards, also when you press **Stop**.

## Limits

- Flat Top cannot hear a live signal. It only hears what Listen renders.
- It can prove faults. It cannot judge taste, and it cannot fix an arrangement.
- Renoise has no native de-esser or dynamic EQ, so a problem that comes and goes gets a
  fixed cut.
- Send tracks are not measured, because a soloed send still carries the tracks that feed
  it. They get rules by the book.
- A track that you muted is not measured.
- Your own devices on a group or on the master colour the measurement of the tracks that
  run through them.
- A drum kit on a single track gets the rules for a drum group.
- The numbers are starting points. Trust your ears.

## Install

Drag `com.dac514.FlatTop.xrnx` onto Renoise, or copy this folder into the `Scripts/Tools`
folder of your Renoise preferences directory. Flat Top needs Renoise 3.5 or newer.
