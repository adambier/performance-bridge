# The instrument host: what was built, and what it relies on

Performance Bridge can load software instruments (Audio Units) itself, play them from MIDI
keyboards through an audio interface, and put the macros of the chosen one on the Roto-Control's PLUGIN mode, while
MIX mode stays on TotalMix FX. This is stage B of three: up to eight instruments at once, effects after each, and one tempo
for all (section 10). The feature is hidden unless it is turned on (section 1).

[AUDIO-UNIT-LOADING.md](AUDIO-UNIT-LOADING.md) is a shorter page for a plugin's developer, on how the app loads an Audio Unit and asks for its state.

Performance Bridge is not affiliated with or endorsed by the makers of the instruments named here,
Melbourne Instruments, or RME.

**How sure each statement is.** A statement about this project's own code needs no footnote. A
statement about what macOS or a plugin does carries one: a prototype's runs,[^prototype] or this
library's checks.[^check] Each was seen with the versions named there and may differ in others.
Inferences are called inferences.

**The review's changes on a Mac (2026-12-25).** They compiled as they were. With `sbdev instrument Pigments --stop-process`, a
restart of the audio while the process was stopped was reported as "NOT RESPONDING" 10.0 s later, and the audio was
neither stopped nor started in between. On the devices, with build 748 of the app, Pigments' sound, a preset change, and
MIX and PLUGIN mode back and forth worked, and Airteq's macro names followed its presets (Adam's report). A note
held on a keyboard stopped when that keyboard was turned off in Settings, and a knob turned as soon as another instrument
(Pigments, after Airteq) had loaded in PLUGIN mode moved its macro without a jump (Adam's report). Leaving a stuck
instrument whose process isn't known as it is has not been run at all.

**The changes from the review of LEARN on a Mac (2026-12-26).** They compiled as they were, and the tests pass. `sbdev instrument --assign`
passed with Pigments ("F1 Cutoff") and with Model D ("Cutoff Frequency"), a version 3 instrument that is now set away from the main
thread. `--stop-process` passed with Pigments.

**LEARN on the devices, second session (2026-12-26).** With builds 764 to 766, on two pages of knobs and with four instruments
(section 9). It found two faults on the second page, both fixed that day: the page stayed blank, and LEARN there
assigned nothing.

**The Knobs list on the devices, third session (2026-12-26).** With build 806 and Pigments: the new list for choosing a control for a knob, Undo, LEARN on
a page that wasn't there yet, and PLUGIN mode following the active instrument in place of Host Instruments (sections 1 and 9).

**Not yet run on a Mac (2026-12-26).**

- A copy of an assignments file that holds more than the app can use (section 9).
- An update with an instrument active. That it doesn't ask rests on Sparkle's notice that it is about to restart the app
  (`SUUpdaterWillRestartNotification`) coming before its request to quit, which has not been seen.
- A Reload after an instrument that stopped answering without its process ending.
- A load of a different instrument after a Reload, which no longer takes the first one's window place (a review, 2026-12-26).

**Run and reported (2026-12-26).** With build 781 and Pigments: letting the instrument go and bringing it back, from the menu-bar icon's menu
and from the Instrument menu. The sound stopped, the app left the Dock, and the sound came back as it was (Adam's report). In the log its state was
restored both times at the size it was saved with. After the app was quit and opened again it was restored that way too. Which way the app
was quit was not recorded.

- **Quitting,** with build 782 and Pigments. The question came each time, for Command-Q, for Quit in the Dock, and for Quit in the
  menu-bar icon's menu, and Cancel left everything working (Adam's report). A quit sent as macOS sends one at log-out went through without the question.
  When another program asked the app to quit while a third was in front, the question took no keys, also once the app was in front. In build 783 it did.
  With build 786, Ctrl-E, and an OXI E16 as the hardware controller, the E16 went back to its own screen when the app was quit
  from the menu-bar icon's menu (Adam's report). A Launch Control was not tried.
