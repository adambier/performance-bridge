# Fitting names to the Roto-Control's 12 characters

The Roto-Control's name fields hold 12 characters (`docs/ROTO-CONTROL.md`). Plugin parameter
names are often longer: of 34,320 parameters in 89 Arturia plugins, 92% have names longer than
12 characters (`docs/ARTURIA.md`, test 11). Performance Bridge's `RotoNameFit` and the Bitwig
extension's `NameFit` (in Adam's fork, `adambier/roto_control`) shorten them by the same rules.
Both are tested against the same table, `docs/name-fit-examples.tsv`, a copy of which is in the
fork at `src/bitwig/src/test/resources/`. Keep the two copies the same. For each of the survey's
42,686 parameter names (the 34,320 above plus the 94 in every plugin that are not sound
parameters), the two give the same result, and for about 780,000 made-up names in printable ASCII
as well (2026-11-30). Outside printable ASCII they can differ: Swift counts characters and Java
counts UTF-16 units, and Java drops control characters at a name's ends.

## The rules

A name that fits is left as it is, but for spaces at its ends and runs of spaces. A longer one
goes through these steps in order and stops at the first that makes it fit. Each step goes only
as far as the name needs:

1. Words joined without a space ("AttackCurve") are treated as separate words but stay joined in
   the result. A slash ("Dry/Wet") is a word of its own in the same way. An underscore is read
   as a space; a name that fits keeps its underscores.
2. A pair of words is replaced by the one word that stands for both: "Coarse Tune" and "Tune
   Coarse" by "Coarse"; "Fine Tune" and "Tune Fine" by "Fine"; "Program Change" by "PC".
3. Words are abbreviated from a list, the last word first. A word in capitals gets its short
   form in capitals ("MODERN" to "MOD").
4. Spaces around a slash are closed up. Then spaces before a capital or a digit, after a letter
   or a digit, are closed up one at a time from the end, but never between two digits.
5. Lowercase vowels are dropped from the longest word, its last vowel first, never a word's
   first letter.
6. The longest word is shortened from its end, unless it ends in a digit ("FX10" would become
   "FX1").
7. If the last word would still be lost and it is "Amount" or "Gain", it is dropped, and the
   rest is fitted from step 4 as a name of its own. Otherwise steps 5 and 6 are done again from
   where step 4 left the name, this time letting every word but the last go down to 2 letters,
   short forms included, but not a word in capitals ("FXA", "LFO"). That result is used if it
   keeps the last word.
