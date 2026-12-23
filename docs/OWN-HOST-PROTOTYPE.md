# Hosting an Arturia instrument in this project: a prototype

A working record of one session (2026-12-23), to be reviewed before any merge. The question was
whether Performance Bridge could host an instrument itself: load its Audio Unit, play it from a
keyboard through an audio interface, and drive the Roto-Control's PLUGIN mode directly, with no
DAW in between. It decides a route and is not a feature.

"Seen" and "heard" mark what Adam observed. Counts are from the runs' logs, taken by a script.
"Self-check" is `sbdev host Pigments --check`, which plays muted with nobody at the controls.

Not affiliated with or endorsed by Arturia, Melbourne Instruments, or RME.

## 1. What was run

- `sbdev host NAME` ([OwnHost.swift](../Sources/sbdev/OwnHost.swift)), with the pure driver
  `MacroPageDriver` ([MacroPageDriver.swift](../Sources/ArturiaRotoDriver/MacroPageDriver.swift)).
- Pigments 7.0.1 (Audio Unit), a Digiface AES at 48,000 Hz with a buffer of 64 samples (each cycle
  has been observed to render 64), a KeyLab 61 mk3, and a Roto-Control, on macOS 27.2.
- Performance Bridge and Bitwig Studio were closed.

| Run | What it was for | Overloads |
|---|---|---|
| 1 | Sound, then a preset change | 513, from a fault in the tool (section 3) |
| 2 | Sound, after the fix | 0 |
| 3 | The Roto-Control: labels, a preset change, knobs both ways | 0 in 157,826 cycles |
| 4 | Run 3's state restored | 0 in 118,242 cycles |
| 5 | Run 4's state restored, with Apple's AUDelay after Pigments, and the KeyLab's controls | 1 in 2,686,564 cycles, over about an hour |
| 6 | Xfer Records' Serum 2 (section 4) | 3 in about 12 minutes |

The longest cycle in runs 3 and 4 took 0.371 ms and 0.517 ms, of 1.333 ms available. Neither run had
a late cycle or a gap. Run 5's one overload, with one late cycle of 4.757 ms, came within 0.5 s of a
preset change, during several quick changes. Whether loading the preset or reading the state
caused it was not separated. Runs 1, 2, and 6 left no closing count of cycles.

## 2. The checks

1. **Sound: passed.** Pigments played from the KeyLab at 64 samples and sounded good (heard).
2. **MPE: not tried by hand**, since no MPE controller was at hand. The tool passes each channel
   message on as it arrives. In the self-check, notes, bend, pressure, and CC 74 on channels 2 and 3
   were passed on. Whether per-note expression sounds right is untested.
3. **The Roto-Control: passed.**
   - Knobs 1–4 showed the preset's labels for "Welcome" and, after one preset change, for "Hang Me
     Some Melodies" (seen). The new labels were sent 0.177 s after Pigments' notice of the change.
     In the self-check two changes took 0.145 s and 0.181 s.
   - The MENU screen showed "Pigments" and "Hang Me Some" (seen).
   - A knob moved its macro smoothly (seen, heard), and a macro dragged with the mouse moved its
     knob. Large moves were smooth and very small ones slightly ratcheted (seen). The cause was
     not looked for.
   - In run 5, sixteen more preset changes were shown 0.130–0.258 s after the notice.
   - A state read took 15.5–22.1 ms in the five runs.
4. **Save and reopen: passed.** The same preset came back (seen). Pluck It, moved in run 3, and Timbre,
   moved in run 4, both came back where they had been left (seen; Timbre was saved at 0.646).
5. **The KeyLab mk3: passed.** Its controls moved Pigments, and its screen showed parameter names (seen).
   It did not show the preset's macro labels (seen), as in earlier tests without this host
   (`docs/ARTURIA.md`). The tool passed on 2,269 control
   changes on channel 1 in that run. Whether those or Pigments' own connection to the KeyLab moved
   the controls was not separated.
6. **One effect: passed.** AUDelay's echoes were heard. Adam expects to want several effects in a
   chain. The prototype takes one.

## 3. What was learned

- **An overload listener must return at once.** Core Audio's audio thread was seen, in a sample of
  the running program, waiting for the listener's block. In run 1 the block ran on the main queue,
  so an overload at a preset change led to more, and the sound stopped (heard). The block now only
  counts, on a queue of its own.
