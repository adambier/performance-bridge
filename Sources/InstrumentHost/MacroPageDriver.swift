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

/// A knob the user turned on the Roto-Control, with its new value.
public struct KnobTurn: Equatable, Sendable {
    /// The knob, from 0; knob 8 is the first of the second page.
    public var knob: Int
    /// The value, 0–1.
    public var value: Double
    /// The `KnobLayout.revision` the turn was made with.
    public var revision: Int

    /// Makes a turn.
    public init(knob: Int, value: Double, revision: Int = 0) {
        self.knob = knob
        self.value = value
        self.revision = revision
    }
}

/// A hosted instrument's macros and the controls the user assigned, as a `KnobLayout` gives them, on macro
/// pages of the Roto-Control: eight knobs a page, up to four pages. The device's arrow buttons change the
/// page. With no instrument it lists no plugin, which blanks the page.
///
/// While it assigns, a turned knob moves nothing: it is the one chosen for the next control. Its own
/// screen then says what to do, where the user is looking (Adam, 2026-12-25: with only the MENU window's
/// bottom line, nothing seemed to happen), and so does that line, instead of naming the preset.
///
/// Its owner tells it when the device enters and leaves PLUGIN mode; outside that mode it returns
/// no messages and only remembers. Pure: no I/O, and the time is passed in, in seconds.
public struct MacroPageDriver: Sendable {
    /// The knobs on a page.
    static let pageSize = KnobLayout.pageSize
    /// The most macros: two pages, which holds all of Ctrl-E's.
    public static let maximumMacros = 2 * pageSize
    /// How long after a knob's last report the instrument's value is kept from moving it, in seconds.
    public static let holdSeconds: TimeInterval = 0.25
    /// The shortest time between two value texts for one knob: 12 a second.
    public static let valueTextInterval: TimeInterval = 1.0 / 12.0
    /// How near its control's value a knob must first be turned after it was given that control, of
    /// 16,383. A turn further off was made before the knob got there, and would make the control jump.
    static let settledDistance = 1024
    /// What the MENU window's bottom line says while no knob is chosen; it holds 12 characters.
    static let assigningText = "Assign Knobs"
    /// What the chosen knob's own screen says, in place of its name.
    static let chosenText = "Learning..."

    /// The instrument's name, as the MENU window's top line shows it, or `nil` with none loaded.
    public private(set) var instrumentName: String?
    /// What the knobs control.
    public private(set) var layout = KnobLayout()
    /// Whether controls are being assigned.
    public private(set) var isAssigning = false
    /// The knob turned last while assigning, which the next control goes to.
    public private(set) var chosenKnob: Int?
    /// The page the knobs show, from 0.
    public private(set) var pageIndex = 0
    /// Whether the Roto-Control is in PLUGIN mode, as the owner last said.
    public private(set) var isInPluginMode = false
    /// The loaded preset's name, or `nil` while it is unknown.
    public private(set) var presetName: String?
    /// The names on the knobs, fitted to the device's screens; empty for one that controls nothing.
    public private(set) var names: [String] = []

    // For every knob on the pages there are, also the empty ones.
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
    /// The knobs whose content has changed and which the device hasn't been told of: their control's value
    /// isn't known yet, or the knob is still being turned.
    private var untold: Set<Int> = []
    /// The knobs that haven't been turned from their control's value yet (`settledDistance`).
    private var unsettled: Set<Int> = []

    /// Makes a driver with no instrument.
    public init() {}

    private static func fitted(_ labels: [String?], _ layout: KnobLayout) -> [String] {
        let full = layout.contents.enumerated().map { knob, content -> String in
            let label = knob < labels.count ? labels[knob] ?? "" : ""
            switch content {
            case .empty, .missing: return ""
            case .macro(let macro): return label.isEmpty ? "Macro \(macro + 1)" : label
            case .control(let control): return label.isEmpty ? control.name : label
            }
        }
        // A page at a time, since those are the names seen together.
        return stride(from: 0, to: full.count, by: pageSize).flatMap { first -> [String] in
            let page = Array(full[first..<min(first + pageSize, full.count)])
            return RotoNameFit.fit(page, to: [Int](repeating: RotoSysEx.nameFieldLength - 1, count: page.count))
        }
    }

    // MARK: From the instrument