8. The end is cut off. If the cut leaves fewer than 3 letters of a word at the end, those letters
   are dropped, and so is a slash left at the end. So is a part of "Mode" or "Out", or of a word
   whose cut falls between two digits ("FX1" of "FX10"), and nothing after it is kept ("Step12
   Tracking14 Amount" is "Stp12"). The first word is cut anyway, since otherwise nothing would be
   left. Where only whole words are left, their spaces are put back as far as they fit.

Apart from step 7, a short form, whether from the list or already in the name (e.g., "Amp"),
loses no letters in steps 5 and 6, and neither step makes a word shorter than 3 letters. "Mode"
and "Out" are never shortened: "Mod" stands for "Modern" and "Modulation", and "Ot" is hard to
recognize. When fitting shortens a
word, the fitting starts again with that word in its short form and repeats until nothing
changes (four times at most). That lets the spaces around the word be closed up.

Performance Bridge does two things the extension doesn't need. It fits a page of names together,
so that a word shortened in more than one name gets the same short form in all of them: the
shortest any of them needed in steps 5 and 6. A name that needs step 7 shows its own shorter forms
("Layer B Filter Env Attack Curve" is "LyBFlEnAtCrv" beside "Envelope Follower Layer" as "Env
FllwrLyr"). And for a
preset's name (`fitPreset`), it also uses short forms for kinds of sound, abbreviates first the
word that saves the most, and closes up the space before any word, making that word's first
letter a capital. These rules apply to preset names too; their effect on the 36,454 preset names
of 2026-11-15 has not been measured again.

## The short forms

Most are the short forms Arturia's own parameter names use, written without a period as Arturia
mostly writes them (counted over the parameter names of the instruments on Adam's Mac,
2026-11-14): Amt (amount), Amp (amplifier, amplitude), Arp (arpeggiator), Bright (brightness),
Comp (compressor), Cut (cutoff), Dist (distortion), Env (envelope), FB (feedback), Filt
(filter), Freq (frequency), Harm (harmonic, harmonics), Hi (high), In (input), Kbd (keyboard),
Lo (low), Mod (modulation), Oct (octave), Osc (oscillator), Out (output), Param (parameter),
Poly (polyphony), Porta (portamento), Pos (position), Res (resonance), Rev (reverb), Semi
(semitone), Sens (sensitivity), Seq (sequencer), Sus (sustain), Thresh (threshold), Trig
(trigger), Uni (unison), Velo (velocity), Vib (vibrato), Vol (volume), and Wave (waveform).

Six more, which Arturia's names don't shorten: Atk (attack), Dec (decay), Rel (release), Crv
(curve), and Lnk (link), from the extension's earlier list (Adam chose its results for the
first four, 2026-11-30), and Mod (modern), Adam's own.

## How the rules were chosen

Until 2026-11-30 the two implementations differed. Adam compared their results for 19 names, 17
of them from the survey, and chose a result for each, once his own (2026-11-30). Where he gave a
reason, it is quoted.

| Full name | Extension, before | Performance Bridge, before | Chosen | Result now |
|---|---|---|---|---|
| CLASSIC / MODERN | CLASSIC / MO | CLASS / MODE | his own, "Classic/Mod": "Modern should always be shortened to Mod, never Mo or Mode" | CLASSIC/MOD |
| Modal 1 Friction Density | Modal 1 Fric | Mdl1FrctDnst | Performance Bridge | Mdl1FrctDnst |
| Osc 2 Coarse Tune | Osc 2 Coarse | Osc2CorsTune | extension: "Cors is unidentifiable, but Coarse implied tune" | Osc 2 Coarse |
| FX A1 Reverb Predelay | FX A1 Rev Pr | FXA1RevPrdly | Performance Bridge: "Prdly is more recognizable as predelay than Pr" | FXA1RevPrdly |
| P1 FXA Active | P1FXAActive | P1 FXAActive | Performance Bridge | P1 FXAActive |
| FXA Chorus Feedback | FXAChorusFB | FXA ChorusFB | Performance Bridge | FXA ChorusFB |
| Volume Envelope Sustain 4 | VolEnvSus4 | Vol Env Sus4 | Performance Bridge | Vol Env Sus4 |
| Turing 1 Flip | Turing1Flip | Turing 1Flip | Performance Bridge | Turing 1Flip |
| Env Amp AttackCurve | EnvAmpAtkCrv | EnvAmpAttckC | extension: "AtkCrv is more recognizable than AttckC" | EnvAmpAtkCrv |
| MapFilterMode | MapFiltMode | MapFilterMod | extension | MapFiltMode |
| ReleaseTime Env1 | RelTime Env1 | ReleasTmEnv1 | extension | RelTime Env1 |
| FXB Compressor OutputGain | FXB Comp Out | FXBCompOtptG | extension | FXB Comp Out |
| Env Amp Decay | Env Amp Dec | Env AmpDecay | extension | Env Amp Dec |
| FXA Compressor Attack | FXA Comp Atk | FXACompAttck | extension | FXA Comp Atk |
| Env Amp Release | Env Amp Rel | EnvAmpReleas | extension | Env Amp Rel |
| Env 2 Release | Env 2 Rel | Env 2Release | extension | Env 2 Rel |
| Track 8 Distortion Output | Track 8 Dist | Trck8DistOut | Performance Bridge | Trck8DistOut |
| FXA Twin Amp Output Gain | FXA Twin Amp | FXATwAmOutGn | extension | FXATwnAmpOut |
| Voice7 Track3 Input | Voice7 Track | Voic7Trck3In | Performance Bridge | Voic7Trck3In |

Four of the rules came from Adam's answers to follow-up questions (2026-11-30): a word in capitals
keeps its capitals in its short form (so "CLASSIC/MOD", not "Classic/Mod"); no word is shortened
below 3 letters; a short form already in the name is left alone; and "Coarse Tune" and "Fine
Tune" become "Coarse" and "Fine". The second and third came from "FXA Twin Amp Output Gain",
where "Tw", "Am", and "Gn" were too short. Apart from the capitals in "CLASSIC/MOD", "FXA Twin
Amp Output Gain" is the one row whose result is not the one he chose; it comes from his
follow-up answers.

A review of those rules found that about a third of long names lost their last words, often the
word that says what the knob does ("Layer B Filter Env Attack", "... Decay", "... Sustain", and
"... Release" were all "Lyr BFiltEnv"); that numbers lost digits ("FX10" became "FX1"); and that
"Mode" became "Mod". In a second round Adam chose (2026-11-30):

| Full name | First rules | Change offered | Chosen | Result now |
|---|---|---|---|---|
| Layer B Filter Env Attack | Lyr BFiltEnv | LyrBFltEnAtk | the change: "the Atk is the most important part" | LyrBFltEnAtk |
| Layer B Filter Env Release | Lyr BFiltEnv | LyrBFltEnRel | the change: "the Rel is the most important part" | LyrBFltEnRel |
| FX1 Multiband Compressor Attack | FX1 Mlt Comp | FX1MltCmpAtk | the change: "the Atk is the most important part" | FX1MltCmpAtk |
| FXA Twin Amp Output Gain | FXATwnAmpOut | FXATwAmOtGan | the first rules: "Ot is not recognizable" | FXATwnAmpOut |
| Linked Filter LFO Amount | Lnk Filt LFO | LnkFltLFOAmt | the first rules: "amount is generally fine to drop" | LinkdFiltLFO |
| FX10 BL-20 Flanger Feedback | FX1BL- FlnFB | FX10BL-20Fln | the change | FX10BL-20Fln |
| VST_ProgramChange_10 | VST_PrChng_1 | VST_PChng_10 | his own, "VST PC 10": "program change can be shortened to PC" | VST PC 10 |
| Synchro Tracking4 | SynchrTrckng | SynchTrckng4 | the change: "the number presumably matters" | SynchTrckng4 |
| Filter Mode Selector Switch | Filt Mod Slc | Filt ModeSlc | the change | FltModeSlSwt |
| Poly Mode On/Off | Poly Mod On | Poly Mode On | the change | PlModeOn/Off |

He also chose to let "Mod" become "Md" before words are lost. Step 7 does that where it makes
the name fit ("Classic / Modern Filter Type" is "Cls/MdFltTyp"); the name he was asked about,
"Filter Type Classic / Modern Mode", still doesn't fit and is still "Filt Typ Cls". From the first
five rows came step 7 and its rule for "Amount" and "Gain" (his answer to a follow-up question,
2026-11-30: "those may be dropped whole"); from the next three, step 6's exception for digits and
the underscore, and the "Program Change" rule; from the last two, "Mode" kept whole. The last two
results differ from the change he was shown because step 7 now keeps their last words too.

A recheck of these rules (2026-11-30) found that step 7 also cut words in capitals, so that "FXA
Twin Amp Bright" and "FXB Twin Amp Bright" were both "FXTwAmBright", and that it turned "Out" into
"Ot" ("Sample & Hold Output Level" was "Sm & HlOtLvl"). Adam chose to keep words in capitals at 3
letters ("FXATwnAmpBri", "FXBTwnAmpBri") and "Out" whole ("Smp & HldOut"). Both cost some last
words: 103 survey names that step 7 had kept whole are cut again, and 88 more read like another
name of their plugin (e.g., "FX1 Analog Delay LFO Depth" and "... Rate" are both "FX1AnlDlyLFO").
The recheck also led to dropping only the word "Amount" or "Gain" and fitting the rest, where at
first the words before it were lost too ("Layer A Filter Env Velocity Amount" is "LyrAFlEnVelo",
not "Lyr AFiltEnv"; this is also why "Linked Filter LFO Amount" is now "LinkdFiltLFO"); to keeping
step 7's 2-letter forms out of a page's shared forms; and to the cut's rule for "Mode", "Out", and
numbers.

Of the survey's 42,686 parameter names, the number that read the same as another name in the
same plugin is 33,243 when cut at 12 characters, 29,308 with the extension's earlier rules,
13,733 with Performance Bridge's earlier rules, 15,599 with the first rules of 2026-11-30, and
5,299 with these rules. Without the 94 names every plugin has (the 34,320 names `docs/ARTURIA.md`
counts), the same numbers are 26,301, 22,544, 7,325, 11,416, and 5,299 (each name fitted alone,
2026-11-30). Names still lose words where step 7 can't make them fit: "FX1 Param Eq Peak 1
Frequency" is still "FX1 Param Eq".