- **Preset changes: use the PresentPreset notice.** Pigments 7.0.1 has been observed to send
  `kAudioUnitProperty_PresentPreset` at each preset change made in its window. At two such changes,
  134 and 169 parameters had new values, and the host's parameter observer was told of 1 and 0. So
  waiting for a burst of parameter changes, the plan before this session, misses them.
- **Setting a macro: schedule it.** Pigments took a value sent with `scheduleParameterBlock` (its
  text and its saved state followed). A value set with `AUParameter.value` or with
  `AudioUnitSetParameter` alone changed what the host read back and not the instrument.
- **Reading a macro: `AudioUnitGetParameter`.** It followed a preset change, and `AUParameter.value` did not.
- **Quitting.** Calling `exit` with the instrument still loaded ended in an abort in the clean-up that
  runs then. The tool leaves with `_exit` once the state is saved.

## 4. Another maker's instrument: Serum 2 (run 6)

Xfer Records' Serum 2, version 2.1.5, showing "DEMO" in its window (seen), in the same setup. Not
affiliated with or endorsed by Xfer Records. These are observations from one run and one self-check.

- **Loading.** It loaded with no change to the tool, since it has parameters named "Macro 1" to
  "Macro 8". The tool shows the first four. Adam noticed the other four missing, and all eight would fit
  the Roto-Control's page. The change made was to the names and the log: where the state holds no
  Arturia preset, the knobs show the names the plugin gives a host.
- **Sound.** It played from the KeyLab at 64 samples (heard), with 3 overloads. Two came 0.5 s and 2.2 s
  after a preset change, and the third 415 s after the last one.
- **Knobs.** The Roto-Control's knobs worked its macros, and a macro dragged with the mouse moved its
  knob (seen). Two macros of one preset had little effect, and the same little effect when turned in
  the plugin's window (heard). In a separate muted measurement, a scheduled change of its main
  volume changed the level of the sound.
- **Names.** The names it gives a host became the preset's own macro names at each of five preset
  changes. After the fifth, the four on the Roto-Control matched its window exactly (seen). They are in
  capitals, as in the window.
- **Notice.** It sent the preset-change notice Pigments sends, once at each of the five changes.
- **State.** Its keys that hold data are "Controller State" (354 bytes), "Processor State" (352 bytes), and
  "data" (20,988 bytes), the same sizes at every read. None of the four macro names was readable in
  the state. Saving and restoring was not tried. The constant size suggests that this demo's state
  may not carry the loaded preset (an inference).

So for this instrument the names need no reading of the state, while for Pigments they do.

## 5. Tests before the host is built into the app

### Without anyone at the controls (self-checks, muted, 48,000 Hz, 64 samples)

- **Eight macros.** An instrument with "Macro 1" to "Macro 8" gets all eight knobs. Pigments keeps four.
- **A separate process (`--separate`).** macOS loaded Pigments in a process of its own
  (`AUHostingServiceXPC_arrow`) when asked, and in the tool's process otherwise.
  `AUAudioUnit.isLoadedInProcess` says which. Two runs each way, alternating:

  | | In the tool's process | In a separate process |
  |---|---|---|
  | Average cycle, of 1.333 ms | 0.034, 0.035 ms | 0.035, 0.037 ms |
  | Longest cycle | 0.480, 0.341 ms | 0.215, 0.314 ms |
  | Overloads, late cycles, gaps | 0 | 0 |
  | State read, median | 19.5, 20.2 ms | 23.0, 22.0 ms |
  | Setting a macro | followed by its text and state | the same |

  The preset notice crosses to the tool too, as run 11 showed. The self-check could not show it: its
  simulated click does not reach another process's window, and restoring a state gives no notice
  either way.
- **Ending that process.** The tool kept running, twice, with silence from the instrument. The macros'
  texts came back empty and the state was no longer given. macOS's notice of an ended Audio Unit had
  not come when the self-checks ended, about 5 s later; in run 11 it came after 10 s. Watching the process
  itself told the tool at once. One of the two runs had one overload (7.485 ms) after it.
- **Other Arturia instruments (`--look`).** Each of the nine loaded, and each one's state held a preset
  that the existing reader understands, with a name. The labels are those of the preset each opens with, so
  "none" does not show that the instrument never has them.

  | Instrument | Macro labels | Macro parameters |
  |---|---|---|
  | Jup-8000 V 1.0.1 | yes | "Macro 1" to "Macro 4" |
  | Memory V 1.0.0 | none | "Macro1" to "Macro4" |
  | Pure LoFi 1.0.1 | yes | "Macro1" to "Macro4" |
  | Pure SUB 1.0.1 | yes | "Macro 1" to "Macro 4" |
  | SEM V3 3.0.1 | yes | "Macro1" to "Macro4" |
  | Synthx V 1.0.7 | yes | "Macro1" to "Macro4" |
  | CZ V 1.9.4 | none | "Macro 1" to "Macro 4" |
  | DX7 V 1.13.4 | none | "Macro 1" to "Macro 4" |
  | MiniFreak V 5.1.2 | none | "Macro 1" and "Macro 2", each twice |