    /// Takes a newly loaded instrument: its name and what its knobs control. Until `setPreset`, the macros'
    /// knobs are named "Macro 1" and so on.
    public mutating func setInstrument(name: String, layout: KnobLayout) -> [MacroPageMessage] {
        instrumentName = String(name.prefix(RotoSysEx.nameFieldLength - 1))
        self.layout = layout
        (isAssigning, chosenKnob) = (false, nil)
        pageIndex = 0
        presetName = nil
        names = Self.fitted([], layout)
        (values, texts, untold, unsettled) = ([], [], [], [])
        resize()
        forgetKnobs()
        return isInPluginMode ? page : []
    }

    /// Forgets the instrument, because it was closed or its process ended: blanks the page.
    public mutating func clearInstrument() -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        instrumentName = nil
        layout = KnobLayout()
        (isAssigning, chosenKnob) = (false, nil)
        pageIndex = 0
        presetName = nil
        (names, values, texts, untold, unsettled) = ([], [], [], [], [])
        resize()
        forgetKnobs()
        return isInPluginMode ? page : []
    }

    /// Takes a changed list of what the knobs control, with their names. A knob whose control changed is
    /// told its name and position at the next `setValues` of this revision, once it isn't being turned:
    /// the knob goes to the control's value, never the control to the knob's.
    public mutating func setLayout(_ new: KnobLayout, labels: [String?]) -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        let old = layout, pages = pageCount, line = menuLine, wasChosen = chosenKnob
        layout = new
        chosenKnob = nil
        resize()
        let changed = (0..<values.count).filter { old[$0] != new[$0] }
        untold.formUnion(changed)
        for knob in changed { (values[knob], texts[knob]) = (0, "") }
        let renamed = rename(labels)
        if pageCount != pages { return pagesChanged() }
        guard isInPluginMode else { return [] }
        return renamed + nameAgain(wasChosen) + (menuLine != line ? [trackName] : [])
    }

    /// Starts assigning, or ends it. Either way no knob is chosen afterward.
    public mutating func setAssigning(_ on: Bool) -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        let pages = pageCount, line = menuLine, wasChosen = chosenKnob
        if isAssigning, !on {
            // A knob turned only to choose it may stand away from its control's value.
            unsettled.formUnion(values.indices)
        }
        isAssigning = on
        chosenKnob = nil
        resize()
        if pageCount != pages { return pagesChanged() }
        return nameAgain(wasChosen) + (isInPluginMode && menuLine != line ? [trackName] : [])
    }

    /// Lists the plugin again with its new number of pages. The page is forced, as the one shown may be gone.
    private mutating func pagesChanged() -> [MacroPageMessage] {
        pageIndex = min(pageIndex, pageCount - 1)
        forgetKnobs()
        return isInPluginMode ? pluginList(force: true) + [trackName] : []
    }

    /// Sets the loaded preset's name and the knobs' names. A macro without one is "Macro 1" and so on.
    public mutating func setPreset(name: String?, labels: [String?]) -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        let line = menuLine
        presetName = name
        let messages = rename(labels)
        guard isInPluginMode else { return [] }
        return messages + (menuLine != line ? [trackName] : [])
    }

    /// Takes new names: the messages for those on the page that changed, but for a knob that is still to be
    /// told of its new control.
    private mutating func rename(_ labels: [String?]) -> [MacroPageMessage] {
        let before = names
        names = Self.fitted(labels, layout)
        return shown.filter { layout[$0].isUsed && !untold.contains($0) && chosenKnob != $0 && (!before.indices.contains($0) || names[$0] != before[$0]) }.map { knob in
            let number = knob - shown.lowerBound + 1
            return .message(.mappedControlName(parameterIndex: number, hash: .macroParameter(number), name: names[knob]))
        }
    }

    /// Gives a knob that is no longer chosen its name back, but for one that is still to be told of its new
    /// control.
    private func nameAgain(_ knob: Int?) -> [MacroPageMessage] {
        guard let knob, isInPluginMode, shown.contains(knob), knobPosition[knob] != nil, !untold.contains(knob) else { return [] }
        return [label(knob, names.indices.contains(knob) ? names[knob] : "")]
    }

    /// Puts a name on a knob's screen and leaves the knob where it is. A knob that controls nothing gets it
    /// with LEARN PARAM, as it got its blank name.
    private func label(_ knob: Int, _ name: String) -> MacroPageMessage {
        let number = knob - shown.lowerBound + 1
        guard !layout[knob].isUsed else {
            return .message(.mappedControlName(parameterIndex: number, hash: .macroParameter(number), name: name))
        }
        return .message(.learnParameter(.macro(number, name: name, position: knobPosition[knob] ?? 0)))
    }

    /// Takes the knobs' values (0–1) and value texts as the instrument has them now, one for each of the
    /// layout's `contents`; those of another revision are dropped. Call it every 20 ms or so in PLUGIN mode:
    /// a value held back while its knob is turned is sent by a later call.
    public mutating func setValues(_ new: [Double], texts newTexts: [String], revision: Int = 0, now: TimeInterval) -> [MacroPageMessage] {
        let count = layout.contents.count
        guard instrumentName != nil, revision == layout.revision, new.count == count, newTexts.count == count else { return [] }
        // An instrument may give a value that isn't a number.
        values.replaceSubrange(0..<count, with: new.map { $0.isNaN ? 0 : min(max($0, 0), 1) })
        texts.replaceSubrange(0..<count, with: newTexts)
        guard isInPluginMode else {
            untold = []
            return []
        }
        // A knob on another page is told when the device asks for it.
        untold.formIntersection(shown)
        var messages: [MacroPageMessage] = []
        for knob in shown {
            let isHeld = isTouched[knob] || lastTurn[knob].map { now - $0 < Self.holdSeconds } ?? false
            let position = RotoFeedback.position(values[knob])
            if untold.contains(knob) {
                guard !isHeld, knobPosition[knob] != nil else { continue }
                messages.append(tell(knob))
                continue
            }
            guard layout[knob].isUsed else { continue }
            if !isHeld, let stands = knobPosition[knob], abs(stands - position) > 1 {
                messages.append(.knob(knob - shown.lowerBound, position: position))
                knobPosition[knob] = position
            }
            if chosenKnob != knob, let shownNow = shownText[knob], shownNow != texts[knob],
               lastText[knob].map({ now - $0 >= Self.valueTextInterval }) ?? true {
                shownText[knob] = texts[knob]
                lastText[knob] = now
                messages.append(.message(.showValue(.knob, control: knob - shown.lowerBound, text: texts[knob])))
            }
        }
        return messages
    }

    /// LEARN PARAM for a knob on the page: its name and its position, or a blank name for one that controls
    /// nothing, which would otherwise keep the name it had. A blank knob has been observed to report its
    /// turns (docs/ROTO-CONTROL.md, test 23).
    private mutating func tell(_ knob: Int) -> MacroPageMessage {
        let position = RotoFeedback.position(values[knob])
        if untold.remove(knob) != nil { unsettled.insert(knob) }
        knobPosition[knob] = position
        shownText[knob] = texts[knob]
        let name = chosenKnob == knob ? Self.chosenText : names.indices.contains(knob) ? names[knob] : ""
        return .message(.learnParameter(.macro(knob - shown.lowerBound + 1, name: name, position: position)))
    }

    // MARK: From the Roto-Control

    /// The device entered PLUGIN mode, or said again that it is in it: lists the instrument.
    public mutating func enterPluginMode() -> [MacroPageMessage] {
        isInPluginMode = true
        forgetKnobs()
        return page
    }

    /// The device left PLUGIN mode, or the page lost it to another owner. No knob stays chosen.
    public mutating func leavePluginMode() {
        isInPluginMode = false
        chosenKnob = nil
        forgetKnobs()
    }

    /// What `fromDevice` returns.
    public struct Answer: Equatable, Sendable {
        /// The messages for the device.
        public var messages: [MacroPageMessage] = []
        /// The knob the user turned to move its control.
        public var turn: KnobTurn?
        /// The knob the user chose, while assigning, for the next control moved in the instrument's window.
        public var chosen: Int?
    }

    /// Takes one message or control of PLUGIN mode from the Roto-Control.
    public mutating func fromDevice(_ input: RotoInput, now: TimeInterval) -> Answer {
        guard isInPluginMode else { return Answer() }
        switch input {
        case .message(.setFirstPlugin(0)):
            return Answer(messages: pluginList(force: false))
        case .message(.macroPage(let index)):
            // The device then asks for its eight knobs again, with the same numbers on every page.
            pageIndex = min(max(index, 0), pageCount - 1)
            forgetKnobs()
            return Answer()
        case .message(.controlMapped(let mapping)):
            let number = mapping.parameterIndex, knob = shown.lowerBound + number - 1
            guard instrumentName != nil, (1...Self.pageSize).contains(number) else { return Answer() }
            if untold.contains(knob), layout[knob].isUsed {
                // Its value isn't known yet: the next `setValues` answers.
                knobPosition[knob] = 0
                return Answer()
            }
            return Answer(messages: [tell(knob)])
        case .control(.knob(let onPage, let position)):
            let knob = shown.lowerBound + onPage
            // Until the device has asked for the knob, it stands where another mode or page left it.
            guard shown.contains(knob), knobPosition[knob] != nil else { return Answer() }
            return turned(knob, to: position, now: now)
        case .control(.touch(let onPage, let touched)):
            let knob = shown.lowerBound + onPage
            if shown.contains(knob) { isTouched[knob] = touched }
            return Answer()
        default:
            return Answer()
        }
    }

    private mutating func turned(_ knob: Int, to position: Int, now: TimeInterval) -> Answer {
        lastTurn[knob] = now
        knobPosition[knob] = position
        if isAssigning {
            // As value text too, which the screen shows while the knob is turned.
            var messages: [MacroPageMessage] = []
            if lastText[knob].map({ now - $0 >= Self.valueTextInterval }) ?? true || chosenKnob != knob {
                lastText[knob] = now
                messages = [.message(.showValue(.knob, control: knob - shown.lowerBound, text: Self.chosenText))]
            }
            guard chosenKnob != knob else { return Answer(messages: messages) }
            let wasChosen = chosenKnob
            chosenKnob = knob
            return Answer(messages: nameAgain(wasChosen) + [label(knob, Self.chosenText)] + messages + [trackName], chosen: knob)
        }
        guard layout[knob].isUsed, !untold.contains(knob) else { return Answer() }
        if unsettled.contains(knob) {
            guard abs(position - RotoFeedback.position(values[knob])) <= Self.settledDistance else { return Answer() }
            unsettled.remove(knob)
        }
        let value = RotoFeedback.fraction(position)
        values[knob] = value
        return Answer(turn: KnobTurn(knob: knob, value: value, revision: layout.revision))
    }

    private var pageCount: Int { layout.pageCount(isAssigning: isAssigning) }

    /// The knobs on the page shown, the empty ones too; none without an instrument.
    private var shown: Range<Int> {
        let first = pageIndex * Self.pageSize
        return first..<(instrumentName == nil ? first : first + Self.pageSize)
    }

    /// Makes room for every knob on the pages there are.
    private mutating func resize() {
        let count = instrumentName == nil ? 0 : pageCount * Self.pageSize
        func fit<Value>(_ list: inout [Value], _ filler: Value) {
            list = Array(list.prefix(count)) + [Value](repeating: filler, count: max(0, count - list.count))
        }
        fit(&values, 0)
        fit(&texts, "")
        fit(&knobPosition, nil)
        fit(&lastTurn, nil)
        fit(&lastText, nil)
        fit(&shownText, nil)
        fit(&isTouched, false)
        untold.formIntersection(values.indices)
        unsettled.formIntersection(values.indices)
    }

    private mutating func forgetKnobs() {
        isTouched = [Bool](repeating: false, count: values.count)
        knobPosition = [Int?](repeating: nil, count: values.count)
        lastTurn = [TimeInterval?](repeating: nil, count: values.count)
        lastText = [TimeInterval?](repeating: nil, count: values.count)
        shownText = [String?](repeating: nil, count: values.count)
    }

    /// The whole page: the list of plugins and the MENU window's bottom line.
    private var page: [MacroPageMessage] { pluginList(force: false) + [trackName] }

    private func pluginList(force: Bool) -> [MacroPageMessage] {
        guard let instrumentName else {
            return [.message(.pluginCount(0)), .message(.firstPlugin(0)), .message(.pluginDetailsEnd)]
        }
        return [.message(.pluginCount(1)), .message(.firstPlugin(0)),
                .message(.pluginDetails(.macro(index: 0, name: instrumentName, pages: pageCount))),
                .message(.pluginDetailsEnd),
                .message(.dawSelectPlugin(index: 0, macroPage: pageIndex, force: force))]
    }

    /// The MENU window's bottom line: the preset's name or, while assigning, what to do next, with the
    /// chosen knob by its number on the device. Empty while there is no name, so that no earlier one stays.
    private var menuLine: String {
        guard isAssigning else { return presetName ?? "" }
        return chosenKnob.map { "Knob \($0 % Self.pageSize + 1): move" } ?? Self.assigningText
    }

    /// SET CURRENT TRACK NAME with that line.
    private var trackName: MacroPageMessage { .message(.currentTrackName(menuLine)) }
}
