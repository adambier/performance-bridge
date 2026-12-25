import Foundation
#if canImport(RotoControl)
import RotoControl
#endif

// The Roto-Control's PLUGIN mode for an instrument the app hosts itself: its macros on the knobs, a
// page of eight at a time (docs/INSTRUMENT-HOST.md). The messages and their order are those that worked on
// the device in docs/ROTO-CONTROL.md, test 15, and docs/ARTURIA.md, test 2. No Apple code.

/// One message from `MacroPageDriver` to the Roto-Control.
public enum MacroPageMessage: Equatable, Sendable {
    /// A SysEx message.
    case message(RotoOutgoing)
    /// A knob (0–7) moved to a 14-bit position: its two control changes.
    case knob(Int, position: Int)

    /// The complete MIDI bytes.
    public var bytes: [UInt8] {
        switch self {
        case .message(let message): return message.bytes
        case .knob(let knob, let position): return RotoFeedback.knob(knob, position: position)
        }
    }
}

/// A macro the user turned on the Roto-Control, with its new value.
public struct MacroTurn: Equatable, Sendable {
    /// The macro, from 0.
    public var macro: Int
    /// The value, 0–1.
    public var value: Double

    /// Makes a turn.
    public init(macro: Int, value: Double) {
        self.macro = macro
        self.value = value
    }
}

/// A hosted instrument's macros, up to sixteen, on macro pages of the Roto-Control: knob 1 is macro 1
/// on the first page and macro 9 on the second. The device's arrow buttons change the page. With no instrument it lists no plugin, which blanks the page.
///
/// Its owner tells it when the device enters and leaves PLUGIN mode; outside that mode it returns
/// no messages and only remembers. Pure: no I/O, and the time is passed in, in seconds.
public struct MacroPageDriver: Sendable {
    /// The macros on a page: one for each knob.
    static let pageSize = RotoCC.controlCount
    /// The most macros: two pages, which holds all of Ctrl-E's.
    public static let maximumMacros = 2 * pageSize
    /// How long after a knob's last report the instrument's value is kept from moving it, in seconds.
    public static let holdSeconds: TimeInterval = 0.25
    /// The shortest time between two value texts for one knob: 12 a second.
    public static let valueTextInterval: TimeInterval = 1.0 / 12.0

    /// The instrument's name, as the MENU window's top line shows it, or `nil` with none loaded.
    public private(set) var instrumentName: String?
    /// The number of macros, 0–16.
    public private(set) var macroCount = 0
    /// The page the knobs show, from 0.
    public private(set) var pageIndex = 0
    /// Whether the Roto-Control is in PLUGIN mode, as the owner last said.
    public private(set) var isInPluginMode = false
    /// The loaded preset's name, or `nil` while it is unknown.
    public private(set) var presetName: String?
    /// The names on the knobs, fitted to the device's screens.
    public private(set) var names: [String] = []

    private var values: [Double] = []
    private var texts: [String] = []
    /// The position each knob stands at, by its last report or the last position sent to it; `nil`
    /// until the device has asked for the knob.
    private var knobPosition: [Int?] = []
    private var lastTurn: [TimeInterval?] = []
    private var lastText: [TimeInterval?] = []
    private var shownText: [String?] = []
    /// Whether the user has a hand on each knob, as far as the device says.
    private var isTouched: [Bool] = []

    /// Makes a driver with no instrument.
    public init() {}

    private static func fitted(_ labels: [String?], count: Int) -> [String] {
        let full = (0..<count).map { index -> String in
            let label = index < labels.count ? labels[index] ?? "" : ""
            return label.isEmpty ? "Macro \(index + 1)" : label
        }
        // A page at a time, since those are the names seen together.
        return stride(from: 0, to: count, by: pageSize).flatMap { first -> [String] in
            let page = Array(full[first..<min(first + pageSize, count)])
            return RotoNameFit.fit(page, to: [Int](repeating: RotoSysEx.nameFieldLength - 1, count: page.count))
        }
    }

    // MARK: From the instrument

    /// Takes a newly loaded instrument: its name and how many macros it has (more than
    /// `maximumMacros` are left out). Until `setPreset`, the knobs are named "Macro 1" and so on.
    public mutating func setInstrument(name: String, macroCount: Int) -> [MacroPageMessage] {
        instrumentName = String(name.prefix(RotoSysEx.nameFieldLength - 1))
        self.macroCount = min(max(macroCount, 0), Self.maximumMacros)
        pageIndex = 0
        presetName = nil
        names = Self.fitted([], count: self.macroCount)
        values = [Double](repeating: 0, count: self.macroCount)
        texts = [String](repeating: "", count: self.macroCount)
        forgetKnobs()
        return isInPluginMode ? page : []
    }

