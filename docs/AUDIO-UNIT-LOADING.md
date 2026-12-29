# How Performance Bridge loads an Audio Unit

This page is for a plugin's developer, or anyone else who wants to see what this app does as a host. The app can load several software
instruments (Audio Units of type `aumu`) and, after each, effects (`aufx` and `aumf`). This page calls them all plugins. The
feature is in development. It is not in a released version yet, and it is off until you turn it on (below).

Most of the code is in [`InstrumentPlayer.swift`](../Sources/InstrumentHost/InstrumentPlayer.swift) and
[`PluginLoader.swift`](../Sources/InstrumentHost/PluginLoader.swift). The names in parentheses are functions and types there. Effects are handled in the same way in
[`EffectPlayer.swift`](../Sources/InstrumentHost/EffectPlayer.swift), with their own names for the steps. The audio engine is in [`InstrumentAudio.swift`](../Sources/InstrumentHost/InstrumentAudio.swift), and the save times are in
[`InstrumentSetup.swift`](../Sources/InstrumentHost/InstrumentSetup.swift) (`SaveSchedule`). [`INSTRUMENT-HOST.md`](INSTRUMENT-HOST.md) has
the full record, with the evidence for what is said here about macOS and plugins.

Performance Bridge is not affiliated with or endorsed by the makers of the plugins named here.

## Loading

1. **Find the plugin** (`component`). `AVAudioUnitComponentManager` gives the component. Its `isV3AudioUnit` flag says whether the plugin is
   version 2 or 3.
2. **Load it in a process of its own** (`instantiate`). The app calls `AVAudioUnit.instantiate(with:options:)` with `.loadOutOfProcess`,
   away from its main thread. Plugins load one after another.
3. **Restore the saved state, if there is one** (`loaded`). The app sets `AUAudioUnit.fullState` from a background queue, for version 2 and
   version 3 alike.
4. **Listen for changes** (`ReadyPlugin`). On a queue of its own, the app observes `AUAudioUnit.currentPreset` and adds an observer to the
   parameter tree (`PluginListener`). It then asks, away from its main thread, for `scheduleParameterBlock`, `scheduleMIDIEventBlock`, and the
   preset's name. If steps 3 and 4 take more than 10 seconds, the app says that the plugin isn't responding.
5. **Start the sound** (`start`). The app sets the format of the plugin's first output bus (stereo, at the output device's sample rate),
   after `deallocateRenderResources()` if the plugin was ready to render. It then connects the plugin to an `AVAudioEngine` and sends notes to
   its `scheduleMIDIEventBlock`. For an effect it sets the first input bus too. It sets `musicalContextBlock` and `transportStateBlock` before the
   engine starts.
6. **Show the window** (`showWindow`). It opens once a newly chosen plugin has loaded, unless that is turned off in Settings, or when the
   user asks for it. The view comes from `requestViewController` and goes in an ordinary `NSWindow`.

## Asking for the state

The app asks for the state on a background queue, one for each plugin, one request at a time (`PluginState`). Its main thread doesn't wait for the answer,
except when the app lets the plugin go (`settle`): then it waits for up to 3 seconds.

| Plugin | Call |
|---|---|
| Version 2 | `AudioUnitGetProperty` with `kAudioUnitProperty_ClassInfo` |
| Version 3 | `AUAudioUnit.fullState` |

The app asks mainly at these times:

- once the plugin has loaded;
- to save a change, once 2 seconds have passed with no further change and no note, or 60 seconds after the first unsaved change (the
  window closing or losing the keyboard counts as a change);
- before it lets the plugin go;
- for a plugin whose state holds the preset's name in a form the app can read, also 0.1 seconds and 1 second after a preset change.

After a preset change in any other plugin, the app asks at those two moments only for the preset's name, with `AudioUnitGetProperty` and
`kAudioUnitProperty_PresentPreset`. The request for the whole state is then the one that saves the change.

If there is no answer after 10 seconds, the app says that the plugin isn't responding and offers to load it again. Before it loads the
plugin again or lets it go, it ends the plugin's process, if it knows which one that is. A plugin stopped in a debugger is treated the
same way.

Separately, on a queue of its own (`HostedKnobs`), the app reads the values and names of the plugin's macros and of the controls the user
has assigned, several times a second. These requests can overlap one for the state.

**Why version 2 plugins are asked differently.** Until commit
[`c07ae42`](https://github.com/adambier/performance-bridge/commit/c07ae42) (December 26, 2026), the app used `fullState` for every plugin.
On macOS 27.2.1, with Ctrl-E 1.1.5 (a version 2 plugin) in a process of its own, a request for the property has been observed to reach the
plugin on its process's main thread, and one for `fullState` on a background thread. In both cases the host asked from a background queue.
With some of its presets loaded, Ctrl-E has been observed to answer the first and not the second. Other version 2 plugins may differ. The
cause has not been confirmed.

## Trying it

These commands build the app and turn the feature on. They need macOS 13 or later, Xcode or its Command Line Tools, and, for the first
build, a network connection:

```bash
git clone https://github.com/adambier/performance-bridge.git
cd performance-bridge
./make-app.sh debug
defaults write org.biers.performancebridge showsInstruments -bool true
./"Performance Bridge.app"/Contents/MacOS/PerformanceBridge
```

Run this way, the app prints a log in Terminal, with a line for each state it reads. Click the app's icon in the menu bar, choose
Settings…, and add the plugin in the Instruments tab. You can skip the Setup Guide that opens the first time: TotalMix FX and a
hardware controller aren't needed to load a plugin.

To see the app ask with `fullState`, run `git checkout 47d77cd` before `./make-app.sh debug`. That is the last commit before the change.
