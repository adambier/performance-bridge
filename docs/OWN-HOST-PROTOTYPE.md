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
| 5 | Run 4's state restored, with Apple's AUDelay after Pigments, and the KeyLab's controls | 0 logged; still running when counted |

The longest cycle in runs 3 and 4 took 0.371 ms and 0.517 ms, of 1.333 ms available. Neither run had
a late cycle or a gap. Runs 1 and 2 left no closing count of cycles.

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
   - A state read took 15.5–21.0 ms in the five runs, with no overload in runs 2 to 5. Reading it on
     the main thread did not disturb the audio.
4. **Save and reopen: passed.** The same preset came back (seen). Pluck It, moved in run 3, and Timbre,
   moved in run 4, both came back where they had been left (seen; Timbre was saved at 0.646).
5. **The KeyLab mk3: passed.** Its controls moved Pigments, and its screen showed parameter names (seen).
   It did not show the preset's macro labels (seen), as in earlier tests without this host
   (`docs/ARTURIA.md`). Which path carried the controls, this tool's MIDI or Pigments' own
   connection to the KeyLab, was not separated.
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

## 4. Not tried

Several instruments at once, other instruments, more than one effect, effect names on knobs, MIX
mode with TotalMix FX in the same run, other sample rates and buffers, a long session, and
unplugging a device while playing. SysEx and clock from keyboards are not passed on.
