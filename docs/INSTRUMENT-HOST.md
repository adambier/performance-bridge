# The instrument host: what was built, and what it relies on

Performance Bridge can load one software instrument (an Audio Unit) itself, play it from MIDI
keyboards through an audio interface, and put its macros on the Roto-Control's PLUGIN mode, while
MIX mode stays on TotalMix FX. This is stage A of three. The feature is hidden unless it is turned on
(section 1).

Performance Bridge is not affiliated with or endorsed by the makers of the instruments named here
(Arturia, Xfer Records), Melbourne Instruments, or RME.

**How sure each statement is.** A statement about this project's own code needs no footnote. A
statement about what macOS or a plugin does carries one: a prototype's runs,[^prototype] or this
library's checks.[^check] Each was seen with the versions named there and may differ in others.
Inferences are called inferences.

**Status (2026-12-23).** Built, and run once with a Roto-Control and a KeyLab 61 mk3 (section 6). The
longer runs in section 7 have not been done.

## 1. Turning it on

```bash
defaults write org.biers.performancebridge showsInstruments -bool true
```

Quit and reopen the app afterward. `-bool false` turns it off. With it off, there is no Instruments
tab, no menu item, no virtual MIDI port (unless `--daw` is given), and no instrument.

With it on, the menu has an Instrument submenu and Host Instruments, and Settings has
an Instruments tab. Every setting there takes effect at once:

- **Host instruments** (who has PLUGIN mode), a checkbox, on by default. It is in the menu too. The instrument
  is loaded and the audio device opened only while it is on. While it is off, a program on the virtual
  port "Performance Bridge" can have PLUGIN mode, as with `--daw`.
- **Instrument,** from a menu with the last five chosen and a submenu for each maker, with a button that
  shows its window, or loads it when it isn't loaded.
- **Output device, output channels, and buffer size.** A device that goes away is looked for every 2 s.
- **Restart Audio.** Stops the app's audio and starts it again, for sound that is wrong while the audio
  still counts as running. The instrument stays loaded as it is.
- **MIDI Inputs.** Every MIDI source plays, also one connected later, except those turned off here. The
  Roto-Control's ports, the app's own port, and the port of the hardware controller in use are never
  offered.

## 2. How it is put together

| Part | What it does |
|---|---|
| `InstrumentPlayer` | Loads the Audio Unit, watches its process, reads its state, and shows its window |
| `InstrumentAudio`, `AudioOutputs` | The audio engine on a chosen device and pair of outputs, and the counts of overloads, late cycles, and gaps |
| `KeyboardInput`, `KeyboardMessages` | MIDI from the keyboards; channel messages only, so no clock and no SysEx |
| `HostedMacros` | The macros' values, texts, and names |
| `MacroPageDriver` | The Roto-Control's PLUGIN page (pure) |
| `InstrumentNames`, `InstrumentSetup` | Names from a state; the saved setup, its file, and when to save (pure) |
| `RotoSession` (in `BridgeEngine`) | Which of the two owners has PLUGIN mode |
| `InstrumentController` (in the app) | Connects the player, the file, and the engine |

The pure parts are tested on every platform. The rest is a placeholder outside macOS.

**PLUGIN mode's two owners.** The app's instrument sits behind a `RotoRelay` of its own, so the rules
that decide what a program on the port may send to the device decide it for the instrument too.
`RotoSession` tells its page of every change of mode directly. What a program on the port is sent is
unchanged from `docs/ROTO-CONTROL.md`, test 21, whose tests still pass. After a change of owner, the
new one is told of the mode the device is in, as if the device had said it again.

## 3. What it relies on

- **A process of its own.** macOS loads an Audio Unit in a separate process when asked
  (`loadOutOfProcess`), and `AUAudioUnit.isLoadedInProcess` says whether it did.[^prototype] When that
  process ends, the host goes on running and the instrument gives no state. macOS's own notice has been
  observed to come about 10 s late, so the app watches the process itself.[^prototype]
- **Finding the macros.** Parameters named "Macro 1", "Macro1", or, as Surge XT has been observed to name
  them, "M1: …", and so on, up to sixteen.[^numbers] Ctrl-E gives a host 16 macros, named "01 empty" to
  "16 empty" as it opens, and has been observed to name them for the preset once one is loaded.[^numbers] Where there is no
  "Macro 1", four parameters in a row with the names an Arturia instrument gives its macros: Brightness,
  Timbre, Time, and Movement, or one of three sets like it.[^named] They are looked for before a saved
  state is restored, because a restored preset has been observed to give Serum 2's macros names of their
  own.[^prototype]