    /// Forgets the instrument, because it was closed or its process ended: blanks the page.
    public mutating func clearInstrument() -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        instrumentName = nil
        macroCount = 0
        pageIndex = 0
        presetName = nil
        (names, values, texts) = ([], [], [])
        forgetKnobs()
        return isInPluginMode ? page : []
    }

    /// Sets the loaded preset's name and the macros' names. A missing or empty one leaves the knob
    /// "Macro 1" and so on.
    public mutating func setPreset(name: String?, labels: [String?]) -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        let before = names, presetBefore = presetName
        names = Self.fitted(labels, count: macroCount)
        presetName = name
        guard isInPluginMode else { return [] }
        var messages: [MacroPageMessage] = []
        for macro in shown where names[macro] != before[macro] {
            let number = macro - shown.lowerBound + 1
            messages.append(.message(.mappedControlName(parameterIndex: number, hash: .macroParameter(number), name: names[macro])))
        }
        if presetName != presetBefore { messages.append(trackName) }
        return messages
    }

    /// Takes the macros' values (0–1) and value texts as the instrument has them now. Call it every
    /// 20 ms or so in PLUGIN mode: a value held back while its knob is turned is sent by a later call.
    public mutating func setValues(_ values: [Double], texts: [String], now: TimeInterval) -> [MacroPageMessage] {
        guard values.count == macroCount, texts.count == macroCount else { return [] }
        // An instrument may give a value that isn't a number.
        self.values = values.map { $0.isNaN ? 0 : min(max($0, 0), 1) }
        self.texts = texts
        guard isInPluginMode else { return [] }
        var messages: [MacroPageMessage] = []
        for macro in shown {
            let knob = macro - shown.lowerBound
            let isHeld = isTouched[macro] || lastTurn[macro].map { now - $0 < Self.holdSeconds } ?? false
            let position = RotoFeedback.position(self.values[macro])
            if !isHeld, let stands = knobPosition[macro], abs(stands - position) > 1 {
                messages.append(.knob(knob, position: position))
                knobPosition[macro] = position
            }
            if let shown = shownText[macro], shown != texts[macro],
               lastText[macro].map({ now - $0 >= Self.valueTextInterval }) ?? true {
                shownText[macro] = texts[macro]
                lastText[macro] = now
                messages.append(.message(.showValue(.knob, control: knob, text: texts[macro])))
            }
        }
        return messages
    }

    // MARK: From the Roto-Control

    /// The device entered PLUGIN mode, or said again that it is in it: lists the instrument.
    public mutating func enterPluginMode() -> [MacroPageMessage] {
        isInPluginMode = true
        forgetKnobs()
        return page
    }

    /// The device left PLUGIN mode, or the page lost it to another owner.
    public mutating func leavePluginMode() {
        isInPluginMode = false
        forgetKnobs()
    }

    /// Takes one message or control of PLUGIN mode from the Roto-Control: the answer, and the macro
    /// the user turned, if any.
    public mutating func fromDevice(_ input: RotoInput, now: TimeInterval) -> (messages: [MacroPageMessage], turn: MacroTurn?) {
        guard isInPluginMode else { return ([], nil) }
        switch input {
        case .message(.setFirstPlugin(0)):
            return (pluginList, nil)
        case .message(.macroPage(let index)):
            // The device then asks for its eight knobs again, with the same numbers on every page.
            pageIndex = min(max(index, 0), pageCount - 1)
            forgetKnobs()
            return ([], nil)
        case .message(.controlMapped(let mapping)):
            let number = mapping.parameterIndex
            guard (1...Self.pageSize).contains(number) else { return ([], nil) }
            let macro = shown.lowerBound + number - 1
            guard shown.contains(macro) else {
                // Named blank, in case the knob would keep its name from the page before (a guess).
                return (pageIndex > 0 ? [.message(.learnParameter(.macro(number, name: "", position: 0)))] : [], nil)
            }
            let position = RotoFeedback.position(values[macro])
            knobPosition[macro] = position
            shownText[macro] = texts[macro]
            return ([.message(.learnParameter(.macro(number, name: names[macro], position: position)))], nil)
        case .control(.knob(let knob, let position)):
            let macro = shown.lowerBound + knob
            // Until the device has asked for the knob, it stands where another mode or page left it.
            guard shown.contains(macro), knobPosition[macro] != nil else { return ([], nil) }
            lastTurn[macro] = now
            knobPosition[macro] = position
            let value = RotoFeedback.fraction(position)
            values[macro] = value
            return ([], MacroTurn(macro: macro, value: value))
        case .control(.touch(let knob, let touched)):
            let macro = shown.lowerBound + knob
            if shown.contains(macro) { isTouched[macro] = touched }
            return ([], nil)
        default:
            return ([], nil)
        }
    }

    private var pageCount: Int { max(1, (macroCount + Self.pageSize - 1) / Self.pageSize) }

    /// The macros on the page shown.
    private var shown: Range<Int> {
        let first = pageIndex * Self.pageSize
        return first..<max(first, min(first + Self.pageSize, macroCount))
    }

    private mutating func forgetKnobs() {
        isTouched = [Bool](repeating: false, count: macroCount)
        knobPosition = [Int?](repeating: nil, count: macroCount)
        lastTurn = [TimeInterval?](repeating: nil, count: macroCount)
        lastText = [TimeInterval?](repeating: nil, count: macroCount)
        shownText = [String?](repeating: nil, count: macroCount)
    }

    /// The whole page: the list of plugins and the MENU window's bottom line.
    private var page: [MacroPageMessage] { pluginList + [trackName] }

    private var pluginList: [MacroPageMessage] {
        guard let instrumentName else {
            return [.message(.pluginCount(0)), .message(.firstPlugin(0)), .message(.pluginDetailsEnd)]
        }
        return [.message(.pluginCount(1)), .message(.firstPlugin(0)),
                .message(.pluginDetails(.macro(index: 0, name: instrumentName, pages: pageCount))),
                .message(.pluginDetailsEnd),
                .message(.dawSelectPlugin(index: 0, macroPage: pageIndex, force: false))]
    }

    /// SET CURRENT TRACK NAME with the preset's name, for the MENU window's bottom line; empty while
    /// there is none, so that no earlier name stays.
    private var trackName: MacroPageMessage { .message(.currentTrackName(presetName ?? "")) }
}