- **An output pair (`--outputs 3-4`).** The device's 16 outputs were mapped to that pair only, read back
  from the output unit.
- **Two instruments in one copy (`--second`).** Pigments and Serum 2 together: average cycle 0.041 ms,
  longest 0.815 ms, no overload.

### At the controls (runs 7 to 13, 2026-12-23, 48,000 Hz, 64 samples)

| Run | What it was for | Overloads | Average cycle | Longest cycle |
|---|---|---|---|---|
| 7 | Serum 2, full version | 0 in 84,059 cycles | 0.039 ms | 0.953 ms |
| 9 | Run 7's state restored | 0 in 107,327 | 0.049 ms | 1.219 ms |
| 10 | Pigments through the app's port | 2 in 58,238 | 0.026 ms | 3.263 ms |
| 11 | Pigments in a separate process | 2 in 298,952 | 0.019 ms (silent for about the last half) | 3.746 ms |
| 12a | Pigments on outputs 1/2, beside 12b | 0 in 150,876 | 0.016 ms | 0.220 ms |
| 12b | Serum 2 on outputs 3/4, beside 12a | 0 in 146,559 | 0.056 ms | 0.787 ms |
| 13 | Both in one copy | 0 in 131,392 | 0.060 ms | 0.743 ms |

Averages include the time between notes. Run 8 stopped at once, from a fault in the tool: it looked for "Macro 1"
after restoring the state, and the macros had the preset's own names by then. It now looks first. The
tool also printed out-of-date texts for Serum 2's macros after a preset change, now fixed.

1. **Serum 2, full version (2.1.5): passed.**
   - "DEMO" is gone from its window (seen). All eight knobs were in use. The empty first preset showed
     "Macro 1" to "Macro 8", and a named preset's eight names matched the window (seen).
   - Its state now changes size with the preset: "Processor State" from 1,258 to 10,189 bytes over
     run 7's presets, where the demo's never changed.
   - After saving and reopening, the eight names were back (log), and knob 8 stood at 4 o'clock (seen), its
     saved 0.891. Whether the patch sounded the same was not stated.
2. **Beside the app: passed.** A debug build of the app from this branch ran with `--bitwig --log-relay`,
   and the tool with `--roto "Performance Bridge"`.
   - MIX mode controlled TotalMix FX before and after the tool started (seen).
   - PLUGIN mode showed Pigments' macro names, the knobs worked both ways, and a preset change was
     followed (seen).
   - With the tool gone, the app logged that nothing answered, PLUGIN mode's screens were blank, and
     MIX mode worked again (seen).
   - The relay does not tell the program on its port when the Roto-Control leaves PLUGIN mode, so
     the tool went on believing that it was in PLUGIN mode. Going back to PLUGIN mode while the tool still
     ran was not tried.
   - Of the 2 overloads, one came 1.2 s after a preset change and one with no preset change near it.
3. **A separate process, by ear: passed.** Sound, window, knobs, and ten preset notices worked as in the
   tool's own process (seen, heard). New names were shown 0.117–0.149 s after the notice. One overload came at a
   quick preset change. The other came when the process was ended by hand: the sound went silent (heard),
   the tool kept running, and the knobs kept the last preset's names (seen). A finished host has to
   show that the instrument is gone. What the window showed then was not checked.
4. **Two instruments: passed.** As two copies, each showed on its own software playback channel in
   TotalMix FX (seen), and both sounded clean, as did both in one copy (heard). In one copy they render one after
   the other, so their times add up.
5. **A longer run: not done.** Adam had no time for it. Neither 15 minutes at 64 samples nor 5 minutes at 128
   was run. The nearest is run 5: Pigments and AUDelay, about an hour, 1 overload, not all of it played.

## 6. Not tried

Several instruments at once, instruments other than these two, more than one effect, effect names on knobs, MIX
mode with TotalMix FX in the same run, other sample rates and buffers, a long session of steady playing, and
unplugging a device while playing. SysEx and clock from keyboards are not passed on.
