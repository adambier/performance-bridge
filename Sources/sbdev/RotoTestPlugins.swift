// Plugins and parameters that `sbdev roto` offers in PLUGIN mode, for testing. They are stand-ins
// for parts of TotalMix FX; nothing here talks to TotalMix FX.

import Foundation
import RotoControl

struct TestParameter {
    let name: String
    var position: Int
    var centerIndent = false
    var steps = 0
    var stepNames: [String] = []
}

struct TestPlugin {
    let name: String
    var parameters: [TestParameter]

    var hash: RotoHash { RotoHash.of("sbdev plugin " + name, length: 8) }

    func parameterHash(_ index: Int) -> RotoHash {
        RotoHash.of("sbdev parameter " + name + " / " + parameters[index].name, length: 6)
    }

    func details(index: Int) -> RotoPluginDetails {
        RotoPluginDetails(index: index, hash: hash, name: name)
    }

    func parameterDetails(_ index: Int) -> RotoParameterDetails {
        let parameter = parameters[index]
        return RotoParameterDetails(index: index, hash: parameterHash(index), name: parameter.name,
                                    position: parameter.position, centerIndent: parameter.centerIndent,
                                    steps: parameter.steps, stepNames: parameter.stepNames)
    }
}

let testPlugins: [TestPlugin] = [
    TestPlugin(name: "Ctrl Room", parameters: [
        TestParameter(name: "Main Vol", position: 13388),
        TestParameter(name: "Phones 1", position: 13388),
        TestParameter(name: "Phones 2", position: 13388),
        TestParameter(name: "Dim", position: 0, steps: 2, stepNames: ["Off", "On"]),
        TestParameter(name: "Main Out", position: 0, steps: 4, stepNames: ["Main", "Main B", "Phones 1", "Phones 2"]),
    ]),
    TestPlugin(name: "Ch EQ", parameters: [
        TestParameter(name: "Gain 1", position: 8192, centerIndent: true),
        TestParameter(name: "Freq 1", position: 4000),
        TestParameter(name: "Q 1", position: 6000),
        TestParameter(name: "Type 1", position: 0, steps: 3, stepNames: ["Peak", "Shelf", "Cut"]),
        TestParameter(name: "Gain 2", position: 8192, centerIndent: true),
        TestParameter(name: "EQ On", position: 16383, steps: 2, stepNames: ["Off", "On"]),
    ]),
    TestPlugin(name: "Ch Dynamics", parameters: [
        TestParameter(name: "Threshold", position: 12000),
        TestParameter(name: "Ratio", position: 4000, steps: 20),
        TestParameter(name: "Attack", position: 3000),
        TestParameter(name: "Release", position: 5000),
    ]),
    TestPlugin(name: "Ch Input", parameters: [
        TestParameter(name: "Gain", position: 0),
        TestParameter(name: "48V", position: 0, steps: 2, stepNames: ["Off", "On"]),
        TestParameter(name: "Pad", position: 0, steps: 2, stepNames: ["Off", "On"]),
        TestParameter(name: "Phase", position: 0, steps: 2, stepNames: ["Off", "On"]),
        TestParameter(name: "Pan", position: 8192, centerIndent: true),
    ]),
]

/// The one macro plugin `sbdev roto`'s `macro` command offers, for test R1 (docs/PLUGIN-MODE-PLAN.md):
/// whether the Roto-Control shows eight named, positioned knobs with no learning on the device.
/// With `wait`, the message sequence follows a reading of Melbourne Instruments' Bitwig
/// integration; without it, LEARN PARAM is sent unasked, which is this project's own variant.
/// With `wait` it worked on the device (docs/ROTO-CONTROL.md, test 15); without it is untested.
struct MacroTest {
    /// The plugin's name on the device.
    static let pluginName = "Macro Test"
    /// Eight names for each page; a page past the second shows "P3 M1" and so on.
    static let pageNames: [[String]] = [
        ["Cutoff", "Reso", "Drive", "Attack", "Decay", "Sustain", "Release", "Volume"],
        ["LFO Rate", "LFO Depth", "Chorus", "Delay", "Reverb", "Width", "Glide", "Tune"],
    ]

    /// The number of macro pages declared in PLUGIN DETAILS.
    var pages: Int
    /// Whether LEARN PARAM is sent only in answer to CONTROL MAPPED (`macro --wait`), which is
    /// the order of Bitwig's integration.
    var wait: Bool
    /// The page the device last reported with MACRO PLUGIN PAGE INDEX.
    var page = 0
    /// The preset number of `macro steps`, or `nil` for a plugin whose pages are pages.
    var preset: Int?
    /// Whether `macro learn` goes under a hash that isn't Bitwig's.
    var usesOwnHash = false
    /// Whether `macro learn` takes knobs to be assigned, switched by LEARN; `nil` for the other plugins.
    var isAssigning: Bool?
    /// Whether this is `macro native`.
    var isNative = false
    /// Whether this is `macro buttons`: `macro native` for the buttons under the knobs, which keeps its hash after
    /// a control was learned.
    var isForButtons = false
    /// How many controls `macro native` has given.
    var givenCount = 0
    /// Counts the hashes `macro native` has used: a new one each time knobs were learned, since a stored
    /// mapping ends the device's asking for all eight. It starts at the time, so that none was used before.
    var nativeRound = Int(Date().timeIntervalSince1970)
    /// The knobs learned since LEARN was turned on, with what each took.
    var learned: [Int: String] = [:]
    /// The knob turned last while `isAssigning`, from 0.
    var chosenKnob: Int?
    /// The buttons (0–7) learned on `macro steps`, with the parameter index each was learned to.
    var stepButtons: [Int: Int] = [:]
    /// The hash `macro steps` is sent under.
    var stepsHash = RotoHash.of("sbdev macro steps", length: 8)
    /// Each page's eight names.
    var names: [[String]]
    /// Each page's eight positions (0–16383).
    var positions: [[Int]]

