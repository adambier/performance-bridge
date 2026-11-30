import XCTest
@testable import RotoControl

final class RotoNameFitTests: XCTestCase {
    func testANameThatFitsIsLeftAlone() {
        XCTAssertEqual(RotoNameFit.fit("Delay Volume"), "Delay Volume")
        XCTAssertEqual(RotoNameFit.fit("F1 Resonance"), "F1 Resonance")
        XCTAssertEqual(RotoNameFit.fit(""), "")
    }

    func testAbbreviationsComeFirstTheLastWordFirst() {
        XCTAssertEqual(RotoNameFit.fit("Reverb Volume"), "Reverb Vol")
        XCTAssertEqual(RotoNameFit.fit("F1 Resonance", to: 11), "F1 Res")
        XCTAssertEqual(RotoNameFit.fit("Filter Envelope Amount"), "Filt Env Amt")
        XCTAssertEqual(RotoNameFit.fit("Oscillator Frequency"), "Osc Freq")
        // A word in capitals gets its short form in capitals (Adam, 2026-11-30).
        XCTAssertEqual(RotoNameFit.fit("MASTER VOLUME X"), "MASTER VOL X")
    }

    func testThenSpacesThenVowelsThenTheEnd() {
        XCTAssertEqual(RotoNameFit.fit("Env VCA Release"), "Env VCA Rel")
        XCTAssertEqual(RotoNameFit.fit("Inharmonicity"), "Inharmonicty")
        XCTAssertEqual(RotoNameFit.fit("Tape Saturation Amount"), "TapeStrtnAmt")
        XCTAssertEqual(RotoNameFit.fit("BCDFGHJKLMNPQRST"), "BCDFGHJKLMNP")
        // No word is shortened below 3 letters (Adam, 2026-11-30).
        XCTAssertEqual(RotoNameFit.fit("phaser mix depth"), "phsr mix dpt")
        for name in ["Voice Send Level", "Convolution Reverb Dry/Wet", "Layer A Osc1 Volume", "Linked Filter LFO Amount"] {
            XCTAssertLessThanOrEqual(RotoNameFit.fit(name).count, 12, name)
        }
    }