- **More than eight macros.** The Roto-Control's arrow buttons change the page, as a stand-in plugin of two
  pages showed (`docs/ROTO-CONTROL.md`, test 15). Macros 9 to 16 are on the second, which has been seen to show Ctrl-E's
  other eight and to work in both directions (build 730 of the app, 2026-12-23). A knob with no macro there is
  given a blank name, on the guess that it would otherwise keep the first page's.
- **Setting a macro.** Through `scheduleParameterBlock`. Pigments has been observed to keep its old value
  when `AUParameter.value` alone is set.[^prototype]
- **Reading a macro.** With `AudioUnitGetParameter`, which follows a preset change where
  `AUParameter.value` has been observed not to.[^prototype]
- **A preset change.** Pigments and Serum 2 have been observed to send
  `kAudioUnitProperty_PresentPreset` at each change made in their windows.[^prototype] The app reads the
  preset once the notices have stopped for 0.1 s, and again after 1 s. It asks for the whole state this
  early only where the state holds the preset's name and labels, and otherwise only for the name.
- **An instrument that doesn't answer.** Ctrl-E 1.1.5 has twice been observed not to answer when asked for its
  state after a preset change, 0.1 s and 20 s after it. The first time the app waited for it and froze.[^hang] The app now asks away
  from its main thread. After 10 s without an answer it says that the instrument isn't responding, and
  Load loads it again as it was last saved. While closing, it waits 3 s at most. It ends the process of
  an instrument that doesn't answer before letting it go, if it knows which process that is. The next
  load, 0.04 s later, has once been observed to fail (error −10875) where one 8 s later worked, so a load
  that fails within 5 s of that is tried again every 0.25 s. The failure did not come again in 10 loads
  without anyone at the controls, so the second try was checked with failures made on purpose.
- **Names.** Where the state holds an Arturia preset with macro labels, those labels. Otherwise the names
  the plugin gives a host, read twice a second. Phase Plant and Surge XT have been observed to put each
  macro's number in front of its name ("1: …", "M1: …").[^numbers] The app takes the numbers off, but only
  if every macro with a name of its own starts with its own number, so that a name such as "2-Step" stays
  whole.
- **Overloads.** The listener for them only counts and returns, since one that did more has been observed
  to hold up the audio.[^prototype]
- **Quitting.** The instrument is let go before the process ends. A program that called `exit` with one
  loaded has been observed to abort;[^prototype] the app has been observed to quit with exit code 0.[^check]

**Pigments and a host that isn't an app bundle.** Pigments 7.0.1 has been observed to crash in its own
process while loading, every time, when the frontmost program was a host run as a bare executable (as
`swift run PerformanceBridge` is) with a window open. The same build inside an app bundle loaded it
while frontmost, with and without a bundle identifier.[^bare] The cause inside the plugin is not known.
Use the bundle from `make-app.sh` to work on this feature.

## 4. The saved setup

`~/Library/Application Support/Performance Bridge/Instrument Setup.plist` holds one setup: the
instrument, the output, the keyboards turned off, the buffer size, and the plugin's state. Choosing
another instrument drops the state of the one before.

- A setting is saved when it is changed. The plugin's state is saved once nothing has changed and no
  note has been played for 2 s, or after 60 s of steady change, and when the instrument is closed.
- A file named "Instrument Setup Loading" is there while a setup loads. If the app finds it when it
  opens, it doesn't load the setup. It says so, in the Instruments tab, and waits for Load.
- A setup file that can't be read is kept as "Instrument Setup (unreadable).plist".

## 5. Checks without anyone at the controls

`sbdev instrument NAME --device "BlackHole 2ch"` loads an instrument through the same library with
the volume at 0. It checks that a note sounds, that a macro set reads back, that the buffer can be
changed, and that a saved state restores the macro. `--end-process` also ends the instrument's process
and loads it again, and `--stop-process` stops that process without ending it, as if the instrument hung.
All passed with these, `--stop-process` with Pigments alone:[^check]

| Instrument | Macros | Process ended and loaded again |
|---|---|---|
| Pigments 7.0.1 | 4 | passed |
| Serum 2 2.1.5 | 8 | not tried |
| MiniFreak V 5.1.2 | 2 | not tried |

Pigments and MiniFreak V have been observed to give one overload in about the first 0.1 s after
loading in some runs, and none later in these short runs, apart from the one at the moment the process
was ended.

## 6. First session with the hardware

2026-12-23, with a Roto-Control, a KeyLab 61 mk3, and a Digiface AES at 48,000 Hz with a buffer of 64
samples.[^session]

- **Sound.** Pigments, Serum 2, and Acid V played from the KeyLab (seen and in the logs).
- **Both modes.** MIX mode controlled TotalMix FX and PLUGIN mode the instrument, back and forth.
- **Both ways.** Knob 1 moved Pigments' first macro, and moving the macro in Pigments' window turned
  knob 1.
