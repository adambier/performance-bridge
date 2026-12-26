# TotalMix FX Global OSC: what this project relies on

This is a working reference for the parts of TotalMix FX's Global OSC interface that Performance Bridge
uses, with the evidence for each statement. It is written in this project's own words; it is not
a copy of RME's documentation.

**How sure each statement is.** A statement that rests on a source has a footnote saying where it
comes from: RME's documents, information from the project's owner, or a test against TotalMix FX,
described in section [6](#6-tests) with the TotalMix FX version, the interface, and the settings used.
In the test records (section 6), a plain statement describes what that test found. A statement
with neither a footnote nor a test record behind it is an inference, and says so.

[^rme-doc]: RME's Global OSC protocol document for TotalMix FX 2.1 beta 2, revision 2026-07-21.
    It is not included in this repository.
[^rme-manual]: The TotalMix FX chapter of RME's Digiface AES User's Guide (PDF dated 2023-11-20).
    It predates Global OSC, so it describes TotalMix FX's settings, not this protocol.
[^lock-remote-manual]: The TotalMix FX chapter of RME's Digiface AES User's Guide calls it "Lock
    Remote to submix" on "the OSC page of TotalMix FX's preferences".
[^manual-live-mode]: The TotalMix FX chapter of RME's Digiface AES User's Guide: Live Mode replaces
    Solo with PFL.
[^manual-cue-pfl]: The TotalMix FX chapter of RME's Digiface AES User's Guide: the Cue/PFL to
    setting also routes PFL.
[^rme-web-osc]: RME's manual at docs.rme-audio.com, Settings, OSC.
[^rme-web-control-strip]: RME's manual at docs.rme-audio.com, Control Strip.
[^rme-web-control-room]: RME's manual at docs.rme-audio.com, Control Room strip.
[^m32-meters]: RME's [M-32 AD Pro manual, "Meter to dB"](https://docs.rme-audio.com/m32ad/020-4r_meter_to_db/).
[^rme-forum]: A post by RME's staff on
    [RME's user forum](https://forum.rme-audio.de/viewtopic.php?id=36883).
[^adam]: Information from Adam, the project's owner, from his use of TotalMix FX, without a published
    source cited here.
[^adam-1031]: Information from Adam, the project's owner, 2026-10-31, from his use of TotalMix FX,
    without a published source cited here.
[^adam-confirmed]: Confirmed by Adam, the project's owner, 2026-10-31.
[^adam-screenshots]: Adam's screenshots of TotalMix FX, 2026-10-31.
[^settings-copy]: Adam's copy of TotalMix FX's settings folder, 2026-10-31, made at about 18:36.
[^settings-file]: Adam's TotalMix FX settings file, 2026-10-31.
[^hide-log]: Adam's log of test 8's run, `logs/hide-test.log` in the project folder, 2026-10-31.
[^sbdev-code]: This project's code, `Sources/sbdev/main.swift`.
[^test-1]: Test 1 (2026-10-28), section 6:
    [what TotalMix FX sends](#test-1-2026-10-28-what-totalmix-fx-sends).
[^test-2]: Test 2 (2026-10-28), section 6:
    [what TotalMix FX accepts](#test-2-2026-10-28-what-totalmix-fx-accepts).
[^test-3]: Test 3 (2026-10-28), section 6: [what TotalMix FX sends with "Send faders in linear scale"
    on](#test-3-2026-10-28-what-totalmix-fx-sends-with-send-faders-in-linear-scale-on).
[^test-5]: Test 5 (2026-10-28), section 6:
    [does TotalMix FX echo a command?](#test-5-2026-10-28-does-totalmix-fx-echo-a-command).
[^test-7]: Test 7 (2026-10-30), section 6: [color indexes](#test-7-2026-10-30-color-indexes).
[^test-8]: Test 8 (2026-10-31), section 6: [a channel hidden from OSC Controller
    4](#test-8-2026-10-31-a-channel-hidden-from-osc-controller-4).
[^test-9]: Test 9 (2026-10-31), section 6, recorded under
    [test 8](#test-8-2026-10-31-a-channel-hidden-from-osc-controller-4).
[^test-11]: Test 11 (2026-10-31), section 6: [hiding and showing a channel sends
    nothing](#test-11-2026-10-31-hiding-and-showing-a-channel-sends-nothing).
[^test-12]: Test 12 (2026-11-01), section 6:
    [two interfaces at once](#test-12-2026-11-01-two-interfaces-at-once).
[^test-13]: Test 13 (2026-11-01), section 6: [when TotalMix FX writes its settings file, and how it
    records hiding](#test-13-2026-11-01-when-totalmix-fx-writes-its-settings-file-and-how-it-records-hiding).
[^test-15]: Test 15 (2026-11-01), section 6: [playback names](#test-15-2026-11-01-playback-names).
[^test-17]: Test 17 (2026-11-01), section 6: [fader group 1](#test-17-2026-11-01-fader-group-1).
[^test-20]: Test 20 (2026-11-02), section 6: [changes made in TotalMix FX's
    window](#test-20-2026-11-02-changes-made-in-totalmix-fxs-window).
[^test-21]: Test 21 (2026-11-02), section 6: [the Cue/PFL to
    menu](#test-21-2026-11-02-the-cuepfl-to-menu).
[^test-22]: Test 22 (2026-11-02), section 6: [no answer to a PFL, Live Mode off or
    on](#test-22-2026-11-02-no-answer-to-a-pfl-live-mode-off-or-on).

**Status.** Twenty-two tests so far (section 6). Tests 1–5 cover what TotalMix FX sends with "Send
faders in linear scale" off and on, and the fader messages it accepts; the later ones cover hiding,
the control room, settings files, names, groups, and the marks and wheel scales the hardware
controllers copy.

## 1. Connection

- **Version.** Global OSC needs TotalMix FX 2.1 or later; earlier versions don't have it, and release candidates of 2.1 or later also work.[^adam-1031][^rme-doc] RME writes the version with a two-digit minor number ("1.96", "2.10"), so it reads as a decimal: "2.10 (1)" is version 2.1 (inference from the version strings seen). TotalMix FX doesn't send its version over Global OSC (`/status/device` gives the interface's name and ID, e.g., "Digiface AES (52103031)", but no version[^test-1][^test-9]), so the app reads it from TotalMix FX's app bundle (`Info.plist`; reading TotalMix FX's files is always allowed, Adam, 2026-10-31; which key holds the version hasn't been checked on a Mac).
- TotalMix FX receives on its "incoming" port and sends to its "outgoing" port. Both ports, and the address of the computer that receives TotalMix FX's messages, are set in TotalMix FX's Mixer Settings window, on its OSC tab: Options → Mixer Settings… (shortcut F3).[^adam-screenshots] The Mixer Settings window's labels are "Port (incoming)" and "Port (outgoing)" under "Totalmix FX OSC Service" (TotalMix FX's capitalization, seen in Adam's screenshot of the OSC tab) and "Remote Controller Address". Performance Bridge's defaults are localhost, incoming 7001, and outgoing 9001. RME's manual gives 7001 or 8000 (incoming) and 9001 or 9000 (outgoing) as typical values, not as defaults;[^rme-web-osc] TotalMix FX's own defaults haven't been checked. On Adam's Mac, controllers 1–4 are set to 7001/9001 through 7004/9004,[^settings-file] which are his choices, not evidence of a default.
- **The OSC menu items** (Options menu; checked on screen[^adam-1031]). The menu lists "Enable MIDI Control", "Submix linked to MIDI Controller", "Enable OSC Control", and "Submix linked to OSC Controller" (a submenu with items 1, 2, 3, and 4, one per controller, all checked on this Mac[^adam-screenshots]). The RME manual names the item "Enable MIDI / OSC Control" and does not list the OSC submenu; the running TotalMix FX's labels are the ones used here.
  - "Enable OSC Control" was checked on Adam's Mac.
  - Mixer Settings' OSC tab has "Select Controller" 1–4 with an "In Use" box, the two address groups described above, "Send Level Data", "Peak Hold", "Lock Remote to Submix", "Number of faders per bank", "Compatibility (Mode)" (set to "Global OSC"), and a "Details" button.
  - The Details window is titled "Gobal OSC - Detailed Settings" (TotalMix FX's spelling). Its options are "Send changes", "Send all data on start (enable)", "Send status", "Receive to hidden channels", "Set all faders in group", "Send faders in linear scale", "Re-send received", "Re-send if different", and a bandwidth limit ("None", "500kByte/s", "200kByte/s").
  - On the setup machine, with controller 4, "Send changes", "Send status", and "Send faders in linear scale" were on; "Send all data on start", "Receive to hidden channels", and "Re-send received" were off; the bandwidth limit was 500kByte/s.[^adam-screenshots] Test 1 had "Send faders in linear scale" off, and test 2 had it on.
  - With "Send changes" on, TotalMix FX sends a channel's `stereo`, `color`, and `name`, and `/globalmute`, as they change in its window; it sends nothing when "Cue/PFL to" changes.[^test-20][^test-21] It also sends a channel's PFL when it is turned on or off in its window: the E16 showed it at once (Adam, 2026-11-06).[^adam] What it doesn't do is answer a PFL a remote sent (test 22, below).
- **TotalMix FX's settings files** (read only; Performance Bridge never writes them). On a Mac they are in `~/Library/Application Support/RME TotalMix FX`, one `last.<Model><ID>.xml` file per interface (e.g., `last.DigifaceAES52103031.xml`), next to `rme.totalmix.preferences.xml`, `rme.totalmix.presets.xml`, and workspaces (`.tmws`).[^settings-copy] macOS doesn't let this project's tools read that folder, so Adam copied it into the project folder. TotalMix FX writes an interface's file when it quits, and at some other moments, but not on every change.[^test-13] So the file can lag what TotalMix FX shows.
  - Each interface's file has four `OscRemote0` to `OscRemote3` groups, one per OSC controller, with `OSCRemoteInUse`, `OSCOwnPort` (TotalMix FX's incoming port), `OSCRemotePort` (its outgoing port), `OSCRemoteHost`, `OSCSendLevel`, `OSCChannelsPerBank`, and `OSCCompatibility`. On Adam's Mac the Digiface AES's four were 7001/9001 to 7004/9004. `OSCCompatibility` is 1 for "TotalMix 1.96" and 2 for "Global OSC" (the MADIface's controller 1 read 1 in the file and showed TotalMix 1.96 on screen; the Digiface's Global OSC controllers read 2).[^test-12]
  - Each channel (sections `Inputs`, `Playbacks`, and `Outputs`) has a `Hide State NN` entry and a `Remote Controls NN` entry, among many others. Most entries hold nine numbers; what the nine stand for is unknown (an inference is the current state and eight layouts or snapshots, since the file names eight of each).
  - **`Hide State`, first number: the channel's color, negated.** The playback pairs that test 7 gave the eight colors in menu order read −1, −2, … −8, pair by pair, matching the color indexes 1–8 that Global OSC sent.[^test-7] Changing an input pair from yellow to green changed it from −7 to −6.[^test-13] Hiding a channel from a remote didn't change it.[^test-13]
  - **`Hide State`, second number:** −1 for most inputs and outputs, 1 for inputs 5/6, and 0 for every playback. Its meaning is unknown.
  - **`Remote Controls`, first number: which remotes may see the channel, one bit each.** It is 255 when no remote hides the channel. Hiding ADI-2 from OSC Controller 1 cleared the bit worth 2 (253), and from OSC Controller 4 the bit worth 128 (127), on both channels of the pair.[^test-13] The other bits are inferred from the order of the Channel Layout window's "Remote Controller" column (M1, O1, M2, O2, …): M1 = 1, O1 = 2, M2 = 4, O2 = 8, M3 = 16, O3 = 32, M4 = 64, O4 = 128. The second number was 255 for inputs and outputs and 1023 for playbacks; its meaning is unknown.
  - So the file does record which channels each OSC controller hides. Because the file can lag (above), it can't replace asking TotalMix FX over OSC (Update Hidden Channels, and the automatic refresh); at most it could tell the app what was hidden when TotalMix FX last saved (inference).
- **Bundles.** TotalMix FX sends every message inside an OSC bundle.[^test-3]
  - A single change, or a status message, comes as a bundle of one message.
  - The `/sendall` reply comes as bundles of up to 16 messages, none larger than 480 bytes.
  - The OSC codec accepts both bundles and single messages.
- The document does not say how many clients TotalMix FX serves.
- The document says "Follow Submix" should be off when Global OSC is used.[^rme-doc]
  - TotalMix FX's Options menu has no item by that name. The closest is "Submix linked to MIDI / OSC controller (1-4)" (the manual's label; the running TotalMix FX shows "Submix linked to OSC Controller", a submenu of its Options menu[^adam-screenshots]): "The 8-channel group follows the currently selected submix", whether the submix is chosen on the remote or in TotalMix FX, and it "can be useful to deactivate this feature for specific windows".[^rme-manual]
  - The inference is that this is the setting the document means. Test 1 ran with it on, and Global OSC sent everything it was asked for; no run with it off has been compared.
- "Lock Remote to Submix", on the OSC tab of Options → Mixer Settings…[^adam-screenshots][^lock-remote-manual], lets a remote "only modify the submix selected from the drop-down list".[^rme-manual] It is left off: Performance Bridge chooses submixes itself.
- The document says status is sent at about one parameter per second.[^rme-doc] It does not define "status"; the inference here is that it means the `/status/…` messages.
  - With "Send status" off, TotalMix FX probably sends nothing while nothing changes (an inference). One log of the app (2026-12-25) has 33 silences of 5 s in its first 11 minutes and none in the 2 h 10 min after. That the option was off at first and then turned on is Adam's report; the log doesn't show the option, TotalMix FX's version, or the interface. So the app doesn't take silence alone for a lost connection. After 5 s of silence, once no control has moved for 1 s (or after 15 s at the latest), it asks for the whole state (`/sendall`), and TotalMix FX counts as gone if nothing comes within 2 s (`TotalMixWatch`). A lost connection therefore shows 7 s after the last message, or up to 17 s while controls are being moved. It was 5 s before. With build 770 and the option off for about a minute, the app stayed connected (Adam's report, 2026-12-26).

## 2. Numbering and values

- Channels count from 0 in addresses: `/input/2/…` is input 3 in TotalMix FX's window. Snapshots, layouts, and groups count from 1.[^rme-doc] `sbdev monitor` prints channel numbers as TotalMix FX's window does, from 1 (its source adds 1 to each address). In this document, "input 1" or "monitor input 1" means that display number, and "address 0" means the number used in an OSC address.[^sbdev-code]
- **Stereo channels.** A stereo channel is addressed by its left channel. A few parameters differ between left and right, and their right side is addressed as the left channel + 1.[^rme-doc] Those parameters are `phase`, `gain`, `delay`, and the Room EQ bands and types.
- **Hidden channels.** Channel Layout can hide channels from each OSC remote.[^adam-screenshots]
  - **Where.** Its window is opened by right-clicking a channel strip and choosing "Change Channel Layout", or by Options → Channel Layout…. The group "Hide Channel in" lists "OSC Controller 1" to "OSC Controller 4" (on screen, and a checked box hides the channel from that controller[^adam-confirmed]); the manual's label "Hide Channel in OSC Remote 1-4" is not the label in the running TotalMix FX. Channels hidden in the mixer are also unavailable to OSC.[^rme-manual]
  - **What OSC sends.** With classic OSC, hidden channels are skipped within a block of faders.[^rme-manual] With Global OSC, the document says hidden channels "may be received by option" (TotalMix FX's "Receive to hidden channels").[^rme-doc] Hiding does not renumber the channels Global OSC sends (inference from one run; the same run's input 3 keeps its number, and the hidden input sends nothing).[^hide-log][^test-8] A hidden channel sends no messages, so the app cannot tell it apart from a channel the interface does not have: it cannot detect hidden channels from OSC.[^test-8]
  - **Test 1.** Nothing was hidden, and the channel numbers matched the Digiface AES's 14 inputs, 16 playbacks, and 16 outputs.[^rme-manual][^test-1]
- **Index values.** List-box settings, such as `reflevel` and the EQ band types, are index values from 0. Their meaning depends on the device.[^rme-doc]
- **Value types.** TotalMix FX accepts true/false and integers wherever it expects a float.[^rme-doc] `OSCArgument.numericValue` reads all of these forms.
- **`groupflags`.** The bits count from 0. Outputs 3/4 and 7/8, members of mute group 1, report 4098 = 2¹² + 2¹. So bit 1 is mute group 1;[^test-1] had the bits counted from 1, mute group 1 would have been the value 1. The document's ranges, read from 0, then give:
  - mute groups 1–4 in bits 1–4;
  - solo groups 1–4 in bits 6–9;
  - fader groups 1–4 in bits 12–15. The document writes "12..16", taken here to be a slip.

  The mute bit[^test-1] and fader group 1's bit (outputs 3/4 and 7/8 are in fader group 1 in TotalMix FX's window)[^test-17] are confirmed; the solo positions follow from the document. A `groupflags` bit says a channel belongs to a group, whether or not the group is switched on; `/fadergroup/N` (and likewise `/mutegroup`, `/sologroup`) says whether it is on.[^test-17] `TotalMixGroupFlags` decodes the value.
- **Control-room assignments.** `mainout`, `mainoutb`, `phones1`–`phones4`, `cuechan`, `extinchannel`, and `talkchannel` hold the 0-based number of the assigned channel's left channel, and −1 for none. Main Out = 0 ("Monitors", outputs 1/2), Phones 1 = 2 ("ADI-2 3/4"), and Phones 2 = 6 ("Phones 2", outputs 7/8) were sent and match TotalMix FX's window.[^test-1] The same reading for the other assignments is an inference. `cuechan` is the exception: it doesn't report "Cue/PFL to", which TotalMix FX doesn't send over OSC at all.[^test-21]
- **Triggers.** For trigger messages (`/undo`, `/sendall`, and so on), a value is optional. A value below 0.5 makes TotalMix FX ignore the message, so `TotalMixCommand` always sends 1.0.[^rme-doc]

## 3. Addresses this project uses

The three rows of the mixer are spelled three ways (`TotalMixBus`).[^rme-doc]

| Where | Inputs | Playbacks | Outputs |
|---|---|---|---|
| Channel settings, `/sendchan` | `input` | `playback` | `output` |
| Mixer nodes (`/mix/…`) | `in` | `pb` | (not a node source) |
| Levels (`/level/…`) | `in` | `pb` | `out` |

**Channel settings** have the form `/<bus>/<channel>/<parameter>`, with sub-paths for the low cut, EQ, dynamics, AutoLevel, and Room EQ. Examples are `mute`, `name` (a string), `faderlin`, `volume`, `balpan`, `color` (sent only), and `eq/band1gain`.[^rme-doc]

**Record-enable.** `record` is a channel setting that TotalMix FX sends and accepts.[^rme-doc] The document does not say what it does; the inference is that it is the channel's record-enable for DURec, TotalMix FX's recorder on interfaces that have one. The Digiface AES's manual does not mention DURec.[^rme-manual] This project does not use `record`.

**Meter colors.** RME's M-32 AD Pro lights its front-panel level meters green from −54 dBFS (barely visible) to −20 dBFS (bright), yellow from −5 dBFS, orange from −4, red from −1, and red flashing fast at 0 dBFS for at least three samples in a row.[^m32-meters] This is a hardware meter, not TotalMix FX's; that TotalMix FX's meters use the same steps is not established here. TotalMix FX's own meters reach down to about −65 dBFS: the lowest level its readout shows is −64.5 dB, and anything lower reads −∞.[^adam] Levels sent over OSC are peak levels in dB (above); SurfaceCore's `MeterScale` maps −65…0 dBFS to a surface's meter on TotalMix FX's fader law, since the marks on TotalMix FX's channel strip (−6, −10, −20, −40) sit where the fader law puts them, not evenly spaced in dB (measured from Adam's screenshot, 2026-11-06; that TotalMix FX draws its level meter on the same scale as those marks is inferred), and borrows RME's −5 and −1 dBFS as its yellow and red thresholds. TotalMix FX's own peak indicators have been observed to fall after their hold rather than vanish (Adam, 2026-11-11, beside a Launch Control XL 3; docs/LAUNCH-CONTROL-XL3.md, test 24); the rate was not measured.[^adam]

**Playback names.** TotalMix FX names each playback after the output of the same number, because by default playback n is routed to output n alone.[^rme-forum] SurfaceCore therefore shows playbacks as "PB 1/2", "PB 3/4", and so on ("Pb" was tried on 2026-11-11 and dropped; docs/LAUNCH-CONTROL-XL3.md, test 24, run 7), so that they cannot be mistaken for inputs. Global OSC sends a playback's own name when the user has given one, and the output's hardware name (not the output's own user name) otherwise.[^test-15]

`color` is 0 for a hidden channel, and otherwise a color index from 1 (1 is the default color).[^rme-doc] TotalMix FX offers eight colors (Channel Layout, Color (Name)), and the index follows their order in that menu: 1 white, 2 grey, 3 orange, 4 red, 5 blue, 6 green, 7 yellow, 8 pink.[^test-7] The inference is that "hidden" means hidden from this OSC remote in Options → Channel Layout; SurfaceCore leaves such channels off the strips. Whether TotalMix FX sends a hidden channel's settings at all is untested.

**A channel's mute silences its sends; its pan is per submix** (Adam, 2026-11-06, checked by ear with `sbdev e16bridge --layout 4`): with the Tonverk input heard only in the headphones (output "ADI-2 3/4") through a send, muting the channel (`/input/n/mute`, which has no submix in its address) silenced it there too. A channel's pan is set separately in each submix (`/mix/…/balpan` carries the output).

**Mixer nodes** have the form `/mix/<in|pb>/<channel>/<output>/<parameter>`. A node is the send from an input or playback to an output, that is, its level in that output's submix.[^rme-doc] The parameters are:

- `fader`, in dB, where −300 dB, the bottom of its range, means off (in fader groups);
- `faderlin`, the position from 0 to 1;
- `balpan`, from −1 to +1;
- `solo`;
- `groupflags`.

**Levels** have the form `/level/<in|pb|out>/<channel>`. Each is a peak level in dB, and only changing values are sent. TotalMix FX sends them; it does not accept them.[^rme-doc] Performance Bridge's meters (the Roto-Control's, and the E16's from 1.2.0) average these peaks and hold the highest themselves (SurfaceCore's `MeterScale`), so they expect the OSC tab's "Send Level Data" on. With "Peak Hold" on, the levels sent were seen to hold at their peaks (Adam, 2026-11-06, the E16's meters in one session; not measured), so the setup text says to leave it unchecked.

**Requests for state**[^rme-doc]:

| Message | What TotalMix FX sends in reply |
|---|---|
| `/sendall` | Every parameter. With 2, mixer nodes are sent only where the fader is above −65 dB. |
| `/sendsettings` | Control parameters and FX settings. |
| `/sendstate` | Every status message, DURec's included. |
| `/sendchan/<bus>/<channel>` | Every setting of that channel. |
| `/sendmix` | All mixer nodes. With 2, only those above −65 dB. |
| `/sendsubmix/<output>` | The nodes of that output's submix. With 2, only those above −65 dB. |

**Snapshots:** `/snapshot/load/<number>` loads a snapshot when sent with 1. TotalMix FX itself sends 0 (off), 2 (active), or 3 (changed).[^rme-doc]

## 4. The fader curve (`faderlin`)

`FaderCurve` implements the curve the document gives for `faderlin` positions.[^rme-doc] The curve is defined over 1,023 steps, with position 1.0 at step 1023:

- **Upper segment.** From step 649 (−6 dB) to step 1023 (+6 dB), the gain is linear at 6/187 dB per step. In the document's decimals that is 0.0320855615.
- **Lower segment.** Below step 649 the gain is −65 + 28·step/187 − step²/11033 dB. The document writes 28/187 as 0.1497326203. This segment meets the upper one at −6 dB.
- **Inverse.** For gains at or above −6 dB, step = (187·dB + 5016)/6. Below −6 dB, step = 826 − √(−34869 − 11033·dB).
- **Off.** Gains below −64.9 dB are off. The document names the value used for off (`GAINSUBMIXOFF`) without defining it. `FaderCurve` returns `nil` for off.
- **Unity.** 0 dB is at step 836, about position 0.8172.

`FaderCurveTests` checks the fractions against the document's decimal constants at every step.

## 5. Open questions to settle by testing

- **Accepting fader messages with "Send faders in linear scale" off.** With the option on, TotalMix FX accepted `volume`, `faderlin`, and `fader`.[^test-2] Whether it accepts them with the option off is untested.
- **Echoes to other clients.** TotalMix FX does not send a command's result back to the client that sent it.[^test-5] Whether it tells other OSC remotes (controllers 1–4) about the change is untested.
- **The test 3 value.** In test 3, outputs 9/10 reported 0.499274 around the time a `faderlin` 0.5 command was sent from another window, and 0 dB 82 ms later. Given test 5, that was not an echo. The inference is that both values came from changes made in TotalMix FX's window.
- **The current submix.** Input and playback channels sent no channel-level `volume` or `faderlin`: their faders in TotalMix FX's window arrived as mixer nodes of the selected submix.[^test-1] Whether TotalMix FX accepts a channel-level `volume` for inputs, and what it would act on, is untested.
- **Unanswered `/sendall`.** One `/sendall` went unanswered: status messages arrived, but nothing else. A later one, with the same settings, was answered in full.[^test-1] The cause is unknown; the app should repeat the request if no reply comes.
- **`/sologroup` and `/fadergroup`.** The document gives no value type for either. Both were sent as 0 or 1 by group.[^test-1]

## 6. Tests

### Test 1 (2026-10-28): what TotalMix FX sends

**Setup.** TotalMix FX shown as "2.10 (1)" in its About window, with a Digiface AES, and `sbdev monitor`
on the same Mac. RME's protocol document is for 2.1 beta 2; whether "2.10 (1)" is that build is not
known.

- **TotalMix FX's OSC preferences.** Controller 4, Global OSC mode, incoming port 7004, outgoing port 9004, remote host localhost.
- **Details options.** "Send changes" and "Send status" on. "Send all data on start", "Send faders in linear scale", "Re-send received", and "Send Level Data" off.
- **Options menu.** "Submix linked to MIDI / OSC controller (1-4)" (the manual's label; the running TotalMix FX shows "Submix linked to OSC Controller", a submenu of its Options menu[^adam-screenshots]) on.
- **Moves.** Faders were moved with the mouse in TotalMix FX's window; no surface was connected.

**Findings:**

- **Status.** With "Send status" on, TotalMix FX cycles through `/status/dsp`, `/status/device`, and `/status/connection`, one message about every second; the cycle repeats every 3.2 seconds. Example values: `dsp` = 9, `device` = "Digiface AES (52103031)", `connection` = 1. The number in parentheses is the interface's ID, the same one TotalMix FX's window title shows ("RME TotalMix FX: Digiface AES (52103031) - 48.0k")[^adam-screenshots], so the app can tell interfaces apart over OSC. The ID sent over OSC is the authority on which interface the app is talking to (Adam, 2026-10-31); nothing else, such as TotalMix FX's settings files, overrides it.
  - The inference is that the number in parentheses is the unit's serial number, and that `dsp` is a percentage.
  - No DURec or FX messages were sent. The inference is that this interface has neither.
- **The `/sendall` reply.** The reply arrived within 83 ms of the request: 962 messages.
  - **Inputs and playbacks.** Every input and playback sent its settings (`stereo`, `name`, `mute`, `phase`, `msproc`, `width`, `color`, the low cut and EQ). Inputs with a preamp also sent `gain`, `48v`, `pad`, and `autoset`.
  - **Outputs.** Every output sent `volume`, `balpan`, `mute`, `stereo`, `name`, `color`, `groupflags`, `loopback`, `talkbacksel`, the low cut and EQ. Some outputs also sent `reflevel`. The document lists `groupflags` only for mixer nodes.
  - **Mixer nodes.** Every mixer node sent `fader`, `balpan`, `solo`, and `groupflags`, all of them, not only active ones: 7 inputs and 8 playbacks into 8 outputs (all stereo).
  - **The rest.** The control room's settings, `globalmute`, `globalsolo`, mute, solo, and fader groups 1–4, and snapshots 1–8.
- **Stereo channels.** A stereo channel sent its settings under the left channel. Under the right channel it sent only the L/R parameters seen here (`phase`, and `gain` on a preamp input).
- **Off.** A mixer node that is off reports `fader` = −300 dB (107 of the 120 nodes).
- **Moving a fader in TotalMix FX's window:**
  - An output's fader sends `/output/<channel>/volume` in dB.
  - An input's or playback's fader sends `/mix/<in|pb>/<channel>/<output>/fader` in dB, for the submix selected in the window.
  - While a fader moves, updates arrive every 20 ms. Pauses come in multiples of 20 ms, so the inference is that TotalMix FX sends changes on a 20 ms cycle.
  - Values from mouse moves in the upper part of the fader's travel are multiples of 3/28 dB, e.g., −0.107143, −0.214287, and 0.642857. The inference is that this is the resolution of the fader in TotalMix FX's window, not of Global OSC.
- **Duplicates.** One message (`/mix/pb/10/12/groupflags`) was sent twice in the reply.

### Test 2 (2026-10-28): what TotalMix FX accepts

**Setup.** As in test 1, with "Send faders in linear scale" on. Each message was sent with
`sbdev send`, and the fader was watched in TotalMix FX's window.

**Findings.** Each message moved the fader as expected:

- `/output/8/volume` −20 set outputs 9/10 ("ADAT 1/2") to −20 dB. TotalMix FX accepts an output's fader in dB.
- `/output/8/faderlin` 0.5 set the same output to about −12.1 dB, the gain `FaderCurve` gives for position 0.5. TotalMix FX accepts the position, and its curve agrees with `FaderCurve`.
- `/mix/in/8/2/fader` −10 set the send from inputs 9/10 ("ADAT 3/4") to outputs 3/4 ("ADI-2 3/4") to −10 dB. TotalMix FX accepts a mixer node's fader in dB. Whether this also works while the window shows a different submix was not checked.

### Test 3 (2026-10-28): what TotalMix FX sends with "Send faders in linear scale" on

**Setup.** As in test 1, with "Send faders in linear scale" on, and `sbdev monitor --packets`.

**Findings:**

- **Fader messages.** Output faders and mixer nodes now arrive as `faderlin`, positions from 0 to 1; no `volume` or `fader` was sent. A mixer node that is off reports 0. The option therefore switches what TotalMix FX sends between dB (off) and positions (on).
- **The `/sendall` reply.** The same 962 messages as in test 1, in 79 bundles of up to 16 messages and at most 480 bytes, within 0.2 s.
- **Bundles everywhere.** No message arrived outside a bundle. Each change, and each status message, came in a bundle of its own.
- **Update rate.** While a fader moved, updates again arrived every 20 ms.
- **The 0.5 command.** Output 9/10 reported 0.499274 (−12.17 dB) at the time a `faderlin` 0.5 command was sent, and 0.817204 (0 dB) 82 ms later. See "Echoes" in section 5.

### Test 4 (2026-10-28): fader commands, one at a time

**Setup.** As in test 3, with "Send faders in linear scale" on. Each command was sent with
`sbdev roundtrip`, and the fader's value was read in TotalMix FX's window afterward.

**Findings.** Each command left the fader at the value expected, and the value stayed:

| Command | Fader in TotalMix FX's window |
|---|---|
| `/output/8/faderlin` 0.5 | −12.1 dB |
| `/output/8/volume` −20 | −20 dB |
| `/mix/in/8/2/faderlin` 0.5 | −12.1 dB |
| `/mix/in/8/2/fader` −10 | −10 dB |

- **Positions.** The gain for position 0.5 matches `FaderCurve`'s −12.13 dB, for outputs and mixer nodes alike.
- **Both forms are accepted.** TotalMix FX accepts dB (`volume`, `fader`) and positions (`faderlin`) with "Send faders in linear scale" on; the option governs only what TotalMix FX sends.

### Test 5 (2026-10-28): does TotalMix FX echo a command?

**Setup.** As in test 4. Each command was sent with `sbdev roundtrip`, which listens on the outgoing
port and prints everything TotalMix FX sends in the second after the command (status and level
messages left out).

**Findings.** Nothing came back for any of the commands:

- `/output/8/faderlin` 0.5 and `/output/8/volume` −20 were sent alternately, three times each. Each one therefore changed the fader, between −12.1 dB and −20 dB.
- `/mix/in/8/2/faderlin` 0.5 was sent, then `/mix/in/8/2/fader` −10.

So, with "Re-send received" off, TotalMix FX does not echo a command to its sender. Performance Bridge
therefore records the values it sends itself. The only messages that can move a surface's control
are changes made elsewhere, in TotalMix FX's window or from another client.

**The check.** `roundtrip` does receive on the outgoing port. `/sendchan/output/8`, a request that
must be answered, came back with output 9's settings: the first bundle after 21 ms and the last
after 40 ms. They included `faderlin` 0.386085 (−20.00 dB), the value the last command had set.

### Test 6 (2026-10-30): PFL and Live Mode

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, through `sbdev bridge` and `sbdev monitor
--sendsettings`. The user's notes are marked "seen".

**Findings:**

- **PFL shows only in Live Mode.** `/input/<n>/pfl` 1 was sent and accepted, but the user found no sign of it in TotalMix FX's window until "Live Mode, PFL replaces Solo" (PFL Mode, in Settings) was turned on; then the channel's Solo/PFL button lit, and clicking it in TotalMix FX was sent back as `pfl` (seen).[^manual-live-mode]
- **Live Mode cannot be read.** Turning Live Mode off and on sent nothing, and the reply to `/sendsettings` does not mention it. RME's document lists only the device name, the connection, and the DSP load as status.[^rme-doc]
- **PFL goes to Main when Cue/PFL to is unassigned** (corrected by test 21: "Cue/PFL to" has no unassigned choice; it was set to Main, its default, and `cuechan` doesn't report it). With `controlroom/cuechan` reported as −1, PFL on a silent input silenced Main, which had been playing another input (seen).[^manual-cue-pfl]

### Test 7 (2026-10-30): color indexes

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES. In Channel Layout, the first eight playback pairs were given the eight colors in menu order (white, grey, orange, red, blue, green, yellow, pink), and `sbdev monitor --sendall` recorded what TotalMix FX sent.

**Findings.** Playbacks 1, 3, 5, 7, 9, 11, 13, and 15 (each the left channel of a pair) sent `color` 1 to 8 in that order, so the index is the color's position in the menu, counting from 1. The pairs' names were the outputs' default names (AES, SPDIF, Analog 1/2, Phones, ADAT 1/2 to ADAT 7/8), as section 3 describes.

### Test 8 (2026-10-31): a channel hidden from OSC Controller 4

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, and controller 4 (incoming 7004, outgoing 9004, host 127.0.0.1). In Channel Layout, the ADI-2 input was hidden from OSC Controller 4 ("Hide Channel in", checked; Adam's report, 2026-10-31). `sbdev monitor --sendall --in-port 7004 --out-port 9004` ran, with its output in `logs/hide-test.log` in the project folder, and it was stopped after the `/sendall` reply.

**Findings** (seen in the log):

- The `/sendall` reply came at 14:38:43, with messages for every playback and every output, and for inputs 3 to 13 (names such as "Sonos", "Mic 1/2", "Tonverk", and "ADAT 3/4").
- No message came for monitor input 1 (address 0) or monitor input 2 (address 1, the right half of the same stereo pair). The other even-numbered addresses were absent in the same way, and the reply sent them only as right-hand halves of stereo pairs, if at all.
- The outputs were all present, including "ADI-2 3/4" (output 3) and "ADI-2 +6dB" (output 5), as expected, because only an input was hidden.
- Input 3 kept its number (Sonos).

**Inferences:**

- Monitor input 1 (address 0) is the ADI-2 input. Confirmed by an unhidden baseline run (`logs/test8a-unhidden.log`, 2026-10-31, Adam): with the ADI-2 input unhidden, monitor input 1 sends "name = ADI-2" and monitor inputs 1 to 14 all appear.
- A channel hidden from an OSC Controller sends no messages on that controller. From OSC alone, the app cannot tell a hidden channel from one the interface does not have. So the app cannot detect hidden channels.
- Hiding does not renumber the channels that remain. This is one run; the baseline run shows the same numbers for the remaining inputs.

**Test 8b (same day, `logs/test8b-receive-hidden.log`):** the same run with the ADI-2 input hidden from OSC Controller 4 and "Receive to hidden channels" on (Options → Mixer Settings… → OSC → Details). Monitor input 1 sent nothing, as in the first run. Monitor inputs 3 to 14, all 16 playbacks, and all 16 outputs were present. So on this connection, turning on "Receive to hidden channels" did not make TotalMix FX send a hidden channel's messages.

**Test 8a (baseline, `logs/test8a-unhidden.log`):** the same run with the ADI-2 input unhidden. Monitor input 1 sent its settings, starting with `name = "ADI-2"`.

**Test 8e (same day):** with ADI-2 hidden from OSC Controller 4 and "Receive to hidden channels" off, `sbdev send /mix/in/1/8/faderlin 0.5` did not move the ADI-2 fader in TotalMix FX's window. With the option on, the same message moved it. Address 1 is the right half of the ADI-2 stereo pair, not its left channel (address 0), which the spec says addresses a pair. The message still went to the hidden pair, and TotalMix FX acted on it only with the option on. So the option lets TotalMix FX accept messages addressed to a hidden channel. It does not make TotalMix FX send that channel's state back to the remote (test 8b).

**Test 8f (same day), with the left channel's address:** the same steps with `sbdev send /mix/in/0/8/faderlin 0.5`. With ADI-2 hidden from OSC Controller 4 and "Receive to hidden channels" off, the ADI-2 fader did not move. With the option on, it moved (Adam, 2026-10-31). Afterward the fader was returned with `/mix/in/0/8/faderlin 0`, the option turned off, and ADI-2 unhidden. This confirms test 8e for the address the spec gives for a stereo pair.

**Test 9 (same day): which sends TotalMix FX applies.** Each message went to controller 4's incoming port (7004) with `sbdev send`, and the result was read in TotalMix FX's window or in `sbdev monitor --sendall`:
- `/output/8/faderlin 0.5` moved the ADAT 1/2 output fader (applied). Address 8 is monitor output 9 (ADAT 1/2).
- `/output/8/mute 1` lit the ADAT 1/2 output's M button (applied).
- `sbdev roundtrip` received no reply to a command, which matches test 5: TotalMix FX does not send a command's result back to the client that sent it.

**Channel numbers (corrected the same day).** The addresses count channels from 0, as the RME spec says, and a stereo pair's settings are addressed by its left channel. Earlier sends in this test used the monitor's display numbers as addresses, so they missed the intended channels:
- `/input/1/mute 1` addressed address 1 (monitor input 2, the right half of ADI-2), and `/input/3/mute 1` addressed address 3 (monitor input 4). Neither is the Sonos input (address 2). The monitor showed `input 1 mute = 0` (address 0, ADI-2) and `input 3 mute = 0` (address 2, Sonos) unchanged, as expected.
- `/playback/1/mute 1` addressed address 1 (monitor playback 2). The monitor showed `playback 1 mute = 0` (address 0, AES), unchanged, as expected.
- `/mix/in/1/8/faderlin 0.5` addressed address 1 (the right half of ADI-2), not the left channel, and it moved the ADI-2 fader. So TotalMix FX has been observed to act on a mixer-node message addressed to a stereo pair's right channel. It is the message used in test 8e.

**Rechecked with 0-based numbers (same day):**
- `/playback/0/mute 1` lit the AES playback's M button (applied). `/playback/0/mute 0` turned it off.
- `/input/0/mute 1` lit the ADI-2 input's M button (applied). `/input/0/mute 0` turned it off.
- `/mix/in/0/8/faderlin 0.5` moved the ADI-2 input's fader in the ADAT 1/2 submix to −12.1 dB, which matches the spec's fader curve for position 0.5 (applied). `/mix/in/0/8/faderlin 0` returned it to the bottom.

**Global mute.** The monitor reported `globalmute = 1` in the dumps before this recheck, and `globalmute = 0` after Adam turned it off with `/globalmute 0`. RME's manual calls this the Mute Master button in the Control Strip: it lights when any Mute button is pressed, and "all selected mutes can be switched off and on again" with it.[^rme-web-control-strip] With `globalmute = 0`, `/playback/0/mute 1` lit the AES M button only partially (Adam, screenshot 2026-10-31). A partial light shows a mute that is set but switched off by the Mute Master: the channel is not muted in the audio, and turning Mute Master on mutes every channel whose mute is set (Adam, 2026-11-02, from his use of TotalMix FX; first inferred from the partial light; consistent with RME's description of the button).

**Not tested:** the other controllers, other interfaces, and the effect of the earlier sends on the channels at addresses 1 and 3.

### Test 10 (2026-10-31): Main Out B and Speaker B

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, controller 4. Main Out was "Monitors" (`controlroom/mainout = 0`), and no Main Out B was assigned (`mainoutb = -1`, test 9's dumps). In the Control Room section, assign → Main Out B → ADAT 5/6 (Adam, 2026-10-31). Before this, every mixer node into ADAT 5/6 was off (test 9's `/sendall` dump). Music played from the Mac into Main Out.

**Findings:**
- With Speaker B on, the Main Out B strip (ADAT 5/6) showed the music on its meter, and the Monitors meter stopped (Adam). RME's manual says Speaker B "switches playback from Main Out to Main Out B".[^rme-web-control-room]
- `sbdev monitor --sendall` then reported `mainoutb = 12` (address 12, ADAT 5/6), `speakerb = 1`, and `linkab = 1`. Main Out B's mixer nodes (monitor output 13) were the same as Main Out's: Sonos at −8.2 dB; monitor inputs 5–13 and AES at 0 dB; ADI-2 and the other playbacks off.
- `/mix/in/2/0/faderlin 0.5`, sent to Main Out (address 0), set Sonos to −12.13 dB in Main Out's submix and in Main Out B's, in the same reply.
- The assign menu's item for no assignment is "None" (Adam). Afterward Sonos was returned to −8.2 dB, Speaker B turned off, and Main Out B set to None.

**Inference:** while Main Out B is assigned and Speaker B is on, Main Out B plays Main Out's submix, and TotalMix FX keeps the two submixes the same. So a surface that writes to Main Out's submix reaches Main Out B as well, and the home submix need not move when Speaker B is switched. Test 14 found the same with Speaker B off and with Link off.

### Test 11 (2026-10-31): hiding and showing a channel sends nothing

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, controller 4. `sbdev monitor --in-port 7004 --out-port 9004`, without `--sendall`, so it printed only what TotalMix FX sent unasked, filtered to the ADI-2 input (monitor input 1, address 0).

**Findings** (Adam, 2026-10-31):
- Hiding ADI-2 from OSC Controller 4 (Channel Layout, "Hide Channel in") printed nothing.
- Showing it again printed nothing.
- Moving the ADI-2 fader then printed `mix input 1 → output 13 faderlin` messages every 20 ms, so the monitor was receiving.

**Consequence.** TotalMix FX doesn't announce a channel hidden from or shown to an OSC remote. The app learns of it only by asking for the whole state again (`/sendall`) and comparing: a hidden channel is left out of the answer,[^test-8] and a shown one is in it. So the app refreshes its channels on request ("Update Hidden Channels"; "Refresh Channels from TotalMix FX" before 1.2.0), every 30 s while no hardware control has moved for 5 s, when the user switches away from TotalMix FX on the same Mac, when its Channel Layout tab opens, and when TotalMix FX comes back after going quiet.

### Test 12 (2026-11-01): two interfaces at once

**Setup.** TotalMix FX "2.10 (1)" on Adam's Mac with two interfaces connected: a Digiface AES (52103031) and a MADIface USB (23635763). The Digiface's window was open, and its controller 4 was set to 7004/9004 with Global OSC. A second window was opened with File → New TotalMix FX Window (⌘N), which opens the "Function & Device Select Window": choose the interface under "Device Selection", then "Mixer Window" under "Create new:" (checked on screen, Adam's screenshots).

**Findings** (Adam, 2026-11-01):
- **Status.** With both windows open, `/sendall` to controller 4 (port 7004) was answered by the Digiface AES (`status/device` = "Digiface AES (52103031)", input 1 "ADI-2"). This held whichever window was in front.
- **Faders.** Moving the MADIface's Monitors fader sent nothing to controller 4. Moving the Digiface's sent `output 1 faderlin`.
- **Menus.** The menu bar belongs to the window in front. With the MADIface window in front, Options → Mixer Settings… opened "Mixer Settings: MADIface USB (23635763)". It has its own four controllers, all off, with the same port numbers as the Digiface's (also in its settings file, `last.MADIfaceUSB23635763.xml`).
- **A second controller.** The MADIface's controller 1 was set to In Use, incoming 7005, outgoing 9005, Global OSC, "Send changes" and "Send status" on. A `/sendall` to port 7005 was then answered by "MADIface USB (23635763)", input 1 "ADI-2 Pro". This held with the Digiface window in front.
- **The window's interface menu.** The Digiface window's interface menu (top right of the window) was switched to the MADIface USB and back several times. A `/sendall` to port 7004 was still answered by the Digiface AES.

**Consequences:**
- Each interface has its own four OSC controllers, set up with that interface's window in front.
- A controller stays with its interface, whichever window shows it or is in front.
- Two interfaces can be reached at once, one controller (and port pair) each. The ports must differ from every other controller's.
- `/status/device` names the interface a controller belongs to. So a layout keyed by that ID can't end up applied to another interface's channels while the ports stay the same (inference).
- For Performance Bridge, one connection reaches one interface. Supporting two interfaces at once would mean two connections (two port pairs).

### Test 13 (2026-11-01): when TotalMix FX writes its settings file, and how it records hiding

**Setup.** TotalMix FX "2.10 (1)" with the Digiface AES (52103031) and a MADIface USB (test 12). The file is `~/Library/Application Support/RME TotalMix FX/last.DigifaceAES52103031.xml`; its time was read with `ls -lT`, and copies were taken into the project folder for comparison.

**Findings** (Adam, 2026-11-01):
- **Writing.**
  - Changing Mic 1/2's color (Options → Channel Layout…, Inputs) at 13:22 didn't change the file's time (13:16:58).
  - Switching the Digiface window's interface menu to the MADIface and back wrote it once (13:23:13). Doing the same at about 13:31 didn't.
  - Quitting TotalMix FX (⌘Q) wrote it (13:32:25).
- **Color.** The 13:23 save had Mic 1/2's `Hide State` first number changed from −7 to −6 (yellow to green).
- **Hiding.** ADI-2 was hidden from OSC Controller 1 (Channel Layout, "Hide Channel in"). TotalMix FX then showed ADI-2's "Remote Controller" column as "M1, M2, O2, M3, O3, M4, O4", without O1. Performance Bridge on controller 1 left ADI-2 out of its Channel Layout tab after refreshing.
  - The file saved on quitting had `Remote Controls 00` and `01` (ADI-2's two channels) at 253 instead of 255.
  - With ADI-2 hidden from OSC Controller 4 instead, the next save on quitting had 127.
  - `Hide State` didn't change for either.

**Consequences.** The file records each channel's color and which remotes hide it. TotalMix FX writes it on quitting but not on every change, so it can lag what TotalMix FX shows. The app keeps learning about hidden channels over OSC.[^test-11]

### Test 14 (2026-11-01): Main Out B with Speaker B off, and with Link off

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, controller 4. In the control room section, assign → Main Out B → ADAT 5/6 (address 12, monitor output 13; Adam has named it "Speaker B"). Speaker B (the "speaker B" button in the control room's column of buttons) was off. The Main Out B strip has a LINK button where other strips have CUE; it was lit (Adam's screenshot).

**Findings** (Adam, 2026-11-01):
- **Speaker B off, Link on.** After `/mix/in/2/0/faderlin 0.5` (Sonos into Main Out), TotalMix FX's window, showing Main Out B's submix with LINK lit, read −12.1 for Sonos (Adam's screenshot).
- **Speaker B off, Link off** (LINK unlit). A `/sendall` reported Sonos at 0.5 (−12.13 dB) in both output 1 (Main Out) and output 13 (Main Out B). Then `/mix/in/2/0/faderlin 0.4` was sent. TotalMix FX at once reported `mix input 3 → output 13 faderlin = 0.4`, 2 ms later. A `/sendall` reported 0.4 (−18.91 dB) in both submixes.
- **A changed copy is reported.** TotalMix FX doesn't echo the address a client sent.[^test-5] It does send the change it made to Main Out B's submix as a result. With the value already at 0.5, the first command changed nothing, and nothing was sent.
- Afterward Sonos was set back to −8.2 dB (`faderlin` 0.576931) and Main Out B to None.

**Consequences.**
- While Main Out B is assigned, its submix follows Main Out's whether Speaker B and Link are on or off. Link must do something else; that it ties the two outputs' volumes together is an inference.
- Send knobs leave out Main Out B in every case, as they do now.
- A surface showing Main Out B's submix hears about changes made through Main Out, since TotalMix FX reports them.

### Test 15 (2026-11-01): playback names

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, controller 4. In Options → Channel Layout…, Playbacks tab, the first pair's "Name (User)" was set to "Mac" (Adam).

**Findings** (Adam, 2026-11-01):
- A `/sendall` reported `playback 1 name = "Mac"`. So a playback can be renamed in TotalMix FX, and Global OSC sends the name.
- Unnamed playbacks send their output's hardware name, not the name the user gave that output. Playback 3 sent "SPDIF" while output 3 is named "ADI-2 3/4". Playback 5 sent "Analog 1/2" while output 5 is named "ADI-2 +6dB".
- TotalMix FX's settings file stores an empty `Name NN` for unnamed playbacks,[^settings-copy] so the file can tell a given name from the default; OSC can't.

**Consequence.** Over OSC, a name the user gave a playback can't be told apart from a hardware name for certain. For example, "Analog 1/2" could be either. Performance Bridge names a playback without a label "PB 1/2" and so on, and lets the app give any channel a label (Adam, 2026-11-01; AGENTS.md, section 4).

### Test 16 (2026-11-01): the ARC USB's keys and wheel over MIDI

**Setup.** RME's ARC USB, connected to Adam's Mac, with TotalMix FX "2.10 (1)" running. Its MIDI port is named "RME ARC" (source and destination). `sbdev midi "RME ARC"` printed what it sends. Each of the 15 keys was pressed once, left to right, and the wheel turned a few clicks clockwise, then counterclockwise.

**Findings** (Adam, 2026-11-01):
- **One message for everything.** The ARC sends one SysEx message, `F0 00 20 0D 70 50 a b c F7`, for keys and wheel alike. CoreMIDI may deliver it in pieces.
- **Keys.** `a`, `b`, and `c` hold the keys as bits, one per key, set while the key is down:
  - keys 1–7 are `a`'s bits 01 to 40;
  - keys 8–14 are `b`'s bits 01 to 40;
  - key 15 is `c`'s bit 10.

  On release the bit clears (all zeros).
- **Wheel.** One click sends `c` = 01 clockwise or 0F (−1 in four bits) counterclockwise, then all zeros 20 ms later. Turns of several clicks in quick succession still came one step per message.
- **Idle.** With nothing pressed, the all-zeros message repeats about once a second.
- **Sharing.** The keys kept working in TotalMix FX while `sbdev midi` was listening. Reading the port doesn't take the ARC from TotalMix FX.

**Inferences.** `00 20 0D` is RME's manufacturer ID. The other bits of `c` may hold the footswitch; this is untested. A fast turn may send larger steps (02, 0E, …); none have been seen.

**Consequence.** Performance Bridge could use the ARC alongside TotalMix FX, e.g., its keys for paging, without taking it away from TotalMix FX.

### Test 17 (2026-11-01): fader group 1

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, controller 4. Test 1 had found `groupflags` 4098 (bits 12 and 1) for outputs 3/4 and 7/8.

**Findings** (Adam, 2026-11-01):
- **In TotalMix FX's window.** ADI-2 3/4 (output 3/4) and Phones 2 (output 7/8) are in fader group 1. Moving one fader alone moved nothing else. With the "groups" panel's fader button 1 switched on (red), both faders' knobs turned red and moved together.
- **Over OSC, with the group on.** `/sendall` reported `output 3 groupflags = 4098`, `output 7 groupflags = 4098`, `fadergroup/1 = 1`, and `fadergroup/2`–`/4` = 0. Every mixer node into those outputs reported `groupflags = 0`.
- **Switching the group off** sent `fadergroup/1 = 0` at once, as a change.

**Consequences.**
- Bit 12 is fader group 1, as section 2 reads RME's document.
- A `groupflags` bit is membership, whether or not the group is on. `/fadergroup/N` says whether group N is on, and TotalMix FX announces it when it changes.
- A surface moving a grouped output's fader moves only that one over OSC. Whether TotalMix FX moves the others when the group is on and the command comes over OSC is untested ("Set all faders in group", in Global OSC's Details window, may decide it; inference).

### Test 18 (2026-11-01): the marks on TotalMix FX's faders

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES. Adam's screenshot of the whole mixer window, and two of one playback fader set to +3.0 and −3.0 (not committed). The marks' positions were measured against faders whose readouts were known (0.0, −13.1, and −oo in the same row), taking TotalMix FX's fader graphic to be linear in fader position, as `FaderCurve` reads it (the −13.1 fader sat within 2 pixels of where that reading predicts).

**Findings:**
- The scale beside each fader is labeled 0, 6, 10, 20, 40, and 60, and they measure as 0, −6, −10, −20, −40, and −60 dB (each within about 0.5 dB). The top of the travel is +6.
- Unlabeled marks: a red tick at +3 and a green one at −3 (seen: a fader at +3.0 and at −3.0 sits on them, Adam's screenshots); dots at about −25, −30, and −50; and one below −60.
- So TotalMix FX's fader scale reads +6, +3, 0, −3, −6, −10, −20, −25, −30, −40, −50, −60, and off.

**Consequences.** The Launch Control XL 3's printed fader ticks are given TotalMix FX's marks (`LaunchControlDriver.faderTicks`; docs/LAUNCH-CONTROL-XL3.md, test 7).

### Test 19 (2026-11-01): the ARC USB wheel's detents

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES and RME's ARC USB. Adam turned the ARC's wheel one detent at a time from off and read Main Out's volume in TotalMix FX's window at each. The ARC's encoder setting was not recorded (RME's forum names it Options → ARC & Key Commands → ARC USB Settings → Default Encoder Function, with "Volume Main (Default)" and "Volume Main (0.1 dB)"; not checked on screen); the steps below are not 0.1 dB, so it is taken to be the default (inference).

**Findings.** One detent at a time from off: −63.5, −60.5, −57.5, −54.5, −51.5, −48.5, −45.5, −43, −40.5, −38, −35.5, −33.5, −31.5, −29.5, −27.5, −25.5, −24, −22.5, −21, −19.5, −18, −16.5, −15, then 1 dB steps to −5, 0.5 dB steps to +5, and +6.
- So the step is 3 dB from −63.5 to −45.5, 2.5 dB to −35.5, 2 dB to −25.5, 1.5 dB to −15, 1 dB to −5, 0.5 dB from −5 to +5, and 1 dB from +5 to +6: 54 detents above off.
- A list Adam had from ControlPilot's approximation of the ARC has the same steps but one 1.5 dB step fewer, so everything below −24 dB sits 1.5 dB higher there (−62 at the bottom).
- RME's forum describes the default as 0.5 dB steps throughout; that holds only from −5 to +5 dB.

**Consequence.** The Launch Controls' level and send encoders use this scale (`LaunchControlDriver.arcDetents`; docs/LAUNCH-CONTROL-XL3.md, section 9).

### Test 20 (2026-11-02): changes made in TotalMix FX's window

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, controller 1 (ports 7001 and 9001).
`sbdev monitor --sendall`, log `monitor-mutemaster-1102.log`. After the `/sendall` answer, Adam
turned Mute Master (the M button in the Control Strip) off and on, switched the stereo input "ADAT
7/8" (monitor inputs 13 and 14) to mono and back, then, with it a stereo pair again, recolored it
and put the color back, and renamed it and named it back, pausing a few seconds between steps. A
mono channel's color and name changes were not tried.

**Findings:**
- **Mute Master.** `globalmute = 0`, then `globalmute = 1`, each as it was clicked.
- **Stereo to mono.** `stereo = 0` for monitor inputs 13 and 14 in the same millisecond, and
  nothing else: no name or color for input 14, the half split off.
- **Mono to stereo.** `stereo = 1` for input 13 only.
- **Recolor** (the stereo pair). `color = 4`, then `color = 1`, for input 13, its left channel.
- **Rename** (the stereo pair). `name` with the new name, then with "ADAT 7/8", for input 13.

**Consequences.**
- TotalMix FX sends `stereo`, `color`, `name`, and `globalmute` on its own when they change in its
  window, so the app follows a recolor, a rename, and Mute Master without asking. This settles the
  question of settings sent on their own (formerly in section 5).
- Splitting a pair names two channels at once, so `SurfaceHub` counts a `/sendall` as answered
  only once three channels have sent a name, stereo, or color (`answerChannels`).
- After a stereo switch the app has no name for a channel split off, and still lists one joined
  to a pair, so `SurfaceHub` asks for everything again (`/sendall`, as a refresh) when a channel's
  stereo changes outside an answer.

### Test 21 (2026-11-02): the Cue/PFL to menu

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES. Adam opened the control room's assign menu
and its "Cue/PFL to" submenu, and took a screenshot (published as
`App/PerformanceBridge/Resources/totalmix-cue-pfl-to.png`).

**Findings:**
- The assign menu lists Main Out, Main Out B, Phones 1–4, and "Cue/PFL to", each with a submenu.
- "Cue/PFL to" offers Main and Phones 1–4, with no "none". Main was checked, and is TotalMix FX's
  default (Adam).
- In test 6 and every `/sendall` answer since, `controlroom/cuechan` was −1 with this set to Main.
- With it set to Phones 1, a refresh from the app left the app's reading unchanged, and a
  `sbdev monitor --sendall` run (`monitor-cue-1102.log`) got `controlroom/cuechan = -1` in the
  answer. Switching it to Main and back to Phones 1 during that run sent nothing.

**Consequences.**
- `cuechan` does not report "Cue/PFL to", and TotalMix FX sends nothing when it changes, so Performance
  Bridge can't read it. With Main, PFL replaces what Main Out plays (test 6), so the Setup Guide has
  a note saying to choose a headphone output. A planned interlock that would block PFL while it is
  Main (Adam, 2026-11-02) waits for a way to read the setting.
- What `cuechan` does report is not known; the inference is an output whose CUE button is on.

### Test 22 (2026-11-02): no answer to a PFL, Live Mode off or on

**Setup.** TotalMix FX "2.10 (1)" with a Digiface AES, controller 1 (ports 7001 and 9001), "Re-send
received" off in Details. Performance Bridge quit. `sbdev roundtrip /input/0/pfl 1` (the ADI-2
input), once with Live Mode off and once on (`pfl-livemode-off-1102.log`, `pfl-livemode-on-1102.log`).

**Findings:**
- Both times, nothing came back within 1 s (status and level messages left out).
- With Live Mode on, the ADI-2 input's PFL button lit in TotalMix FX's window (seen).

**Consequence.** With "Re-send received" off (the setting the Setup Guide leaves alone), TotalMix FX
doesn't answer a PFL sent by a remote whether or not Live Mode is on,
so the answer can't tell the app that a PFL did nothing; Live Mode still can't be read (test 6).
The hardware controllers light PFL when pressed, and the Setup Guide keeps its note to turn Live
Mode on. Inference, not tested: with "Re-send received" on, TotalMix FX might send the PFL back
in both cases alike.

