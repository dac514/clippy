# Clippy

Clippy is a mix and master assistant for Renoise. It listens to your song, tells you what
it finds, and shows a plan of native devices that fix it. You see the plan before anything
changes, and you can take it back.

[Watch the two-minute demo on YouTube](https://youtu.be/7po10GUJrb8).

Clippy knows where to cut or boost on each kind of instrument, how to compress drums, and
what makes a mix muddy, boxy or harsh. It needs no internet connection and no AI service.

Clippy is also the mascot: a level meter with a face. Its needle and its colour show the
state of your mix. It is green and calm when all is well. It is red, with the needle at the
end of the scale, when your master clips. That is where the name comes from.

## How to use it

Open **Tools > Clippy...**. The same entry is in the context menus of the mixer and of the
DSP chain. The top of the dialog shows three steps, and the orange button is always the next
thing to do.

1. **Listen.** Press **Listen to my song**. Clippy plays the song to itself, then each
   track alone, and measures them. The plan lights up the track that it is listening to.
   Nothing in your song changes.
2. **Review and apply.** The plan shows every track with its chain of devices. Grey blocks
   are your devices. Orange blocks with a dashed edge are the devices that Clippy would
   add. Click a track to see its spectrum, the changes and the reason for each change.
   Untick a change that you do not want. Then press **Apply the plan**.
3. **Check.** Press **Check the result**. Clippy listens again and measures what changed.
   On the master it sets the limiter until the loudness is on target. For that it may
   listen to the whole mix up to three more times, but not to the single tracks.

After Apply you also have these buttons:

- **Hear it without Clippy** switches all of its devices off, so that you can compare by
  ear. The same button switches them on again. The button with the same name next to the
  track name does this for the selected track only.
- **Take it back** puts its devices back as they were before the last Apply.
- **Listen again** measures the song again, for example after you changed it. Clippy
  switches its own devices off for that, so it finds the same faults as before. It tells you
  how many of them it has taken care of already, and which tracks need something new.

## The plan

Each row is one track. The signal runs from left to right, through the blocks, to the name
at the end of the row. That name is the group or the master that the track feeds.

- A grey block is one or more of your own devices. Clippy leaves them alone.
- An orange block with a dashed edge is not in your song yet. It is a new device, or a
  device that gets other settings. Press the orange button to apply it.
- A solid orange block is one of Clippy's devices that is in the song, up to date.
- An orange block with a grey picture holds settings that you changed in Renoise.
- A red block with a cross is one of its devices that the next Apply removes.

The small picture in a block shows what the device does. The EQ and the high-pass show
their real curve.

When a track gets many devices, its blocks get smaller so that all of them fit. First the
second line gets shorter, then it goes, and in the end only the pictures stay. Click the
track to read the full list under the plan.

### Hear one track

Point at a row, and an **S** shows at its end. Click it to solo the track. The S turns blue,
and another click ends the solo. The tracks that you muted are still muted afterwards. The
Space key starts and stops the song while the dialog has the focus.

## Your own changes to Clippy's devices

Clippy's devices are normal Renoise devices, so change them as you like. Clippy notices it
and keeps what you did.

- **You change a setting.** Your value replaces Clippy's in the plan. The spectrum shows
  your EQ, and Clippy's proposal stays as a thin dashed line.
- **You use a free band of a Clippy EQ.** It shows up in the list of changes as "Yours".
- **You delete a device.** Its changes are unticked, and Clippy does not put it back.

The next Apply writes only what is new. Your settings stay, also when you change the
strength or pick another problem. When you set the limiter yourself, **Check the result**
measures the loudness and leaves the limiter alone.

The round arrow next to a change goes back to what Clippy proposed. Like every change of
the plan, it reaches the song when you press the orange button.

Clippy stores these choices in the song file when you save the song, together with the level
that Check found. After you reopen it, Clippy still knows what is yours. It has to listen
again, because it does not store the measurements. In a song from Clippy 1.00 there are no
such notes, so all of Clippy's devices in it count as yours.

## Faults, wishes and what you hear

- A **fault** is something that a measurement proves. Examples are rumble below a vocal, a
  ringing peak in a snare, a bass that is not centred, and a master that clips. Clippy
  puts the fix into the plan and says what it measured.
- A **wish** is a matter of taste, such as fuller, more attack or brighter. Clippy never
  adds a wish by itself. Click a track and pick one from **Add to this track...** under
  its list of changes. A boost is not offered when the track has almost nothing at that
  frequency, because boosting it would only add hiss.
- When the **whole mix** still sounds wrong, pick a problem next to **Something sounds
  wrong in the mix?**, such as Muddy, Boxy, Harsh or Vocals buried. Clippy adds the usual
  fixes to the plan, on every track that they fit. Each problem that you picked has a
  colour. Its name shows next to the list, and a dot in the same colour marks every block
  and every change that it is behind. Click the name to go through the tracks that it
  changed. Pick the problem again in the list to take it out.
- When **one track** is the problem, click the track. **Add to this track...** also holds
  "This track is lost in the mix" and "This track is too bright".

## What a track is

The rules depend on what a track is: a kick, a bass, a vocal and so on. Clippy reads this
from the track name, then from the names of the instruments and samples that the track
plays. When the names give no hint, the track gets the general rules. There are only a few
of those, so such a track often has nothing in the plan.

The plan marks these tracks with a yellow question mark. Sometimes the spectrum suggests what
a track is, and the mark holds a guess, such as **Bass?**. A guess changes nothing until you
confirm it. Click the track and set what it is.

The first entry of that list is Clippy's own choice, marked **(automatic)**. Pick it to
undo your choice.

A group is a plain group, or a drum group when its members are drums. You can also set a
group to an instrument. That fits a group of layers of one instrument, such as two basses
or three takes of a vocal.

## Settings

The **Settings** button at the bottom opens them.

- **Strength** scales every cut and boost: Gentle is 60%, Normal is 100%, Bold is 140%.
- **Loudness** is the target for the master: Streaming (-14 LUFS), Loud (-9 LUFS) or Dynamic
  (-18 LUFS). The peak ceiling is -1 dB, also
  when your master fader is above 0 dB.
- **Listen to** sets what Clippy plays when it listens.
  - **The busiest part** is about 30 seconds in a row in which the most tracks play. Clippy
    finds it, marks it in the pattern sequencer and names it in its report. A track that
    plays only in other parts of the song is not measured.
  - **The whole song** is the most complete, and it takes the longest.
  - **The current pattern** is the fastest. Pick a pattern in which most tracks play.
- **Reference track**: choose a finished song that you like, as a WAV file or as the
  selected sample. Clippy then matches the tone of the master to it with up to six broad
  EQ bands, and uses its loudness as the target.

## What Clippy does to your song

- It inserts native devices only: EQ 10, Digital Filter, Bus Compressor, Stereo Expander,
  Reverb, DC Offset, Gainer and Maximizer.
- Its devices have names that start with **Clippy**, for example "Clippy EQ". When you
  rename one or make a copy of it, that device is yours.
- It never changes or deletes your own devices. It adds its devices at the end of a chain,
  before any send device at the end.
- A second Apply updates its devices. It does not add copies. It leaves alone what you
  changed, what you automated and what you switched off.
- When you save the song, it stores a few kilobytes of notes in the song file.
- **Take it back** uses Clippy's own record of its devices, and puts each one back in its
  place in the chain. It does not depend on Renoise's undo history.
- When Clippy finds its devices in a song that you open later, it offers **Remove my
  devices**.
- Before it listens, Clippy switches solo off, as the solo button would. While it listens,
  it solos one track after the other and switches its own devices off. It restores the mute
  states and your place in the song afterwards, also when you press **Stop**.

## Limits

- Clippy cannot hear a live signal. It only hears what it renders.
- Renoise freezes its window for a moment around every render, so the dialog stalls between
  two tracks while Clippy listens. Tracks that hold no notes in the part that it listens to
  are not rendered, which saves time. **Listen to: the busiest part** is much faster than
  the whole song.
- It can prove faults. It cannot judge taste, and it cannot fix an arrangement.
- Renoise has no native de-esser or dynamic EQ, so a problem that comes and goes gets a
  fixed cut.
- Send tracks are not measured, because a soloed send still carries the tracks that feed
  it. They only get standard filters.
- A track that you muted is not measured. A track without notes counts as silent and is
  not rendered. Songs with plugin instruments are the exception: a plugin can send sound to
  a track without notes, so Clippy renders every track there.
- Your own devices on a group or on the master colour the measurement of the tracks that
  run through them.
- A drum kit on a single track gets the rules for a drum group.
- The numbers are starting points. Trust your ears.

## Install

Drag `com.dac514.Clippy.xrnx` onto Renoise, or copy this folder into the `Scripts/Tools`
folder of your Renoise preferences directory. Clippy needs Renoise 3.5 or newer.