- **A preset change.** The knobs' names, the knobs' positions, and the preset's name on the MENU window
  followed. In the logs the names were sent 0.117 to 0.132 s after the plugin's notice (11 changes, Pigments
  and Serum 2).
- **Hosting turned off.** The preset's name first stayed on the MENU window, since the Roto-Control keeps the
  last one it was sent. The app now blanks it. The window then showed "---" on blue over an empty red
  line. That the red is the color of the track last selected in MIX mode is an inference.
- **Reopening.** The app loaded the instrument and restored its saved state each time it was reopened (6
  times, in the logs).
- **A signed build.** Signed with a Developer ID and the hardened runtime, with no entitlements, the app
  loaded Pigments in its separate process and restored its preset (in the log; not listened to). It was
  not notarized.
- **Overloads.** None, and no late cycle or gap, in the 16 loads that had ended: 1,285,622 cycles, about 29
  minutes in all, much of it without playing. The longest cycle took 1.23 ms of 1.33 ms.

## 7. Open questions

- overloads over about 15 minutes of playing at 64 samples and 5 minutes at 128;
- whether a KeyLab mk3's controls reach Pigments twice, through the app and through Pigments' own
  connection;
- MPE;
- why Ctrl-E stops answering after a preset change, and whether it does so without being asked for its state;
- the second page of an instrument with 9 to 15 macros;
- for the UI review: where Restart Audio belongs. It works (build 730 of the app, 2026-12-23), but it sits among
  the settings and should be apart from them (Adam, 2026-12-23);
- why Phase Plant 2.4.6, loaded with no preset, has been observed not to restore a macro that the app had
  set (it read 0 after its state was restored; `sbdev instrument`, 2026-12-23);
- a notarized build, and one on another Mac.

The app gives the instrument no tempo yet.

[^session]: Builds 715 to 723 of the app from `make-app.sh`, on macOS 27.2.1, with Pigments 7.0.1, Serum 2
    2.1.5, Acid V 1.1.5, Kontrast 1.17.0, and Mariana 1.2.0. Counted by a script over the seven logs. What
    was seen on the devices is Adam's report.
[^prototype]: `sbdev host`, runs 1 to 13 and its self-checks, 2026-12-23, on macOS 27.2 with Pigments
    7.0.1 and Serum 2 2.1.5: `docs/OWN-HOST-PROTOTYPE.md` on the
    [own-host branch](https://github.com/adambier/performance-bridge/blob/own-host/docs/OWN-HOST-PROTOTYPE.md).
[^check]: `sbdev instrument`, and a debug build of the app quit with Pigments loaded, 2026-12-23, on macOS
    27.2.1, playing to BlackHole 2ch at 48,000 Hz with buffers of 64 and 128 samples.
[^named]: Of the 89 products listed in `docs/arturia-parameters/`, 25 have been observed to have those four
    names in a row and no "Macro 1" (e.g., Acid V 1.1.5). Read from the Audio Units on 2026-12-23: Piano V3
    3.3.4 has Brightness, Timbre, Dynamics, and St. Width, Wurli V3 3.0.4 has Brightness, Slapback, Time, and
    Movement, and both give the same four as macro labels in their state. B-3 V2 2.9.5 has Brightness,
    Drive, Time, and Vibrato. Its state gave no labels, so that those are its macros is an inference.
[^numbers]: Read from the Audio Units on 2026-12-23: Phase Plant 2.4.6 with a preset loaded, and Surge XT
    1.3.4 and Ctrl-E 1.1.5 as they open. Ctrl-E's names after a preset change are from the log of build 728 of
    the app, the same day, in which it also answered for its state after each of three notices.
[^hang]: Builds 723 and 725 of the app, 2026-12-23, on macOS 27.2.1. With 723 the app froze. With 725, which
    asks away from the main thread, it went on and said that Ctrl-E wasn't responding. Samples of the
    plugin's process showed the same picture both times: its main thread waiting inside Ctrl-E, and the
    request for the state waiting inside UVI Player, which Ctrl-E had loaded. That the two wait for each
    other, and that the request sets it off, are inferences. Also checked with
    `sbdev instrument Pigments --stop-process`, which stops the plugin's process.
[^bare]: 2026-12-23, on macOS 27.2.1. As a bare executable with its window
    open, no load worked (10 tries; it was confirmed to be in front in the 2 where that was recorded). As an app
    bundle confirmed to be in front, one load worked with a bundle identifier and one without. With no
    window open, the bare executable loaded it each time (6 tries).