- **The name LEARN shows,** with build 784 and Ctrl-E: the knob's screen showed the macro's name from the preset (Adam's report), where the
  app's own list has "01 empty".
- **Reload,** with builds 783, 784, and 786 and Ctrl-E (section 1).
- **After a review,** with commit `b03968a` and Ctrl-E 1.1.5, run by a script with no hardware controller and no one at the controls. That
  commit is build 795, but the copy that ran was built outside git and its log calls it build 1:
  - Deactivate Instrument: the state was read in 92 ms, 459,821 bytes, while the app's main thread waited (section 3), and the log has no
    notice that the instrument stopped answering. Quitting with the instrument active read the state the same way.
  - Reload Instrument, after the window was moved and the plugin's process was ended: the window opened where it had been. It did
    so too on a second Reload, after the process was ended again before the first Reload's window had opened.
  - Settings then showed Reload and Reload Without Saved Sound. The second loaded the instrument without its state and kept the old state
    in a file ending ".discarded.plist" (section 4).

**The fixes from the review of stage A on a Mac (2026-12-26).** With commit `81c4f37` they compiled as they were, and the tests pass. `sbdev instrument`
passed with Pigments and with Model D, so both took the audio format given before the engine's, and `--stop-process` passed with Pigments.

- **`--unknown-process` failed at first** with Pigments 7.0.1 on macOS 27.2. macOS sent the next copy to the stopped process, and the call that loads an instrument
  held the main thread until that process was ended by hand, 168 s later. The load then failed with error −10875. The app makes the same
  call, so it would have frozen there too (an inference). The call has since been moved away from the main thread (section 3).
- **It passes with that change** (commit `d6f12f1`). The program went on, with a longest wait of 0.09 s. The load of the other copy was given up after 21 s. The audio left behind
  had not stopped while the process was stopped, and it stopped once the process had ended. The next copy then loaded. Pigments and Model D with no
  option, and Pigments with `--stop-process`, passed again too, and so did Pigments with `--end-process`.
- **Quitting on SIGTERM** (the app, build 804 at commit `f5a92e0`, with Pigments playing to System output). The app quit by itself when `make-app.sh`
  was run again, inside that script's 10 s, and within about a second on `kill -TERM`. Each time it read the instrument's state first ("closing" in the log),
  saved its setup, and waited for no answer.
- **Following the Mac's default output** (the same build). When the default changed from a Digiface AES to BlackHole 2ch, the sound moved within 1 s, and
  it moved back within 2 s once the default was put back. On the way back the log gave the reason as "the audio isn’t running". An inference:
  Core Audio's engine had stopped by itself at the change, before the app's next look.
- **A new instrument's knobs on the Roto-Control (2026-12-28)** (the app, build 847, which also holds the DAW connection from a branch of its own).
  When Memory V was chosen after Pigments, the first knob turned from about 3 o'clock to noon, where Memory V's saved value puts it, and stopped
  there without going to 0 first (Adam's report).
- **A load dropped for another (2026-12-28)** (the same build). Serum 2 was chosen about 2 s after Ctrl-E, before Ctrl-E's audio had started (macOS's
  log). Serum 2 loaded and played, and its first knob moved its first macro (Adam's report). Ctrl-E's process ended when Serum 2 was chosen, and
  Ctrl-E's saved sound stayed as it was. For this and the knobs above, only the parts without Mac-only code have automated tests.

**Stage B (2026-12-28).** It is built, and its tests pass. **None of it has been run with a real plugin, an audio device, a keyboard, or a
Roto-Control yet** (section 10 lists what is to be tried). What sections 3 to 9 say was observed was observed with stage A, which loaded one
instrument at a time.

**Status of stage A (2026-12-24).** Built, run with a Roto-Control and a KeyLab 61 mk3 on 2026-12-23 and 2026-12-24
(section 6), and checked with 111 instruments without anyone at the controls (section 5). The macro names added on 2026-12-24, apart from Airteq's, and the rule for a value that reads
back late (section 3) have been checked with `sbdev instrument`, not on the devices. Assigning controls to the
knobs (section 9) was built on 2026-12-24 and first used on the devices on 2026-12-25.

## 1. Turning it on

```bash
defaults write org.biers.performancebridge showsInstruments -bool true
```

Quit and reopen the app afterward. `-bool false` turns it off. With it off, there is no Instruments
tab, no menu item, no instrument, and no virtual MIDI port unless the DAW connection is turned on in the Connections tab (or with `--daw`).

With it on, the menu has a status line and a Show item for each instrument, and Settings has an Instruments tab: a list of the instruments,
with the chosen one's settings beside it in four parts (Instrument, Effects, Knobs, and MIDI Inputs) and what all of them share below. Every
setting there takes effect at once. What stage B added is in section 10. The reports below are from stage A, with one instrument:

- **Who has PLUGIN mode** isn't a setting. The app's instruments have it while any is active. With none active, a program on the virtual
  port "Performance Bridge" can have it, if the DAW connection is on in the Connections tab (it is by default with this feature on). That program has the transport switches in either case. An instrument that quits by itself, stops responding, or doesn't load keeps it, so
  that a fault while playing doesn't hand the knobs to that program. So does one that waits because the app quit while loading it, until it is deactivated in Settings. A checkbox, Host Instruments, decided it until 2026-12-26 (Adam:
  one switch instead of two). One that was off then is a deactivated instrument now.
- **Add Instrument and Replace,** two menus with the last five chosen and a submenu for each maker, in both menus of the app. Replace puts another
  instrument in the chosen one's place, with the same output, MIDI inputs, and effects. In Settings the first is the Add button (+) under the list and the second is the
  chosen instrument's own menu.
- **Activate and Deactivate,** a button in Settings for each instrument, and one item for all of them, whose label changes, in the menu-bar icon's menu and, while the app is in the Dock,
  in an Instrument menu at the top of the screen (Adam, 2026-12-26). A deactivated instrument isn't loaded. It stays in the list, so that activating
  it brings it back as it was, and it stays deactivated when the app opens again. One that quit by itself or didn't load can be deactivated too. The words are Bitwig Studio's,
  for tracks and devices that stop running and keep their place and settings, and Logic Pro has inactive tracks.[^activate] "Turn Off" was
  considered and left out: in Ableton Live a device that is turned off is bypassed and stays in place. The items say "Instrument", since "Deactivate Pigments" could be read as
  giving up its license.
- **Reload,** for an instrument that isn't responding, has quit unexpectedly, or couldn't be loaded. It is in Settings, in place of Activate,
  and in the menus (Adam, 2026-12-26), with the instrument's name since stage B: in the menu-bar icon's menu it takes the place of the item that shows the
  window, and in the Instrument menu one dimmed item, Reload Instrument, stands there until it is needed. In build 783 Reload in Settings brought back Ctrl-E after it had
  stopped answering, in 1.4 s, and in build 784 Reload Instrument in the menu-bar icon's menu did, in 1.3 s. Both times the second try after
  error −10875 (section 3) was needed and worked (the logs). The window stayed closed both times. Reload now opens it again where it was, if it
  was open. With build 786 and Ctrl-E's process stopped on purpose, Reload Instrument brought back the sound that was saved last and opened the
  window at the same place on the screen (checked by a script).
- **Quitting** asks first while an instrument is active (Adam, 2026-12-26): Command-Q in the instrument's window quits the whole app, so the
  hardware controller stops controlling TotalMix FX too, and Command-W, beside it, only closes the window. It asks wherever Quit is
  chosen, but not when the user logs out, restarts, or shuts down, or when an update opens the app again. Apple's HIG (Alerts) advises
  using alerts sparingly, and not for common actions that can be undone. This one is for a slip during a performance. The item is
  "Quit Performance Bridge…" while it asks and has no ellipsis otherwise. An older edition of the HIG gives the ellipsis to a command that always
  asks for confirmation (Restart, Shut Down, and Log Out) and not to one that sometimes does.[^ellipsis]
- **Open the window of an instrument or effect when you choose it,** a checkbox, on by default (Adam, 2026-12-24). The window
  opens once the instrument has loaded. It doesn't open by itself when the app opens or an instrument is
  activated. The window opened when an instrument was chosen and stayed closed when the app opened (build 736,
  Adam's report).
- **The Dock and Command-Tab.** While an instrument is loaded, the app is in both, with its own icon, whether the
  instrument's window is open or not (Adam, 2026-12-26). A click on the icon in the Dock shows that window when no
  window of the app is open, and the icon stays when the window is closed again (build 777, Adam's report). With no
  instrument loaded the app is only in the menu bar. In build 775 the icon was there only with the window, and left when
  Pigments' window was closed (Adam's report). That could look as if the app had quit, though the instrument played on.
  Apple's HIG says nothing about that for macOS, but advises against relying on the menu-bar icon (The menu bar),
  which macOS hides when room is short.
- **The Window menu** has an item with each instrument's name, which shows its window whether it is open, closed, or
  minimized (Adam, 2026-12-26). It is dimmed until the instrument has loaded. Apple's HIG (The menu bar) keeps
  commands for particular windows out of the View menu and puts them in the Window menu.
- **The Help menu** has the Setup Guide and the Controls Guide, as the menu-bar icon's menu does (Adam, 2026-12-26). They take
  the place of macOS's "Performance Bridge Help", since the app has no help book.
- **Knobs,** while an instrument is loaded: what each of the Roto-Control's knobs controls and its name
  (section 9).
- **Output device, output channels, and buffer size.** A device that goes away is looked for every 2 s. With System output chosen, the app
  also looks every 2 s at which output is the Mac's default and moves the sound to a new one.
- **Restart Audio.** Stops the app's audio and starts it again, for sound that is wrong while the audio
  still counts as running. The instrument stays loaded as it is.
- **MIDI Inputs.** Every MIDI source plays, also one connected later, except those turned off here. When one that has
  played is turned off or goes away, the app lets go of the pedal and of all notes, also those held on another keyboard. The
  Roto-Control's ports, the app's own port, and the port of the hardware controller in use are never
  offered.
- **macOS may ask whether "Performance Bridge" can access a folder,** e.g., Downloads. The app's own code doesn't look there. The request comes from the process
  that runs the plugins, and macOS names the app that hosts them. It has been observed once, as Pigments loaded beside Analog Lab V.[^folder] That Pigments made it is an
  inference from the timing, and what it wanted there is not known. It can be allowed or declined, and changed later in System Settings > Privacy & Security > Files & Folders.
  A plugin that is declined can't use files in that folder (e.g., presets kept there). That it otherwise works the same is an inference: declining was not tried. While the
  request was open, about 3 s, the plugin's loading appeared to wait. A development build may ask again after each new build, since it isn't signed with a Developer ID and macOS compared the exact build (an
  inference from the log).

## 2. How it is put together

| Part | What it does |
|---|---|
| `InstrumentPlayer` | One instrument: its loading, its state, its effects, and its window |
| `EffectPlayer` | One effect after it, likewise |
| `PluginLoader`, `InstrumentProcesses` | Loads every plugin, one after another, and keeps which runs in which process (the second is pure) |
| `ProcessWatch`, `PluginState`, `PluginWindow` (in `PluginLoader.swift`) | What instruments and effects have in common: noticing that a process ended, reading and restoring the state, and the window |
| `TempoKeeper`, `TempoFeed` | The tempo in use, from the settings or a MIDI clock, and what each plugin is told of it for each buffer |
| `TempoSettings`, `ClockFollower`, `BeatPosition` | The tempo and the position worked out from a clock's ticks (pure) |
| `InstrumentAudio`, `AudioOutputs` | The audio engine on a chosen device and pair of outputs, and the counts of overloads, late cycles, and gaps |
| `KeyboardInput`, `KeyboardMessages` | MIDI from the keyboards; channel messages only, so no clock and no SysEx |
| `HostedKnobs` | The values, texts, and names of what is on the knobs |
| `KnobAssignments`, `KnobLayout` | What each knob controls, the user's assignments, and their file (pure) |
| `ControlSearch` | The searchable list of controls to choose from, and its arrow keys (pure) |
| `MoveDetector` | Which control the user moved in the plugin's window (pure) |
| `InstrumentPages`, `MacroPageDriver` | The Roto-Control's plugin list, and one instrument's pages in it (pure) |
| `MacroReadings` | A macro's value when a plugin's report lags behind (pure) |
| `InstrumentNames` | Names from a state (pure) |
| `InstrumentRack`, `InstrumentSetup` | The saved setup, one instrument's part of it, their file, and when to save (pure) |
| `RotoSession` (in `BridgeEngine`) | Which owner has MIX mode, PLUGIN mode, and the transport switches |
| `InstrumentController` (in the app) | Connects the players, the file, and the engine |

The pure parts are tested on every platform. The rest is a placeholder outside macOS.

**PLUGIN mode's two owners.** One `RotoRelay` routes the device's messages, and is told whether the program on the port
has PLUGIN mode. If it doesn't, PLUGIN mode's messages go to the instrument's page, and the program still has the transport
switches and, if the user gave it that, MIX mode. (Until 2026-12-26 the instrument had a relay of its own and the program
had nothing while an instrument was active.) `RotoSession` tells the page of every change of mode directly. With the one relay, an instrument in
the app had PLUGIN mode while the transport switches started and stopped Bitwig Studio (`docs/ROTO-CONTROL.md`, test 27). After a change of owner, the new one is told of the mode the device
is in, as if the device had said it again.

## 3. What it relies on

- **A process of its own.** macOS loads an Audio Unit in a separate process when asked
  (`loadOutOfProcess`), and `AUAudioUnit.isLoadedInProcess` says whether it did.[^prototype] When that
  process ends, the host goes on running and the instrument gives no state. macOS's own notice has been
  observed to come about 10 s late, so the app watches the process itself.[^prototype] The app doesn't rely on the notice to say which plugin it is about. It asks each plugin that it could be about: every
  version 3 plugin, whose own process it doesn't look for, and each version 2 one unless all processes that may be its own still run.
- **Finding the macros.** Parameters named "Macro 1", "Macro1", or, as Surge XT has been observed to name
  them, "M1: …", and so on, up to sixteen.[^numbers] Ctrl-E gives a host 16 macros, named "01 empty" to
  "16 empty" as it opens, and has been observed to name them for the preset once one is loaded.[^numbers]
  Lie names its eight "MACRO PLUGIN 1" to "MACRO PLUGIN 8".[^survey] Where there is no "Macro 1", the
  first parameters in a row whose names start with "Macros: ", as those of Chromaphone 3 and Ultra Analog
  VA-3 do,[^survey] or else those in a row with the names an Arturia instrument gives its macros:
  Brightness, Timbre, Time, and Movement, or one of six sets like it.[^named] They are
  looked for before a saved state is restored, because a restored preset has been observed to give Serum
  2's macros names of their own.[^prototype]
- **MiniFreak V's four macros.** Its parameter list has its own "Macro 1" and "Macro 2", and near the end
  "Brightness", "Timbre", "Macro 1", and "Macro 2" in a row, the four that Arturia's instruments share (an
  inference from the names). The app puts those four on the knobs. As the instrument opened, they had the same
  values as its Cutoff, Reso, Macro 1, and Macro 2. After each of two preset changes the two pairs of macros still
  agreed, and Brightness and Timbre had values of their own.[^two-parts]
  - Brightness and Timbre have been observed to change the sound of the preset it opens with. With "Macro 1" and "Macro 2",
    in either place, the change was no larger than between two notes played alike, so what they do there is not
    settled.
  - Setting any of the eight from a host has been observed to leave the other seven as they were. The rest of the list was
    not compared. In build 858, the Roto-Control's knobs and
    MiniFreak V's window have been observed to stay in sync, checked with Brightness turned on the device and "Macro 1" dragged in the window.[^names-sitting]
- **Analog Lab V's two parts.** It has been observed to give a host twenty parameters for part 1 ("P1 …"), twenty for
  part 2 ("P2 …"), and then four more. A preset has one part or, as a Multi, two.[^two-parts]
  - With one part, the preset's macros are the second, fourth, sixth, and eighth of part 1, and their names follow the
    preset (e.g., "P1 Color", "P1 Morph", "P1 Time", "P1 Motion"). The app shows them without "P1 ". One that the
    preset doesn't name ("P1 Param3") is shown as "Macro 2", by its knob.
  - With two, the preset's own macros are the four after part 2 (`docs/ROTO-CONTROL.md`, test 18). The app puts those on
    the knobs instead.
  - After the four macros come the other knobs and sliders of its window, for two full pages (Adam, 2026-12-28): the knobs FXA Dry/Wet, FXB
    Dry/Wet, Delay Volume, and Reverb Volume on knobs 5 to 8, and the first eight of the window's nine sliders on page 2. With one part
    the sliders are the twelfth to the nineteenth of part 1, and with two P1 Volume, P1 Send Delay, P1 Send Reverb, the same three of P2,
    Master Bass, and Master Mid. The ninth slider and Master can be assigned. Not yet run with the plugin.
  - Which parameters those are was read from the preset files of Analog Lab V on one Mac.[^lab-map] The app has the arrangement built in,
    and doesn't read it from each preset: 10 of 1,528 had others on the knobs, and 19 on the sliders.
  - Knobs 5 and 6 are called “FXA Dry/Wet” and “FXB Dry/Wet” whatever the effect (`docs/ROTO-CONTROL.md`, test 18), and a slider that
    the preset doesn't name “Slider 1” and so on.
  - The names are no sure sign of which kind is loaded. After a Multi, a preset with one part has been observed to leave part 2's
    names and the names of the four as they were, though in Bitwig Studio part 2's names changed back
    (`docs/ROTO-CONTROL.md`, test 19). Part 2's values tell the two apart: all twenty were 0 with each of four presets with
    one part, and not with either of two Multis. That they do for every preset is an inference.
  - The app reads part 2's values ten times a second. After a change from one kind of preset to
    the other, a turn can reach the earlier preset's macros for about 0.1 s (an inference from that rate). The app leaves out a part 2 control that it has set itself or that
    is on a knob: a user can assign one, and one that was set with a one-part preset loaded has been observed to keep its
    value. The twenty reads took 0.01 ms on average.
  - Run on five presets and then on six, the app's code for finding and reading the macros chose the right four each time,
    also for one Multi straight after another and with a part 2 control set on a knob. In four of the five the sound was
    measured with the first two macros turned. The first changed it in all four, and the second in three. In "Like A Prayer
    Choir" the second's change was about as small as between two notes played alike.
  - In build 858 with a Roto-Control, a preset with one part, chosen in Analog Lab V's window, put its four names on the knobs. A
    Multi chosen there then put its own four on them. Both times the first knob moved the first macro in the window.[^names-sitting]
  - Build 858 froze twice while it activated Analog Lab V with a Multi in its saved state.[^names-sitting] Build 874 activated it twice, and the Multi
    came back with its four names and with knob 1 where it had been left. A preset with one part, chosen after it, then put its own names on the knobs.[^stage-b-sitting]
- **More than eight macros.** The Roto-Control's arrow buttons change the page, as a stand-in plugin of two
  pages showed (`docs/ROTO-CONTROL.md`, test 15). Macros 9 to 16 are on the second, which has been seen to show Ctrl-E's
  other eight and to work in both directions (build 730 of the app, 2026-12-23). A knob with no macro there is
  given a blank name, on the guess that it would otherwise keep the first page's.
- **Setting a macro.** Through `scheduleParameterBlock`. Pigments has been observed to keep its old value
  when `AUParameter.value` alone is set.[^prototype]
- **Reading a macro.** With `AudioUnitGetParameter`, which follows a preset change where
  `AUParameter.value` has been observed not to.[^prototype]
- **A value that reads back late.** Lie, Chromaphone 3, and Ultra Analog VA-3 have been observed in some
  runs to take a value, which was then in their saved state, and to go on reporting the one before for
  as long as the run lasted (up to 1 s). The cause is not known.[^late] The app keeps the value it set until
  the plugin reports something other than it did before (`MacroReadings`), so that the knob isn't turned
  back. While a plugin's reports are stuck, a macro moved in its own window doesn't reach the knob.
- **A value that gets lost.** Memory V, Jup-8000 V, Pure LoFi, Pure SUB, SEM V3, and Synthx V have been observed to lose a
  value that is scheduled right after a MIDI message, each time it was tried: they kept the old one. The value arrives
  when it comes before the message or 3 ms after it. Pigments, four other Arturia instruments, and three from other
  makers took it either way. Whether the cause is in the instruments or in how macOS passes the message and the value
  on is not known.[^lost] The app can't tell a lost value from a late report. It therefore sends the value again, up to
  five times, once for each reading, while the plugin reports the value from before the turn or one that the
  turn has passed. This also goes for assigned controls, so one that springs back by itself may be set more than once.
- **A preset change.** Pigments and Serum 2 have been observed to send
  `kAudioUnitProperty_PresentPreset` at each change made in their windows.[^prototype] The app reads the
  preset once the notices have stopped for 0.1 s, and again after 1 s. It asks for the whole state this
  early only where the state holds the preset's name and labels, and otherwise only for the name.
- **An instrument that doesn't answer.** Ctrl-E 1.1.5 has six times been observed not to answer when asked for its
  state after a preset change, 0.1 s to 20 s after it. What sets it off is described below. The first time the app waited for it and froze.[^hang] The app now asks away
  from its main thread. It restores a saved state there too, and it stops or restarts the audio of a loaded instrument only
  once the instrument has answered, since the audio engine waits for it. After 10 s without an answer it says that the instrument isn't responding, and
  Reload loads it again as it was last saved. While closing, it waits 3 s at most. It ends the process of
  an instrument that doesn't answer before letting it go, if it knows which process that is. The next
  load, 0.04 s later, has once been observed to fail (error −10875) where one 8 s later worked, so a load
  that fails within 5 s of that is tried again every 0.25 s. The failure did not come again in 10 loads
  without anyone at the controls, so the second try was checked with failures made on purpose. It came twice more on
  2026-12-26 (builds 783 and 784, Ctrl-E), and the second try worked.
- **A stuck instrument whose process isn't known.** macOS has been observed to use one process for two
  instruments in turn. The app therefore counts the processes of loads that failed, or that another choice
  overtook, as ones that may be the next instrument's. It ends a process only when exactly one counts, and
  otherwise leaves the instrument as it is. It ends none for a version 3 instrument, since only version 2 ones
  have been seen in a process of the kind it looks for: Model D 1.6.0 has been observed to run in a process of
  its own extension, `ModelDExtensionInstrument`, with no new process of that kind.

  The audio engine that held the instrument is muted and then paused away from the main thread, so that it
  doesn't go on rendering unheard. If the engine waits for the instrument, the pause waits with it and the app
  does not. With Pigments' process stopped, the pause has been observed to wait until the process had ended
  (2026-12-26).

  With Pigments' process stopped and left, macOS has been observed to use it for the next copy of Pigments,
  and `AVAudioUnit.instantiate`, then called on the main thread, waited until the process was ended by hand,
  168 s later (2026-12-26). The process was stopped with SIGSTOP. Whether one that hangs by itself holds the
  call too has not been tried. The app now makes that call away from the main thread. Where an instrument was
  left as it is, or an earlier load was never answered, it gives up any later load that takes more than 20 s,
  also one that is only slow, and says to quit the app and open it again. A load that answers after that is
  let go on the main thread. That a new copy of the app gets a process of its own there is an inference. With
  `sbdev instrument` and Pigments, a load has been observed to be given up in this way, and the next one to
  work once the stopped process had ended (2026-12-26). The app itself has not been run through this.
- **An audio format that an instrument refuses.** The app gives the instrument the format itself before the engine does, and a refusal is
  shown as an error. That the engine would have ended the app over one is an inference: no instrument has been seen to refuse.
- **A new instrument's knobs** keep their places until the app has read the instrument's first values. Until then a turn moves nothing. If the
  values can't be read at all (one control on the knobs gives none), the knobs stay blank.
- **How the state is asked for.** `AUAudioUnit.fullState` is bridged to `kAudioUnitProperty_ClassInfo` for a version 2 instrument, but the two
  have been observed to reach a plugin in a process of its own on different threads: the property on its main thread and `fullState` on
  another. Asked for `fullState` with a sound of its maestro brass restored, Ctrl-E 1.1.5 stopped answering in 8 of 8 runs, and for `fullStateForDocument` in 2 of 2.
  Asked for the property, it answered in 8 of 8.[^classinfo] So the app asks a version 2 instrument for the property (from build 789) and a version 3 one for
  `fullState`. The saved state is the same: with Ctrl-E as it opens, Pigments, and Serum 2 the two were equal, in one comparison each.
  With build 789, three maestro brass presets, "70_s horns" among them, were loaded and Ctrl-E went on working (Adam's report). It gave its state each time, in
  about 0.1 s (the log).
- **Version 3 Audio Units.** Model D 1.6.0 is one. `AudioUnitGetParameter` has been observed to refuse its
  parameters' addresses (error −10878), so the app reads and sets a version 3 instrument through
  `AUParameter` alone.[^assign]
  Which version an instrument has is taken from macOS's list of installed plugins. The loaded copy doesn't say: Pigments,
  a version 2 one, has been observed to be marked as version 3 once loaded in a separate process. Taken for version 3,
  its restored macro read 0, and setting a knob while its process was stopped held up the program (`sbdev instrument`,
  before this was corrected). So a version 3 instrument is now set from a queue of the app's own, and the main thread
  doesn't wait for one that is stuck.
- **Names.** Where the state holds an Arturia preset with macro labels, those labels. Otherwise the names
  the plugin gives a host, read twice a second. Phase Plant and Surge XT have been observed to put each
  macro's number in front of its name ("1: …", "M1: …").[^numbers] The app takes the numbers off, but only
  if every macro with a name of its own starts with its own number, so that a name such as "2-Step" stays
  whole. It also takes off "Macros: ".
- **CZ V's and DX7 V's labels.** Their preset files spell the labels' fields in two other ways
  (`docs/ARTURIA.md`, section 4), and the app looks for all three. That their states spell them the same way,
  and that the labels belong to the parameters "Macro 1" to "Macro 4", are inferences, not checked with
  either instrument.
- **Presets with empty labels.** Memory V gives a host only "Macro1" to "Macro4", and 301 of its 302 factory
  presets leave the labels empty. Its window then shows names of its own: Brightness, Timbre, Time, and
  Movement.[^defaults] The app shows those four where a label is empty, for Memory V and for the five other
  instruments whose interface files have the same defaults: Jup-8000 V, Pure LoFi, Pure SUB, SEM V3, and
  Synthx V. It knows them by the Audio Unit's subtype, which the state holds. For DX7 V, CZ V, and
  Pigments the files have "Macro 1" to "Macro 4", as the knobs do.
- **Airteq's names.** Airteq gives a host only "Macro 1" and "Macro 2". The state it saves has been observed to
  hold the preset's name and its two macros' names, a blank one where its window shows "Macro 2". The
  app reads them there (`AirteqPresetReader`). What it reads matched for five presets.[^airteq] If the state
  doesn't fit what was seen, the knobs keep "Macro 1" and "Macro 2".
- **Adding an instrument whose names are only in its state.** Each such maker has a reader: a type that conforms to
  `PresetReader`, listed in `PresetReaders.all`. It takes the state and gives the preset's name and its
  macros' names, or nothing if it doesn't recognize the state. It also says whether presets can change without
  a notice. There are two, for Arturia's instruments and for Airteq. An instrument that gives its names to
  a host needs none.
- **A preset change without a notice.** In two runs Airteq, loaded with a saved state, sent no notice for any of
  its preset changes. In two runs in which it was loaded without one, it did.[^airteq] Whether the saved state makes the
  difference is not known. So while Airteq's window is open, the app looks at its state once a second.
  Each reading has been observed to take 1.8 to 10.2 ms. The names on the Roto-Control then kept up with the presets,
  also with a chord held (build 738, Adam's report).
- **Overloads.** The listener for them only counts and returns, since one that did more has been observed
  to hold up the audio.[^prototype]
- **Quitting.** The instrument is let go before the process ends. A program that called `exit` with one
  loaded has been observed to abort;[^prototype] the app has been observed to quit with exit code 0.[^check] SIGTERM, which `make-app.sh`
  sends to a running copy, makes the app quit as from the menu, without the question. `make-app.sh` waits up to 10 s for that before it ends the copy.

**The freeze of 2026-12-28.** Build 858 froze twice in two tries as Analog Lab V was activated with a preset of two parts. Samples of the app, taken
both times, show its main thread waiting inside `AudioUnitAddPropertyListener`, with which the app listened for a new preset, and macOS's thread for that plugin waiting
as it passed on a change that the plugin had reported.[^freeze] The likely cause is that each held a lock the other needed (an inference: the
samples don't name the holders). The app's other threads, four in the second samples, were all in their usual loops.

- With a stand-in plugin in the test program, that function has been observed to do no more than observe `currentPreset` on the `AUAudioUnit`.
  The app now does that directly, so that the function's own code is no longer in between.
- The freeze was reproduced with a program that loads Analog Lab V as the app does, at volume 0, with a copy of the setup that the app froze with.[^freeze-runs]

  | Code | Loads | Froze |
  |---|---|---|
  | Build 858 | 11 | 8 |
  | Observing `currentPreset` directly, on the main thread | 7 | 0 |
  | The same on a queue of its own, as the app does now | 32 | 0 |

  So leaving out the function already ended the freeze in these runs. The queue is there for a plugin that doesn't answer.
- Every listener is now added and removed on a queue of its own (`PluginListener`). Once the state is restored, the app adds them, asks for the blocks for
  notes and parameters, and asks for the preset's name, all away from the main thread. The instrument counts as loaded only after that. If it takes
  more than 10 s, the app says that the instrument isn't responding.
- The app says the same when a question about the parameters on the knobs has had no answer for 10 s. Before it lets an instrument go, it waits for that answer
  and the state for up to 3 s (up to 10 s where many plugins are asked at once). One that doesn't answer in time is treated as stuck, and what state it did give is saved.
- A note that the plugin doesn't take holds up only the MIDI thread. Ending notes has a queue of its own, and closing the MIDI input waits 0.5 s at most.
- An instrument or effect that doesn't answer is now left as it is on the app's side also where its process was ended, since a call to it could still wait.
- Tests hold up a stand-in plugin as listeners are added and as a knob is read. The app then says that the instrument isn't responding, the main thread
  goes on, and the instrument can be let go.
- Still on the main thread, and not seen to wait so far: reading a plugin's list of parameters as it loads, setting its audio format, opening its window, sending it a
  value for a knob (version 2), and starting and stopping the audio engine. The app sets the format and starts or stops the engine only once the plugin has answered.
  A plugin that answers and then gets stuck before that call, within milliseconds or while another effect is still being asked, could still hold up the app.
- In the stand-in, a report of new parameters waits while `AudioUnitGetParameter` or a question for a parameter's name is reading the
  parameters.[^freeze] The app asks those on the knobs' own queue. Whether the two can stop each other for good, in a plugin in a process of its
  own, is not known.

**A note's end lost while the audio starts again.** Adding an effect stops the audio for a moment. With Analog Lab V and a key let go in that moment, the note has been
observed to be still sounding 6 s later.[^held-note] The app now ends every note once the audio has started again, and the same run was then silent. A key held through that moment has to
be played again.

**Pigments and a host that isn't an app bundle.** Pigments 7.0.1 has been observed to crash in its own
process while loading, every time, when the frontmost program was a host run as a bare executable (as
`swift run PerformanceBridge` is) with a window open. The same build inside an app bundle loaded it
while frontmost, with and without a bundle identifier.[^bare] The cause inside the plugin is not known.
Use the bundle from `make-app.sh` to work on this feature.

## 4. The saved setup

`~/Library/Application Support/Performance Bridge/Instruments.plist` holds one setup: the instruments in order, and for each its
output, the keyboards turned off, its state, whether it is active, and its effects with their states. It also holds which instrument is chosen,
the buffer size, and the tempo.

- Stage A kept its one instrument in "Instrument Setup.plist". Where there is no "Instruments.plist" yet, the app reads that file. It never changes
  it, so that an older build still opens as it was.
- Each instrument keeps its last state (Adam, 2026-12-26). When it is replaced or removed, its state goes to a file of its
  own in the folder "Instrument States", named by the Audio Unit's codes and a number for the sound. When the instrument is added again, it opens with the one kept last
  that no other instrument in the list has. So two copies of one instrument each keep their own. A file from a version that kept one state for each instrument has no such number and is used likewise.
  If the state can't be written, the app says so and the instrument stays. An effect that is removed keeps nothing, so the app asks first.
  With build 768, Pigments came back with an unsaved preset and cutoff after Model D had been chosen (Adam's report, 2026-12-26). The log shows
  the state restored at the size it was saved with, twice for Pigments and once for Model D.
- An instrument that stopped, doesn't respond, or is held (below) can be loaded without its saved state, from the Instruments
  tab. That sets the state aside in a file beside the others ("… .discarded.plist"), which the app doesn't read back.
- A setting is saved when it is changed. The plugin's state is saved once nothing has changed and no
  note has been played for 2 s, or 60 s after the first unsaved change, and when the instrument is closed.
- A file named "Instrument Setup Loading" is there while any instrument or effect loads. If the app finds it when it
  opens, it loads none of them. It says so, in the Instruments tab, where each instrument that was active is
  "Waiting" and has the buttons Try Again and Deactivate. Build 858 showed Activate and Deactivate side by side there, and
  Adam asked why both were available (2026-12-28).
- What the user has assigned to the knobs is in a file of its own, "Knob Assignments.plist" (section 9).
- A setup file that can't be read is kept as "Instruments (unreadable).plist". While that file is there, stage A's file isn't read in its place.

## 5. Checks without anyone at the controls

`sbdev instrument NAME --device "BlackHole 2ch"` loads an instrument through the same library with
the volume at 0. It checks that a note sounds, that a macro set reads back, that the buffer can be
changed, and that a saved state restores the macro. `--end-process` also ends the instrument's process
and loads it again, and `--stop-process` stops that process without ending it, as if the instrument hung. `--unknown-process` does the same
and leaves the process alone, as if the app didn't know which one it was. Another copy may then load or be given up, but the program must go on, and
one must load once the stopped process has ended. It failed with Pigments before the load was moved away from the main thread, and has passed since.
All passed with these instruments, `--stop-process` and `--unknown-process` with Pigments alone:[^check]

| Instrument | Macros | Process ended and loaded again |
|---|---|---|
| Pigments 7.0.1 | 4 | passed |
| Serum 2 2.1.5 | 8 | not tried |
| MiniFreak V 5.1.2 | 2 (four since 2026-12-28, in the app[^names-sitting]) | not tried |

Pigments and MiniFreak V have been observed to give one overload in about the first 0.1 s after
loading in some runs, and none later in these short runs, apart from the one at the moment the process
was ended.

**The overnight check.** On the night of 2026-12-23, 111 instruments (all those installed but Apple's
and Elektron's) were loaded one after another, with no window and no sound output.[^survey] All 111 loaded,
each in a separate process, and none hung or crashed.

- The app found macros in 56. With the names added since, it finds them in 67.
- Of the 56, 53 gave macro 1 back in a second copy given the first one's state. Phase Plant and Airteq did
  not (section 7), and Massive X loaded a preset of its own over the value before the state was read.
- In the other 44, no macros were recognized by name. Some may have controls that would serve.
- Presets that only a plugin's own window can load were not covered.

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
- **More instruments.** The session went on with Ctrl-E, Phase Plant, Atoms, Zebra3, Animoog Z, Lympha,
  Elastic OSC, Surge XT, Reaktor 6, Prophet 5, and Airteq. The second page of macros, Restart Audio, and
  Ctrl-E's names for its macros worked on the devices.
- **Overloads.** 273 in 37 runs of the audio: 3,248,284 cycles of 64 samples, about 72 minutes in all, much of it
  without playing.[^overloads] 268 were with Ctrl-E: 204 were counted across the 7 minutes for which the app was
  frozen (section 3), 59 while a diagnostic tool sampled its process, which had stopped answering, and 5 at other times. Zebra3
  had 4 and Atoms 1, of which 3 came within 0.5 s of loading. The other instruments, Pigments and Serum 2
  among them, had none.

**Longer playing.** 2026-12-24, Pigments played from the KeyLab on the same devices, with presets changed in
Pigments' window.[^longer]

| Buffer | Time | Preset changes | Overloads |
|---|---|---|---|
| 64 samples | 16 minutes | 36 | 1 |
| 128 samples | First 5 minutes | 10 | 0 |

The one overload came at 15:08:48, 58.6 s after the audio started and 0.4 s after the last of 11 preset
changes made within 1.5 s. The longest cycle took 3.7 ms of the 1.3 ms it had. The next 15 minutes at 64 samples had
none.

2026-12-25 and 26, at 128 samples, from the app's log: Pigments had 1 overload in 131,313 cycles and 4 in 11,588,301 (about
8.6 hours, most of it without a preset change), and Serum 2 had 5 in a run that was still open when the log was read. Of the 10, 6 came within 0.6 s
after a notice of a preset change. The other 4 had nothing logged near them. Their cause is not known. The last came at 04:15, hours
after the last preset change.

**The KeyLab's controls reach Pigments once.** What the KeyLab sent on its two ports was recorded
while the app listened to neither and then to both.[^keylab]

- With both turned off under MIDI Inputs, the KeyLab went on sending, and nothing it did reached
  Pigments: keys, pitch bend, knobs, faders, and the main encoder (Adam's report, with the recording). So Pigments' own connection
  delivered none of these. The mod wheel was not moved in this part.
- With both turned on, a knob, a fader, the mod wheel, the main encoder, and its press each did what was expected.
- The KeyLab sent one thing twice: a press of the main encoder, as control change 115 on both ports. The app plays
  from both by default and passes on both. The one press made with both turned on loaded one preset.
  Nothing else came from the "KeyLab 61 mk3 DAW" port.
- In the KeyLab's DAW program, transport buttons, a fader, and a knob sent only control changes (20, 21, 22, 91, 105,
  and 106), and only on the DAW port. The keys still used the MIDI port. No button made a sound in Pigments, and moving a fader while
  a key was held did not change the pitch (Adam's report).

So no port is left out by default. Without the DAW port, the DAW program's knobs and faders wouldn't reach
the instrument. A keyboard whose DAW port sends notes or pitch bend for its buttons and faders would play the
instrument with them, and that port can be turned off under MIDI Inputs. None has been tried.

## 7. Open questions

- whether the notice of a new preset comes through `currentPreset` from a plugin in a process of its own, as it did through the older
  function (section 3, "The freeze of 2026-12-28"). That it does is an inference: the older function was seen to observe the same property;
- why the mouse cursor sometimes disappears with an instrument's window open (Adam, 2026-12-24, with Pigments). The app has no
  code that hides it. When it happens, and what brings it back, are not recorded;
- whether the Roto-Control ever reports a knob's travel in PLUGIN mode when its motor moves it, as it has been observed to in MIX
  mode. In a recording of its port on 2026-12-24, no knob report came within 1 s of any of the 25 times that it
  asked for its knobs and the app gave their positions;
- whether any instrument refuses the engine's audio format, which the app now asks for first (section 3);
- MPE;
- whether Model D reports a touch for a control moved by hand (section 9);
- looking for missed preset changes in every instrument, by asking only for the preset's name;
- whether Ctrl-E 1.1.5 ever stops answering without being asked for `fullState` (section 3);
- for the UI review: where Restart Audio belongs. It works (build 730 of the app, 2026-12-23), but it sits among
  the settings and should be apart from them (Adam, 2026-12-23);
- AAS Player's macros: it gives a host separate macros for each of three engines ("Chromaphone 3: Timbre",
  "Multiphonics CV-3: Macro 1", …), and neither those names nor its state as it opens say which engine the
  loaded sound uses,[^survey] so the app shows none;
- why GForce Prophet 5 1.1.1's process ended about 20 s after it was loaded (build 730, 2026-12-23). macOS
  ended it while it was drawing. The app stayed open, and the instrument loaded again. The process had held
  another instrument before; whether that matters is not known;
- why Airteq 1.0.2 did not restore a macro in a second copy given the first one's state;[^survey]
- why Phase Plant 2.4.6, loaded with no preset, has been observed not to restore a macro that the app had
  set (it read 0 after its state was restored; `sbdev instrument`, 2026-12-23);
- why macOS's audio service asks for microphone access for the app at times when an instrument is loaded or its audio starts (seen in macOS's log on 2026-12-28[^folder]). The app
  uses no audio input. No message on the screen has been reported, and the instruments played;
- a notarized build, and one on another Mac.


## 8. Stepping presets

A probe of how a host could go to an instrument's next or previous preset (2026-12-24). The app does none of this yet.
All of it was observed with `sbdev presets`, which hosts the plugin without sound, except where the app is
named.[^presets]

| Way | Pigments 7.0.1 | Serum 2 2.1.5 |
|---|---|---|
| The Audio Unit's factory presets | 128 listed; choosing one changed only the name the host is given | The same |
| The Audio Unit's user presets | Not supported | Not supported |
| A parameter | "Next Preset" and "Previous Preset" are there, marked as not writable; setting them changed nothing | "Bank" changed only the name the host is given |
| Program change | Works with a playlist | Loaded no preset |
| A control change | Works once assigned in its window | Works once its settings file is edited |

A note sounded in both, so MIDI reached them. Where a preset changed, the plugin sent its notice and the macros'
names followed.

**Pigments, program change.** With no playlist opened, program changes did nothing. Once a preset had been loaded
from a playlist of two songs and four presets, programs 0 to 3 loaded the four in order, straight through both
songs. All seven sent through the app did so, five with the preset browser open and two with it closed. The app had the new names
0.12 s after each notice. Program 5, past the end, did nothing. A second copy given the state the app
had saved followed all three sent to it, so the playlist comes back with the state. With a preset from another list loaded, program 0
went back to the playlist's first.

**Pigments, control change.** The down arrow beside the preset's name can be assigned in the MIDI tab of its settings
(Learn). It was listed as "Next Preset". Only this arrow was tried.

- In a list outside the playlist, four presses gave four new presets.
- In the playlist, four of eleven presses did. Five of the others were on its last preset. The other two
  were the first press after the assignment and the first after a program change; why they did nothing is not known.
- The assignment belongs to Pigments' MIDI configuration. A second copy, opened before it was saved, didn't have it. The test took a number
  that the configuration seems to have used for another control (an inference from its list), so it was
  discarded at the end. After that the number changed no preset.

**Serum 2, control change.** Its settings file has entries for stepping presets by control change, which were off on
Adam's Mac. [Jamstik's support article](https://support.jamstik.com/hc/en-us/articles/36105116351373) describes them.
With them on and two numbers entered, all ten presses changed the preset: six forward and four back, half of them
with its window open. With the window closed, the first press went to the start of the list instead of
the next preset. No way to set this in Serum 2's own window was found. The app must not write another
program's settings, so a user would have to edit the file. The file was put back as it was after the test.

**What else there is (2026-12-28 and 29).** This part comes from reading and from Adam's account. Nothing in it was tested.

- **The app passes program changes on.** A program change or bank select from any MIDI input checked for an instrument reaches it, as
  the program changes above did. The Roto-Control's own ports are never offered as an input (`KeyboardMessages.isOffered`). If they were, its
  control changes on channel 16 in MIX and PLUGIN mode would play into the instrument, transport switches included, which are
  28 to 35 (`docs/ROTO-CONTROL.md`, section 5). Program changes and bank selects alone could be let through, since neither mode sends any.
- **Arturia's instruments and program change:** Adam is nearly certain that they take program changes only for playlists, and that
  previous and next preset can be assigned to control changes. The tests of Pigments above fit this. So stepping presets in them is
  planned with control changes.
- **Which control changes Arturia's instruments start with** depends on the Midi Controller chosen in the instrument's own window.[^arturia-28]
  - Analog Lab V: previous and next preset are on 28 and 29 with either "Generic" controller and with some of Arturia's keyboards (e.g., the KeyLab mkII), but not with the KeyLab
    mk3. A user has reported presets changing that way.[^arturia-28-forum]
  - Pigments: none of its own MIDI configurations has them ("Default", "KeyLab", and "MiniLab 3"). The file it shares with the others has them on 28 and 29 for some of Arturia's
    keyboards (e.g., the KeyLab mkII), but not for the KeyLab mk3 or for "None". With any other choice, a user has to assign the two arrows with Learn, as above.
  - On Adam's Mac the settings files of both name the KeyLab mk3. So 28 and 29 probably do nothing in either now (an inference: a hosted copy may keep a choice of its own).
- **Analog Lab V and program change:** in forum posts, bank select chooses a playlist and a song in it, and a program change the preset in the song.[^arturia-pc-forum]
- **Model D:** its [App Store page](https://apps.apple.com/us/app/minimoog-model-d-synthesizer/id1339418001) names program change among its features. A user reported in 2022 that it failed as a plugin in another
  host.[^model-d-pc] That may have changed since.
- **MiniFreak V, Memory V, CZ V, DX7 V, and Ctrl-E:** nothing from the makers was found.

**The Roto-Control's buttons** (`docs/ROTO-CONTROL.md`, test 22). With an instrument of one page, under Bitwig's hash,
which the app then used, the arrow buttons sent nothing. They did send with a stand-in that said it had three pages and was sent
back to the middle one after each press. Under a hash of the project's own the right one has since been observed to go to a second
page past an instrument's one (test 26). The buttons under the knobs send nothing on a macro page unless they were learned under the
same plugin hash as an ordinary plugin. An instrument with 9 to 16 macros needs the arrows for its pages.

## 9. Assigning controls to knobs

Any knob can be given a control of the loaded instrument or, with LEARN, of one of its effects, with a name of the user's choosing.

1. With the Roto-Control in PLUGIN mode, press LEARN. The device shows its own learn screens.
2. Turn the knob to assign, and move the control in the window of the instrument or of the effect. The knob's screen takes the control's name.
3. Repeat for other knobs.
4. Press LEARN again to finish. The other names come back, and each new knob goes to its control's position.

In Settings, Instruments, the Knobs list shows a page of eight knobs at a time, under a note on both ways to assign them. There a control can be
chosen from a searchable list, renamed, or taken away again: a knob the user has assigned has a Restore Macro button where a macro belongs, and
otherwise Clear. Restore All Macros… clears what is assigned over a macro, after asking, and is there only when something is (Adam, 2026-12-26).
A name box shows the name the knob has, typed or not. A knob with a macro has no box, since its name follows the preset. No name box is selected
as Settings opens, and Escape takes back what was typed and leaves the box.

Undo and Redo in the Edit menu work on every change to the knobs since the instrument was chosen or the app was opened, also one made with LEARN, and name it (e.g.,
"Undo Clear Knob 3"). They do so only in the Settings window and while the Knobs list is there, which then shows the knob's page, so that nothing out of sight is
undone. Apple's HIG (Undo and redo) asks for the Edit menu, the name, and a visible result.

The app had an assigning mode of its own as well, Assign Knobs, with "Learning..." on the knob's screen. It was removed on
2026-12-25: two ways to do one thing, which looked different on the device, were confusing next to a list that can always be
changed (Adam).

**The rules.**

- One list, `KnobLayout`, says what each knob controls: a macro, an assigned control, or nothing. The macros have the
  first knobs. Assigning over one replaces it, and clearing the knob brings it back.
- Assignments belong to the instrument, not to the preset, and are in "Knob Assignments.plist". The Roto-Control stores
  only what it learns with LEARN, which the app doesn't use again. A file that can't be read is kept under another name, never over an earlier one.
  One with assignments this version can't use (e.g., for a knob past the last page) is copied before anything is saved.
- **An effect's control** (Adam, 2026-12-28) belongs to that one instrument in the list and is saved with it in "Instruments.plist", with the effect's place in the setup. So it
  stays with the effect when the effect is moved or turned off, and it goes when the effect is removed. On its knob it goes before a control of the instrument's own. Clearing the knob takes
  both away. While the effect isn't loaded or doesn't answer, the knob is blank and the Knobs list says "effect not loaded". Each effect is read on a queue of its own, so that one that
  is stuck doesn't hold up the instrument's knobs, except for up to 1 s after a change to them. Run with stand-in plugins,[^stand-in] and not yet with a real effect or the Roto-Control. The Knobs list
  doesn't offer the effects' controls yet, since that waits for a review of the screen.
- A control is saved with its number and the name the plugin gave it as it opened, before a preset was
  restored. Both must match. Where they don't, the knob is blank and the list says "not found", so that another
  control isn't moved. This can't catch an update that swaps the numbers of two controls with the same name. None of the
  lists in `docs/arturia-parameters/` has two such controls.
- The knob shows the name the user typed, or else the plugin's own, shortened as other names are.
- There are up to four pages of eight. Settings offers another page, an empty one, only when the ones before are full, and the Roto-Control
  has it once something is on it. A knob learned on a page that isn't there yet adds the page (since build 806).
  The device has been observed to go to such a page with its right arrow button while the app gave it one page, and to show it dark
  (`docs/ROTO-CONTROL.md`, test 26). Before build 806 the app dropped a knob learned there without a sign (Adam, 2026-12-26, with Pigments).
- The app knows which page the device shows by the numbers of the knobs it asks for. Under the project's own hashes the device has been
  observed to number the second page's knobs 9 to 16 and to send no page index with an arrow button. Under Bitwig's it sent
  the index, and the numbers were 1 to 8 on every page (`docs/ROTO-CONTROL.md`, tests 22 and 25). The app answers with the number it is asked for. From build 756, when
  the page went to a hash of the project's own, until 2026-12-26 it answered only 1 to 8, so a second page would have stayed blank (an
  inference: none was tried with those builds). Under Bitwig's hash before that, the second page worked (section 6).
- A knob with a new control goes to the control's value. A value or turn from before the change is dropped. Its turns
  count from the first one within 1,024 of 16,383 of the control's value, so the control moves by about 6% of its range
  at most when the knob is first turned.

**How LEARN works** (`docs/ROTO-CONTROL.md`, tests 23 and 24). Under the hash Bitwig's integration uses, pressing LEARN sent nothing, so the
app lists its page under one of its own.

- In learn mode a turned knob sends nothing. The app watches the chosen instrument and its effects, and no other instrument. It offers each control the user moves (LEARN PARAM), and the device answers with the knob
  that took it, or not at all if none was turned. The app sends nothing else until LEARN is off.
- After a knob was learned, the device asked for that knob alone under that hash. So the app lists the page under a new hash once
  LEARN is off. The number in the hash is kept in the app's preferences (`instrumentPageRound`). If it is lost, the app
  recognizes a hash that was used before by the parameter numbers it gave out, and goes on to the next.
- The device counts a learned knob from the first page's first, so the second page's third knob is the eleventh
  (`docs/ROTO-CONTROL.md`, test 25).
- While LEARN is on, the knob's screen shows the name the plugin gives the control now (since 2026-12-26). Until build 774 it was the
  name from when the plugin opened: "01 empty" for a macro of Ctrl-E's that the preset called "Timbre". The assignment still keeps that one.
- The assignment itself is the app's.
- If the instrument is changed or loaded again while LEARN is on, LEARN stays on at the device, and the new instrument's page
  comes once it is off.
- Not known: how many old hashes the device has room for. With Ctrl-E's two pages
  LEARN stayed on until it was pressed again. A stand-in with three pages had LEARN go off by itself (`docs/ROTO-CONTROL.md`, test 22).

**First use on the devices (2026-12-25).** Knobs 6 and 5 took "Env Amp Sustain" and "Wavetable 1 PM Amount", moved by hand in
Pigments' window, with the mode since removed (Adam's report and the log). Knob 6's assignment was there
again after the app was quit and reopened. With LEARN, knob 7 then took "Sample 1 Grain Size", and the names came back when LEARN was
pressed again (Adam's report and the log of build 756).
Knob 8 took "F2 Cutoff" from the list in Settings. Turning the knob moved the control, and moving the control in Pigments'
window turned the knob (Adam's report, build 757).
In the same run knob 5 took another control and knob 6 was cleared, with LEARN not used (the log). Adam probably did this in Settings, but
he doesn't clearly remember it. The app now logs each change of an assignment.

**Second session on the devices (2026-12-26).** Builds 764 to 766, with Ctrl-E 1.1.5, Model D 1.6.0, Serum 2 2.1.5, and Pigments
7.0.1.[^session2] What the devices and windows showed is Adam's report. The rest is from the logs.

- **The second page,** with Ctrl-E's 16 macros. It was blank at first (build 764) and showed "Macro 9" to "Macro 16" once the app followed the knobs' numbers
  (build 765). A knob turned there moved its macro. A new preset's names were right on both pages. Neither preset named a
  macro on page 2.
- **LEARN on the second page.** It stayed on. In build 765 the knob showed LEARNED but the app assigned nothing. In build 766
  knob 11 took its control.
- **Two knobs in one press of LEARN:** knobs 3 and 5, over macros 3 and 5.
- **A control moved before a knob was turned** was offered and drew no answer. Moved again once the knob had been turned, it was taken.
- **Preset changes,** one with LEARN on and a knob turned, and one afterward: nothing was offered or assigned. The assigned knobs
  took the new presets' names, apart from the one the user had named.
- **Another instrument chosen while LEARN was on.** Model D, in which the app finds no macros, loaded in place of Ctrl-E. LEARN stayed on, and knob 2 took
  "Cutoff Frequency" in the same press. Back in Ctrl-E, its assignments and the typed name were there again.
- **Serum 2.** Knob 8 took "Filter 1 Freq", over a macro, and moved it.
- **In Settings,** renaming a knob, clearing one, and Put Macros Back showed on the device. The list for choosing a control closed with Escape, narrowed
  as letters were typed, and took the row that was clicked.
- **The insertion point** was in the first name box as Settings opened, before anything was chosen. It was still there after a control was chosen from the list.
- **Pigments' settings panel** opened in full and closed again. On 2026-12-24 it had been cut off, since the app's window
  didn't follow the size the plugin asked for.[^presets]
- **The `NSTableView` warning** about a "reentrant operation" did not come in the run of build 766, with one control chosen from
  Ctrl-E's short list. It had been logged eight times in three earlier runs (builds 748, 756, and 757), and came four times in the run of build 772, with Pigments.

**Third session on the devices (2026-12-26).** Build 806, with Pigments 7.0.1 and the changes from the UI review of the Knobs section, which
Adam had found hard to understand and where he had changed a knob by accident: clearer column names, buttons only where they do something, a
shorter note, and Undo. With them went Host Instruments (section 1).[^session3] What the devices and windows showed is Adam's report. The rest is from the logs.

- **The arrow keys** moved the selection in the list of controls. In build 804 they had done nothing: while the list is open, macOS has been observed to send keys to
  the Settings window, not to the list's own, and the app took them only from the list's.
- **LEARN on a new page,** with Pigments' one page shown. Knob 3 on the dark second page took "Env Amp Decay", and "Env Amp Attack" in a second try. Once LEARN was
  off, the device had two pages and was on the second, the knob moved its control, and Settings had a Page 2 with it. The arrow buttons then moved between the two pages.
- **Undo and Redo** by Command-Z and Shift-Command-Z. Two undos took away the knob learned on page 2, and the page with it, and brought back a knob cleared
  by accident on page 1. Redo cleared that one again. A rename was undone too, and Escape in a name box brought back the old name.
- **Deactivated,** with Bitwig Studio open, Pigments gave PLUGIN mode to Bitwig Studio's instrument. Activated, it had it again.
- **Quit while deactivated and opened again,** the app left Pigments deactivated. Once it was activated, page 2 was there and its knob moved its control.
- **Quit with Pigments active,** after the test, the app asked first, saved Pigments' state, and stopped its audio. The log shows no fault.

**Left to do** (2026-12-26):

- Swift's `auAudioUnit` and `audioUnit`, by which the app reaches a loaded plugin, are deprecated from macOS 27.0 in favor of `withAUAudioUnit` and
  `withAudioUnit`, which exist only from macOS 27.0 (macOS SDK 27.3). They work, and the app needs them for macOS 13 to 26;
- a mark on the menu-bar icon when an instrument has no sound. It has one now only when the instrument quit, didn't load, or isn't responding;
- the `NSTableView` warning. A small test window with a SwiftUI list of 2301 rows, and none of the app's code, gave it when the list opened
  and when a search was cleared; so does one of 18 rows, less often. Closing the list later (build 764) was therefore no fix. macOS says that the
  warning will become an assertion. A scroll view with a lazy stack gave none, so the list for choosing a control is one since 2026-12-26, with
  arrow keys of the app's own (`ArrowKeys` catches them, and `ControlSearch` moves the selection): up and down select a row while the search box
  keeps the insertion point, and Return chooses it. In 40 openings of each list, 20 with 2301 rows and
  20 with 18, the old one gave the warning 80 times and the new one never (2026-12-26). Channel Layout in Settings still has a SwiftUI list. Whether the warning has ever come from it is not recorded;
- a second page whose macros the preset names;
- a real press of Return in the list of controls;
- whether an assigned knob goes to its control's value after a preset change. The names were seen to follow (2026-12-26);
- LEARN on the third and fourth pages, and for a knob other than the third on the second. The count from the first page is an inference there;
- LEARN on a later page while an instrument with fewer pages loads. By a probe of the code, a knob learned there is
  assigned in the new instrument and its page is added (since build 806). It has not been tried on the devices;
- a button under a knob turned to while LEARN is on. The app assigns knobs only, and what the device shows then has not been looked at;
- controls with a few fixed positions. The app offers every control as continuous;
- how many learned hashes the device holds, and what it does past that;
- MODE, the tape button, and unplugging while LEARN is on;
- not part of LEARN: names in capitals that are too wide for a knob's screen. "GRANULARSOLO" (Serum 2's "GRANULAR SOLO", fitted to 12
  characters) was cut off at both ends (Adam's photo, build 764, 2026-12-26). The fitting counts characters (`docs/NAME-FIT.md`), but the
  screen's letters differ in width, and capitals are wide.

**How the app knows which control was moved.** A host can be told in three ways: the parameter observer, the automation
observer (touch, value, and release), and Audio Unit events.[^assign]

| Instrument | One control set by the host | A control moved by hand | A preset change |
|---|---|---|---|
| Pigments 7.0.1 | Reported alone, with no touch | Three controls, each reported alone in all three ways, with a touch and a release | Nothing reported as moved |
| Serum 2 2.1.5 | Reported alone, with no touch | Filter 1 Freq, reported in all three ways, with a touch and a release. Filter 1 Drive was moved in the same burst once | Not tried |
| Model D 1.6.0 | Not tried | Cutoff Frequency was taken with LEARN on (build 766). In which of the ways it was reported was not recorded | Made by the host, a factory preset: 68 of 70 parameters at once, twice; the six listed each time had a touch, a value, and a release |

So a touch alone proves nothing. `MoveDetector` waits 0.25 s after the first value and takes a control only if it is the only one that
moved, or the only one touched among four at most. It takes nothing for 1 s after many have moved or after a preset
notice, and it ignores what the app has set itself. A preset that
reported its first control more than 0.25 s before the rest, with no notice, would have that control offered, and so would a control that a plugin moves
by itself. None has been seen, and the device takes an offer only for a knob turned in learn mode. The app uses the two observers. The Audio Unit events told no more in
these runs, and Model D refused one registration for each of its parameters.

Parameters that the plugin marks as not writable, such as Pigments' "Next Preset", can't be assigned.

**Checked without anyone at the controls.** `sbdev instrument NAME --assign CONTROL` puts a control on the first knob after the
macros, sets it, and reads it back, also in a second copy given the first one's state. It passed with Pigments ("F1 Cutoff"), Serum 2 ("A Level"),
and Model D ("Cutoff Frequency"). Nothing the check set itself was taken for a control moved by hand.[^assign]

[^session]: Builds 715 to 723 of the app from `make-app.sh`, on macOS 27.2.1, with Pigments 7.0.1, Serum 2
    2.1.5, Acid V 1.1.5, Kontrast 1.17.0, Mariana 1.2.0, Phase Plant 2.4.6, and Ctrl-E 1.1.5. Counted by a script over the seven logs. What
    was seen on the devices is Adam's report.
[^session2]: Builds 764 to 766 of the app on macOS 27.2.1, with a recording of what the Roto-Control sent (`sbdev midi`), counted by a
    script. The touches in Serum 2 are from `sbdev presets --moves`, the same day. The logs are kept outside this repository.
[^session3]: Build 806 of the app on macOS 27.2.1, opened twice with `--log-relay`, which logs the messages between the app and the Roto-Control. The logs
    are kept outside this repository. Which window the arrow keys were sent to is from a log of build 804, the same day.
[^overloads]: Counted by a script over the ten logs of builds 715 to 730 of the app, 2026-12-23. The last
    log overlaps the start of the overnight check by a few minutes. It has no overloads.
[^longer]: Build 734 of the app, on macOS 27.2.1, with Pigments 7.0.1 and a Digiface AES at 48,000 Hz. Counted by
    a script over its log: 720,995 cycles at 64 samples, and 1,203,618 at 128 samples (53.5 minutes, much of it
    without playing, with 13 preset changes in all) and no overload.
[^keylab]: The same run. `sbdev midi` recorded each of the KeyLab 61 mk3's ports, and a script counted the
    messages. The DAW program was recorded separately, later in the same run. The program used before it
    was not noted.
[^airteq]: Airteq 1.0.2 in build 736 of the app, 2026-12-24, on macOS 27.2.1. Adam read the names in Airteq's window for
    three of the presets. For the other two, the starting preset's own description says that its macro 1 is
    linked to Air, and the last has the same names as the one before it. The notices are from the logs of
    builds 730, 736 (loaded without a saved state), and 737 (loaded with one).
[^defaults]: Read on 2026-12-27 in the installed instruments' interface and factory preset files, and in a state of
    Memory V 1.0.0 that the app had saved, with "Zouk Lead" loaded and all four labels empty. In the factory
    presets of the other five, the labels were empty in 10 of Jup-8000 V's, 5 of Synthx V's, 1 of Pure LoFi's,
    and none of SEM V3's and Pure SUB's. The names were seen in Memory V's window for one preset
    (`docs/ARTURIA.md`, section 4), and not in the other five's.
[^two-parts]: 2026-12-28, on macOS 27.2.1, with three test programs. The first two were run once with each instrument, and the third
    once with Analog Lab V. Each loads the instrument in a process of its own, with no window and no sound output, and reads and sets some of its parameters. The second and third used the
    app's code for finding and reading the macros (`InstrumentMacros` and `HostedKnobs`). The second measured the level and brightness of a note
    rendered to memory with a parameter at 0.05 and at 0.95. MiniFreak V 5.1.2, as it opened and, in the second, with two
    factory presets. Analog Lab V 5.12.6, as it opened and with factory presets put in its state in turn: three with one part
    and two Multis in the first and third, and the same but for one with one part in the second.
[^names-sitting]: 2026-12-28, build 858 of the app on macOS 27.2.1, with a Roto-Control in PLUGIN mode, MiniFreak V 5.1.2, and Analog
    Lab V 5.12.6. The results are Adam's report, given as "yes" to what each step described, and as "knob and screen are in sync" for MiniFreak
    V. The names of the presets were not reported. The setup saved before the first freeze held a Multi. The app wrote no log.
[^late]: `sbdev instrument` and small test programs, 2026-12-24, on macOS 27.2.1. The same plugins reported
    the value at once in other runs. Leaving out the reading of the state, the preset's name, the texts, or
    the names, or asking one question at a time, did not reliably prevent it.
[^lost]: 2026-12-27, on macOS 27.2.1, with a test program that loads one instrument in a process of its own, plays it to
    BlackHole 2ch with a buffer of 64 samples, and reads the value back 0.06 s after each set, 20 times for each order. The
    six took 0 of 20 values scheduled right after a note-off and 0 of 20 right after a control change. They took all
    20 scheduled alone, before the note-off, 3 ms after it, or sent again 0.02 s later. The ones that took it either way:
    Pigments, Acid V, Buchla Easel V, Clavinet V, VOX Continental V2, Vital, Serum 2, and Manis Iteritas. Runs in which
    the audio didn't start were left out and made again. `sbdev instrument` sets macro 1 right after a note-off. Without the
    value sent again, Memory V's second copy had the old value in most runs. With it, the copy had the new one in all of them.
## 10. Several instruments, effects, and the tempo

Stage B, built on 2026-12-28 to an outline that Adam decided on 2026-12-23 and 2026-12-24. The first three of eight parts of a session with real plugins and the Roto-Control were run that day with build 874 ("First session", below). What follows describes the code. What it expects of macOS, the plugins, and the
Roto-Control is an inference where it carries no footnote.

**Several instruments.** Up to eight, one page of the Roto-Control's plugin list. Each has an `AVAudioEngine` of its own and plays to its
own pair of outputs, so that levels, pans, and mutes stay in TotalMix FX. A new one gets the next free pair and the keyboards of the last one in the list. Each has its own list of MIDI
inputs, and an input that is on two lists plays both instruments. The buffer size is one for all, since it is the device's. Two copies of one instrument share their knob
assignments, and the second is called, e.g., "Pigments 2".

**On the Roto-Control.** The active instruments are the plugin list, in the order of the list in Settings. Holding SEL shows their names, and a press chooses one:
its macros go on the knobs, and Settings shows it. Choosing one in Settings gives it the knobs too. One that is loading or has stopped keeps its place, with blank knobs. Each has
pages under a hash of its own, since the device stores what it has learned under the hash (section 9).

**Loading.** Plugins load one after another, so that a new process can be told to be the new plugin's. The next one goes on once macOS has answered, or after 20 s. macOS has been observed
to put a second instrument in the process of the one before (section 3), and to run Analog Lab V, Pigments, ValhallaDelay, and ValhallaRoom, all version 2 plugins, in one process.[^stage-b-sitting] If one of them crashes, all should stop (an inference). So a process that may hold more than one plugin is never ended. A plugin that hangs in such a process is
left as it is.

**Effects.** Up to eight after each instrument, in the order of the list, each an Audio Unit of the type `aufx` or `aumf` in a process of its own, with its own window and
saved state.

- An effect that is turned off is told to pass the sound on (`shouldBypassEffect`). If it doesn't take that, the audio is started again without it.
- An effect that fails to load, stops by itself, or refuses the audio format is left out, and the instrument plays without it.
- Adding, removing, or reordering effects stops that instrument's sound for a moment, since the engine is started again. Before it stops, the instrument, each effect in the
  chain, and each effect that is to join must have answered a question, as in stage A for the instrument alone. An effect that doesn't answer doesn't join. While several effects load, the app waits up to 5 s for all of them, so that the sound stops once.
- An effect that doesn't answer is offered for loading again. Its process is ended if it is known for certain. If the audio runs through the effect, the whole instrument is loaded again, with its present
  sound and its other effects' settings, and the old copy is left as it is, since the audio holds both.

**The tempo.** One for all instruments and effects, set by hand (20 to 400 BPM) or taken from the MIDI clock of a chosen source.

- A plugin is told through `musicalContextBlock` and `transportStateBlock`, for each buffer: the tempo, the position in beats, 4/4, and whether the transport runs. They are set before the engine starts, since Apple's header says that a plugin should read them before it renders. Two stand-in plugins in the test program get them that way.[^stand-in] Whether they
  reach a plugin in a process of its own is not known.
- With the tempo set by hand the transport stands still. With a clock, the clock's start, stop, and continue move it (Adam, 2026-12-28).
- Each instrument has a choice of its own in Settings, “MIDI clock”: “Tempo and Start/Stop”, “Tempo Only”, or “Off”, which is the tempo set by hand (Adam, 2026-12-28).
  Its effects follow it. The choice takes effect without a gap in the sound, and it is dimmed while no clock is chosen under All Instruments. Not yet run with a plugin.
- The tempo comes from a line through the last 96 ticks (four beats), so that jitter doesn't show in it. After six ticks in a row that are more than 2.5 ms off the line, all to the same side, the line starts again.
- If no tick comes for 0.5 s, the clock counts as lost. The tempo then stays at the one the clock last gave or, if it gave none, the one set by hand.

**Stop All Notes,** in both menus, sends every instrument a note-off for each note it was sent, the pedals up, and "all notes off" and "all sound off" on each channel that was used.

**First session on the devices (2026-12-28),** with build 874, Analog Lab V, Pigments, and a buffer of 128 samples.[^stage-b-sitting]

- **Two instruments at once** played from one keyboard. Some static went away with another preset. macOS logged two overloads in the first minutes, 0.9 s apart, and none in the 3 min 40 s after them.
- **MIDI inputs:** a keyboard unchecked for Pigments played only Analog Lab V, and played both once it was checked again.
- **SEL** chose either instrument, both ways, with its names and positions on the knobs. LEARN then put Delay Volume on Analog Lab V's knob 5.
  In a first try the control was moved in the window of the instrument that didn't have the knobs, and nothing said so.
- **Effects:** ValhallaDelay and ValhallaRoom were heard on Pigments, were reordered, and could be turned off and on. Adding one while a chord was held and then let go left no note behind.
  It also ends a note that is still held, since every note is ended once the audio is back.
- **LEARN took no control of ValhallaDelay's.** It watched only the instrument then (section 9).
- **An effect that quits:** Animoog Z Effect, a version 3 plugin, ran in a process of its own. That process was ended while Pigments played. The app started the audio again without it 10.3 s later and showed the effect's
  warning. The wait is macOS's, which tells the app that late (section 3). Reload brought the effect back in about 2 s.

**To try on the devices:**

- three instruments at once, and what the buffer size must be then;
- an effect's control on a knob, with LEARN;
- Analog Lab V's knobs 5 to 8 and its sliders on page 2, with a Multi and with one part;
- "MIDI clock" for each instrument;
- a version 3 instrument (e.g., Model D) loaded after a version 2 one, whose process then ends: the app must say that it stopped;
- a chord held while the audio interface is unplugged and let go before it is plugged in again: no note may stay;
- the tempo and the transport in an arpeggiator and in a delay, by hand and from a clock;
- quitting and reopening with several instruments and effects;
- the Settings tab and the menus, for the UI review.

[^lab-map]: Read on 2026-12-28 from the 1,528 files under `/Library/Arturia/Presets/Analog Lab V` that have a table of controller mappings
    (`__HW_Mapped__0` to `__HW_Mapped__19`), without loading the plugin. In the last table of a file that isn't empty, entries 1 to 8 are the
    window's knobs in the order 1, 5, 2, 6, 3, 7, 4, 8, entry 9 is Master, and entries 11 to 19 are the sliders. That order, and that a
    parameter's number in the table is the one a host gets, were checked against the values and the window of one Multi. For a preset
    with one part both are inferences. 1,385 of the tables were of one part and 143 of two.
[^stage-b-sitting]: 2026-12-28, 6:59 to 8:01 p.m. PST, build 874 (commit `d6dc3f8`), macOS 27.2.1. What was heard and seen is Adam's report. The processes, the times, and the overloads are from macOS's log and the list
    of processes.
[^arturia-28]: Read on 2026-12-28 and 29 on Adam's Mac: `plugin.prefmidi.xml` of Pigments, `plugin.pref.xml` of Pigments and Analog Lab V, `controllers.prefmidi.xml` of Analog Lab V, and `controllers-common.prefmidi.xml` of Analog Lab V, Pigments, Memory V, CZ V, DX7 V,
    MiniFreak V, B-3 V2, and Mini V4.
[^arturia-28-forum]: [A thread on Arturia's forum](https://forum.arturia.com/t/bug-report-alv-changes-preset-previous-next-in-my-playlist-when-receiving-midi-cc-28-and-29/5693), 2024.
[^arturia-pc-forum]: [A thread on Arturia's forum](https://forum.arturia.com/t/midi-pc-implementation-flawed/8521), 2025, mainly on the AstroLab, which it says works as Analog Lab does. Arturia's own support article couldn't be read.
[^model-d-pc]: [A thread on BeepStreet's forum](https://forum.beepstreet.com/discussion/comment/41770/), November 2022.
[^prototype]: `sbdev host`, runs 1 to 13 and its self-checks, 2026-12-23, on macOS 27.2 with Pigments
    7.0.1 and Serum 2 2.1.5: `docs/OWN-HOST-PROTOTYPE.md` on the
    [own-host branch](https://github.com/adambier/performance-bridge/blob/own-host/docs/OWN-HOST-PROTOTYPE.md).
[^check]: `sbdev instrument`, and a debug build of the app quit with Pigments loaded, 2026-12-23, on macOS
    27.2.1, playing to BlackHole 2ch at 48,000 Hz with buffers of 64 and 128 samples.
[^named]: Of the 89 products listed in `docs/arturia-parameters/`, 25 have been observed to have those four
    names in a row and no "Macro 1" (e.g., Acid V 1.1.5). Read from the Audio Units on 2026-12-23: Piano V3
    3.3.4 has Brightness, Timbre, Dynamics, and St. Width, Wurli V3 3.0.4 has Brightness, Slapback, Time, and
    Movement, and both give the same four as macro labels in their state. B-3 V2 2.9.5 has Brightness,
    Drive, Time, and Vibrato. Its state gave no labels, so that those are its macros is an inference. The
    eight Augmented instruments have Morph, Color, Time, and Motion, which Arturia's own controller files
    assign as macros 1 to 4 (`docs/ARTURIA.md`). VOX Continental V2 2.13.4 has Timbre,
    Drive/Reed, Tremolo, and Vibrato, as its own mapping file names its macros. Clavinet V 1.13.4 has Tone,
    Timbre, and Time, and after them a second "Key Release Noise". Its mapping file names a fourth macro,
    Movement, which isn't among the parameters it gives a host. Both were read from the Audio Units on 2026-12-27.
[^survey]: 111 instruments loaded one after another, each in its separate process, with no window and no sound
    output, on the night of 2026-12-23 on macOS 27.2.1. The names are as the Audio Units gave them as they
    opened.
[^numbers]: Read from the Audio Units on 2026-12-23: Phase Plant 2.4.6 with a preset loaded, and Surge XT
    1.3.4 and Ctrl-E 1.1.5 as they open. Ctrl-E's names after a preset change are from the log of build 728 of
    the app, the same day, in which it also answered for its state after each of three notices.
[^hang]: Builds 723 and 725 of the app, 2026-12-23, on macOS 27.2.1. With 723 the app froze. With 725, which
    asks away from the main thread, it went on and said that Ctrl-E wasn't responding, and once more later in the same run. Samples of the
    plugin's process showed the same picture both times: its main thread waiting inside Ctrl-E, and the
    request for the state waiting inside UVI Player, which Ctrl-E had loaded. That the two wait for each
    other, and that the request sets it off, are inferences. The fourth time, with build 783 on 2026-12-26, a sample showed the same picture. Also checked with
    `sbdev instrument Pigments --stop-process`, which stops the plugin's process.
[^classinfo]: 2026-12-26, on macOS 27.2.1, with a test program that loads Ctrl-E in a process of its own, restores a state that Logic Pro 13.0.1
    had saved, and asks for it back, and with samples of the plugin's process. In Logic Pro, presets saved about 2 s after they were loaded did
    not stop it (five tries, Adam's report). Neither the property nor `AudioUnitGetProperty` is marked as deprecated in the macOS SDK 27.3, whose
    `AUAudioUnit.h` names the property as what `fullState` is bridged to.
[^bare]: 2026-12-23, on macOS 27.2.1. As a bare executable with its window
    open, no load worked (10 tries; it was confirmed to be in front in the 2 where that was recorded). As an app
    bundle confirmed to be in front, one load worked with a bundle identifier and one without. With no
    window open, the bare executable loaded it each time (6 tries).
[^presets]: 2026-12-24, on macOS 27.2.1, with Pigments 7.0.1 and Serum 2 2.1.5, each in a process of its own. Counted
    by a script over the logs of `sbdev presets` and of build 738 of the app. What was seen in the plugins'
    windows is Adam's report.
[^ellipsis]: Apple Human Interface Guidelines, 2008 edition, "Using the Ellipsis Character", read in a [copy](https://leopard-adc.pepas.com/documentation/UserExperience/Conceptual/AppleHIGuidelines/XHIGText/XHIGText.html) on 2026-12-26. It names Quit and Close as commands without one, since they ask only in some cases. The current HIG (Menus) asks for an ellipsis where more information or a further choice is needed, and doesn't mention confirmations.
[^activate]: Bitwig Studio's user guide, [Intro to Tracks](https://www.bitwig.com/userguide/latest/intro_to_tracks/) (Activate and Deactivate) and [Plug-in Handling and Options](https://www.bitwig.com/userguide/latest/vst_plug-in_handling_and_options) (Reload Plug-in); Apple, [About dynamic plug-in loading in Logic Pro for Mac](https://support.apple.com/en-us/101962); Ableton, [Working with Instruments and Effects](https://www.ableton.com/en/live-manual/12/working-with-instruments-and-effects/) (Activator toggles). Read 2026-12-26, the first through a search summary.
[^assign]: `sbdev presets --moves` and `sbdev instrument --assign`, 2026-12-24, with Pigments 7.0.1, Serum 2 2.1.5, and Model D 1.6.0, each
    loaded in a separate process. Only Pigments was moved by hand. The logs are kept outside this repository.
[^stand-in]: `Tests/InstrumentHostTests/HostedPluginTests.swift`: Audio Units written for the test, in the test program's own process, rendered
    offline by an `AVAudioEngine`. No sound device and no maker's plugin is involved.
[^freeze-runs]: A test program built from the app's code at commits `47678f6` (build 858) and `d9d3960`, from the second with its listeners on the main thread, and from the finished code, 2026-12-28, on macOS
    27.2.1 with Analog Lab V 5.12.6. The logs are kept outside this repository.
[^held-note]: The same program with the code at `d9d3960` and with the finished code, one run each, at volume 0. A note was played through a virtual MIDI port, Apple's AUDelay was
    added, and the loudest sample leaving the instrument was measured.
[^freeze]: Samples of the app and of the plugin's process, taken during each of the two freezes on 2026-12-28 on macOS 27.2.1, and small test programs with a stand-in Audio Unit in their own process, run the same day. They are kept outside this repository.
[^folder]: macOS's own log on 2026-12-28, build 874, macOS 27.2.1: the plugins' process began to host Pigments 7.0.1 at 7:05:40.17 p.m. and asked for the Downloads folder at
    7:05:40.64, with Performance Bridge named as the responsible app. Access was granted at 7:05:43.44. A search of the app's code finds nothing that reads the folder.