    init(pages: Int, wait: Bool) {
        self.pages = pages
        self.wait = wait
        let count = max(pages, 1)
        names = (0..<count).map { page in
            page < Self.pageNames.count ? Self.pageNames[page] : (1...8).map { "P\(page + 1) M\($0)" }
        }
        // Eight distinct positions, rising on the first page and falling on the second, so that
        // the knobs move on a page change.
        positions = (0..<count).map { page in
            (0..<8).map { RotoFeedback.position(Double(page % 2 == 0 ? $0 + 1 : 8 - $0) / 9) }
        }
    }

    /// `macro steps`: a plugin of one page of four macros that says it has three, so that the arrow
    /// buttons send something. The middle page is shown, and all three are the same.
    static var steps: MacroTest {
        var test = MacroTest(pages: 3, wait: true)
        test.page = 1
        test.preset = 1
        test.names = Array(repeating: ["Timbre", "Time", "Unison", "Reverb", "", "", "", ""], count: 3)
        test.positions = Array(repeating: [3000, 6000, 9000, 12000, 0, 0, 0, 0], count: 3)
        return test
    }

    /// `macro learn`: four macros and four knobs with blank names, to see what LEARN sends and whether a
    /// blank knob reports its turns.
    /// Under the hash of Bitwig's macro plugins, or under one of its own.
    static func learn(ownHash: Bool) -> MacroTest {
        var test = MacroTest(pages: 1, wait: true)
        test.usesOwnHash = ownHash
        test.names = [["Timbre", "Time", "Unison", "Reverb", "", "", "", ""]]
        test.positions = [[3000, 6000, 9000, 12000, 0, 0, 0, 0]]
        test.isAssigning = false
        return test
    }

    /// `macro native`: the page of `macro learn` under another hash, on which the device's own learn mode is
    /// left on and is given controls.
    static var native: MacroTest {
        var test = learn(ownHash: false)
        test.isAssigning = nil
        test.isNative = true
        return test
    }

    /// `macro buttons`: the page of `macro native`, with controls of two steps given for a button.
    static var buttons: MacroTest {
        var test = native
        test.isForButtons = true
        return test
    }

    /// The controls `macro native` gives, one after another: the odd ones with the macro flag.
    static let givenNames = ["Cutoff", "Resonance", "Drive", "Attack", "Release", "Width"]
    /// The parameter index of the first of them, past the macros'.
    static let firstGiven = 111

    /// The names of the controls `macro buttons` gives.
    static let givenButtonNames = ["Delay On", "Reverb On", "Chorus On", "Phaser On", "Drive On", "Comp On"]

    /// The names this test gives.
    var givenNames: [String] { isForButtons ? Self.givenButtonNames : Self.givenNames }

    /// LEARN PARAM's details for a control this test gives, by its place in `givenNames`. A button's has two steps; the
    /// first has no macro flag, and then every other one has.
    func given(_ number: Int) -> RotoParameterDetails {
        guard isForButtons else { return Self.givenKnob(number) }
        return RotoParameterDetails(index: Self.firstGiven + number, hash: .of("sbdev given button \(number)", length: 6),
                                    name: givenNames[number], position: 0, isMacro: number % 2 == 1, steps: 2)
    }

    private static func givenKnob(_ number: Int) -> RotoParameterDetails {
        RotoParameterDetails(index: firstGiven + number, hash: .of("sbdev given \(number)", length: 6), name: givenNames[number],
                             position: 8192, isMacro: number % 2 == 0)
    }

    /// The page as an index into `names` and `positions` (the device's value, kept in range).
    var pageIndex: Int { min(max(page, 0), names.count - 1) }

    /// PLUGIN DETAILS for the plugin, at index 0.
    var details: RotoPluginDetails {
        var details = RotoPluginDetails.macro(index: 0, name: Self.pluginName, pages: pages)
        // A hash of its own, so that buttons learned on `macro steps` are not learned for
        // Bitwig's macro plugins or the app's instruments.
        if preset != nil { details.hash = stepsHash }
        if isNative { details.hash = RotoHash.of("sbdev macro native \(nativeRound)", length: 8) }
        if usesOwnHash { details.hash = RotoHash.of("sbdev macro learn", length: 8) }
        return details
    }

    /// The parameter indexes of the two buttons of `macro steps`, Previous and Next: past the macros'.
    static let stepIndexes = 101...102

    /// LEARN PARAM's details for a button of `macro steps`: an ordinary parameter of two steps, so that
    /// each press sends a value.
    func stepParameter(_ index: Int) -> RotoParameterDetails {
        let name = index == Self.stepIndexes.lowerBound ? "Previous" : "Next"
        return RotoParameterDetails(index: index, hash: .of("sbdev step " + name, length: 6), name: name, position: 0, steps: 2)
    }

    /// LEARN PARAM's details for macro `number` (1–8) of the current page.
    func parameter(_ number: Int) -> RotoParameterDetails {
        .macro(number, name: names[pageIndex][number - 1], position: positions[pageIndex][number - 1])
    }
}