    /// The table the Bitwig extension's `NameFit` is tested against too.
    func testTheSharedExamples() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../docs/name-fit-examples.tsv").standardized
        // Windows checks the file out with CRLF line endings.
        let rows = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n")
            .filter { !$0.hasPrefix("#") }.map { $0.split(separator: "\t", omittingEmptySubsequences: false) }
        XCTAssertEqual(rows.count, 65, "rows in the table")
        for row in rows {
            XCTAssertEqual(row.count, 2, String(row.joined()))
            XCTAssertEqual(RotoNameFit.fit(String(row[0])), String(row[1]), String(row[0]))
        }
    }

    func testTheLastWordIsKeptUnlessItIsAmountOrGain() {
        // Adam, 2026-11-30: "the Atk is the most important part"; "amount is generally fine to drop".
        XCTAssertEqual(RotoNameFit.fit("Layer B Filter Env Attack"), "LyrBFltEnAtk")
        XCTAssertEqual(RotoNameFit.fit("Linked Filter LFO Amount"), "LinkdFiltLFO")
        XCTAssertEqual(RotoNameFit.fit("FXA Twin Amp Output Gain"), "FXATwnAmpOut")
        // "Amount" is dropped and the rest fitted alone, not the rest dropped with it.
        XCTAssertEqual(RotoNameFit.fit("Layer A Filter Env Velocity Amount"), "LyrAFlEnVelo")
        // A word in capitals keeps 3 letters, and "Out" is kept whole (Adam, 2026-11-30).
        XCTAssertEqual(RotoNameFit.fit("FXA Twin Amp Bright"), "FXATwnAmpBri")
        XCTAssertEqual(RotoNameFit.fit("FXB Twin Amp Bright"), "FXBTwnAmpBri")
        XCTAssertEqual(RotoNameFit.fit("Sample & Hold Output Level"), "Smp & HldOut")
    }

    func testStep7OnAPageSharesOnlyItsFirstForms() {
        // A page shares the first name's 3-letter "Lyr", not step 7's "Ly" (review, 2026-11-30).
        XCTAssertEqual(RotoNameFit.fit(["Layer B Filter Env Attack Curve", "Envelope Follower Layer"], to: [12, 12]),
                       ["LyBFlEnAtCrv", "Env FllwrLyr"])
    }

    func testTheCutDropsWholeWordsAroundModeAndNumbers() {
        XCTAssertEqual(RotoNameFit.fit("Track1 Point1 Mode"), "Trck1 Pnt1")
        XCTAssertEqual(RotoNameFit.fit("Step12 Tracking14 Amount"), "Stp12")
        // The first word is cut anyway, or nothing would be left.
        XCTAssertEqual(RotoNameFit.fit("Voice123456789012 Level"), "Vc1234567890")
        XCTAssertEqual(RotoNameFit.fit("Channel10 AfterTouch", to: 6), "Chnnl1")
    }

    func testTheCutNeverLeavesPartOfModeOrANumber() {
        for name in ["Track1 Point1 Mode", "Voice10 Slot16 Mode", "Amp Voice7 Output FX10 Gain"] {
            let fitted = RotoNameFit.fit(name)
            XCTAssertFalse(fitted.hasSuffix("Mod"), fitted)
            XCTAssertFalse(fitted.hasSuffix("FX1"), fitted)
        }
    }

    func testNumbersModeAndUnderscores() {
        XCTAssertEqual(RotoNameFit.fit("FX10 BL-20 Flanger Feedback"), "FX10BL-20Fln")
        XCTAssertEqual(RotoNameFit.fit("Poly Mode On/Off"), "PlModeOn/Off")
        XCTAssertEqual(RotoNameFit.fit("VST_ProgramChange_10"), "VST PC 10")
        // A name that fits keeps its underscores.
        XCTAssertEqual(RotoNameFit.fit("MPE_Slide_1"), "MPE_Slide_1")
    }

    func testANameThatFitsIsNotShortenedToMatchItsPage() {
        XCTAssertEqual(RotoNameFit.fit(["Chorus Mix", "Delay Volume", "Reverb Volume"], to: [12, 12, 12]),
                       ["Chorus Mix", "Delay Volume", "Reverb Vol"])
        XCTAssertEqual(RotoNameFit.fit(["Delay Volume", "Phaser Mix"], to: [12, 12]), ["Delay Volume", "Phaser Mix"])
        XCTAssertEqual(RotoNameFit.fit(["F1 Resonance", "F2 Resonance"], to: [11, 12]), ["F1 Res", "F2 Resonance"])
        XCTAssertEqual(RotoNameFit.fit(["P1 Brightness", "P1 Timbre", "P1 Time", "P1 Movement", "FXA Dry/Wet",
                                        "FXB Dry/Wet", "Delay Volume", "Reverb Volume"], to: Array(repeating: 12, count: 8)),
                       ["P1 Bright", "P1 Timbre", "P1 Time", "P1 Movement", "FXA Dry/Wet",
                        "FXB Dry/Wet", "Delay Volume", "Reverb Vol"])
    }

    func testAWordShortenedTwiceGetsOneShortForm() {
        // Alone, the second would need one vowel less ("SaturatinMix").
        XCTAssertEqual(RotoNameFit.fit("Saturation Mix"), "SaturatinMix")
        XCTAssertEqual(RotoNameFit.fit(["Tape Saturation Amount", "Saturation Mix"], to: [12, 12]),
                       ["TapeStrtnAmt", "Strtn Mix"])
    }

    func testAnAbbreviationLosesNoLetters() {
        let fitted = RotoNameFit.fit(["P1 Soundboard Resonance", "P1 Sympathetic Resonance", "P1 Duplex Scale Resonance"],
                                     to: [12, 12, 12])
        for name in fitted {
            XCTAssertTrue(name.hasSuffix("Res"), name)
            XCTAssertLessThanOrEqual(name.count, 12, name)
        }
        XCTAssertEqual(Set(fitted).count, 3)
    }

    func testPresetNamesThatFitAreLeftWhole() {
        XCTAssertEqual(RotoNameFit.fitPreset("Classic Keys"), "Classic Keys")
        XCTAssertEqual(RotoNameFit.fitPreset("Bass"), "Bass")
    }

    func testPresetNamesStayApartWhereACutWouldMergeThem() {
        // Both are "Classic Saw " when cut at 12 (Adam, 2026-11-15).
        XCTAssertEqual(RotoNameFit.fitPreset("Classic Saw Lead"), "ClassicSawLd")
        XCTAssertEqual(RotoNameFit.fitPreset("Classic Saw Pad"), "ClasscSawPad")
    }

    func testPresetWordIsAbbreviatedWhereverItStands() {
        XCTAssertEqual(RotoNameFit.fitPreset("Strings Of Winter"), "Str OfWinter")
        XCTAssertEqual(RotoNameFit.fitPreset("Sustained Strings"), "SustainedStr")
        // The one that saves most goes first, and no more than are needed.
        XCTAssertEqual(RotoNameFit.fitPreset("Lead Sequence One"), "Lead Seq One")
    }

    func testPresetNameJoinsASmallWordWithACapital() {
        // Not "City ofDemns" (docs/ARTURIA.md, test 15; Adam, 2026-11-29).
        XCTAssertEqual(RotoNameFit.fitPreset("City of Demons"), "CityOfDemons")
        XCTAssertEqual(RotoNameFit.fitPreset("Clan de Banlieue"), "ClanDeBanlie")
        XCTAssertEqual(RotoNameFit.fitPreset("Echoes of Dawn"), "EchoesOfDawn")
        // A name that fits keeps its spaces and its lowercase.
        XCTAssertEqual(RotoNameFit.fitPreset("Clair de Lune"), "Clair deLune")
        XCTAssertEqual(RotoNameFit.fitPreset("City of Gold"), "City of Gold")
        // A parameter's name is not joined before a lowercase word.
        XCTAssertEqual(RotoNameFit.fit("City of Demons"), "City ofDemns")
    }

    func testPresetNameWithTwoNumbersFits() {
        // The spaces put back after a cut can't all close up between two numbers (review, 2026-11-30).
        XCTAssertLessThanOrEqual(RotoNameFit.fitPreset("1980s 12 Warm Strings").count, 12)
        XCTAssertLessThanOrEqual(RotoNameFit.fitPreset("1980s 12 Warm Strings", to: 11).count, 11)
    }

    func testPresetNameFitsAShorterField() {
        XCTAssertEqual(RotoNameFit.fitPreset("Classic Jun Keys", to: 11).count, 11)
    }
}
