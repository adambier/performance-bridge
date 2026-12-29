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

/// A knob that took a control in the device's own learn mode.
public struct LearnedKnob: Equatable, Sendable {
    /// The knob, from 0; knob 8 is the first of the second page.
    public var knob: Int
    /// The control offered to it.
    public var control: PluginControl

    /// Makes one.
    public init(knob: Int, control: PluginControl) {
        self.knob = knob
        self.control = control
    }
}

/// A hosted instrument's macros and the controls the user assigned, as a `KnobLayout` gives them, on macro
/// pages of the Roto-Control: eight knobs a page, up to four pages. The device's arrow buttons change the
/// page. With no instrument it lists no plugin, which blanks the page.
///
/// LEARN on the device assigns controls to the knobs, in the device's own learn mode (docs/ROTO-CONTROL.md,
/// test 24). It is the only such mode: one in the app as well, with screens of its own, was confusing (Adam,
/// 2026-12-25). The device draws the screens itself and says which knob it is only once it is offered a
/// control (`offer`), so nothing else is sent meanwhile. A knob learned is stored under the plugin's hash, and
/// the device then asks for that knob alone, so the page is listed under a new hash afterward (`pageRound`).
///
/// Its owner tells it when the device enters and leaves PLUGIN mode; outside that mode it returns
/// no messages and only remembers. With several instruments, `InstrumentPages` has one of these for each, and only the
/// chosen one is in PLUGIN mode. Pure: no I/O, and the time is passed in, in seconds.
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
    /// The parameter numbers offered in learn mode, past the page's own 1 to 8: a block for each hash, so
    /// that a number tells which hash it was learned under. All fit the 14 bits there are.
    static let firstOffered = 128, offeredPerRound = 32, offeredRounds = 500

    /// The instrument's name, as the MENU window's top line shows it, or `nil` with none loaded.
    public private(set) var instrumentName: String?
    /// What the knobs control.
    public private(set) var layout = KnobLayout()
    /// Whether the device is in its own learn mode.
    public private(set) var isLearning = false
    /// Which of the page's hashes the next list of plugins uses. Keep it from launch to launch, since the
    /// device keeps what it has learned (`setPageRound`).
    public var pageRound: Int { isSpoiled ? round + 1 : round }
    private(set) var round = 0
    /// Whether the device has learned a knob under the hash in use.
    private(set) var isSpoiled = false
    /// The round that comes after this one, if another page has the next number.
    var nextRound: Int?
    /// The other plugins of the list, before and after this one.
    var before: [RotoPluginDetails] = [], after: [RotoPluginDetails] = []
    /// Whether the page is to be listed again once learn mode ends.
    private var needsList = false
    /// The control offered last, and how many the device has taken since LEARN was pressed.
    private var offered: PluginControl?, learnedCount = 0
    /// The page of a knob learned past the last page there is, until the layout that has it comes.
    private var newPage: Int?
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
    /// The parameter number and hash the device last asked for each knob with (CONTROL MAPPED), which the
    /// answers carry. Under Bitwig's hash the numbers were 1 to 8 on every page; under one of the project's
    /// own, the second page's were 9 to 16 (docs/ROTO-CONTROL.md, test 22).
    private var asked: [RotoControlMapping?] = []
    /// Whether the device has numbered a second page's knobs from 9. From then on, a knob's number says which
    /// page the device shows.
    private var numbersRunOn = false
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
    /// knobs are named "Macro 1" and so on. A knob is told nothing until the first `setValues`, since it would
    /// otherwise go to 0 and then to its value, and a turn made meanwhile moves nothing.
    public mutating func setInstrument(name: String, layout: KnobLayout) -> [MacroPageMessage] {
        instrumentName = String(name.prefix(RotoSysEx.nameFieldLength - 1))
        self.layout = layout
        pageIndex = 0
        presetName = nil
        names = Self.fitted([], layout)
        (values, texts, untold, unsettled) = ([], [], [], [])
        (offered, newPage) = (nil, nil)
        resize()
        untold = Set(values.indices.filter { layout[$0].isUsed })
        forgetKnobs()
        return listed()
    }

    /// Forgets the instrument, because it was closed or its process ended: blanks the page.
    public mutating func clearInstrument() -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        instrumentName = nil
        layout = KnobLayout()
        pageIndex = 0
        presetName = nil
        (names, values, texts, untold, unsettled) = ([], [], [], [], [])
        (offered, newPage) = (nil, nil)
        resize()
        forgetKnobs()
        return listed()
    }

    /// Takes a changed list of what the knobs control, with their names. A knob whose control changed is
    /// told its name and position at the next `setValues` of this revision, once it isn't being turned:
    /// the knob goes to the control's value, never the control to the knob's.
    public mutating func setLayout(_ new: KnobLayout, labels: [String?]) -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        let old = layout, pages = layout.pageCount
        layout = new
        defer { newPage = nil }
        resize()
        let changed = (0..<values.count).filter { new.differs(from: old, at: $0) }
        untold.formUnion(changed)
        for knob in changed { (values[knob], texts[knob]) = (0, "") }
        let renamed = rename(labels)
        if layout.pageCount != pages { return pagesChanged() }
        return isInPluginMode && !isLearning ? renamed : []
    }

    /// Lists the plugin again with its new number of pages. The page is forced, as the one shown may be gone.
    private mutating func pagesChanged() -> [MacroPageMessage] {
        pageIndex = min(newPage ?? pageIndex, layout.pageCount - 1)
        forgetKnobs()
        return listed(force: true)
    }

    /// Takes the round kept from the last launch, before the device is connected. A number from a damaged
    /// file is cut to one that can still be counted on from.
    public mutating func setPageRound(_ new: Int) { (round, isSpoiled) = (min(max(new, 0), 1_000_000_000), false) }

    /// Offers a control the user has moved to the knob the device is learning: LEARN PARAM. If there is
    /// one, the device answers with it, and `fromDevice` returns it as `learned`; otherwise it says nothing.
    /// The device shows `name`, the one the plugin gives the control now, or the control's own if that is blank.
    public mutating func offer(_ control: PluginControl, name: String = "", value: Double) -> [MacroPageMessage] {
        guard isInPluginMode, isLearning, instrumentName != nil else { return [] }
        offered = control
        let number = Self.firstOffered + round % Self.offeredRounds * Self.offeredPerRound + learnedCount % Self.offeredPerRound
        let name = name.trimmingCharacters(in: .whitespaces)
        let fitted = RotoNameFit.fit([name.isEmpty ? control.name : name], to: [RotoSysEx.nameFieldLength - 1]).first ?? ""
        return [.message(.learnParameter(RotoParameterDetails(
            index: number, hash: .of("performance-bridge control \(number)", length: 6), name: fitted,
            position: RotoFeedback.position(value.isNaN ? 0 : min(max(value, 0), 1)), isMacro: true)))]
    }

    /// Sets the loaded preset's name and the knobs' names. A macro without one is "Macro 1" and so on.
    public mutating func setPreset(name: String?, labels: [String?]) -> [MacroPageMessage] {
        guard instrumentName != nil else { return [] }
        let isNew = name != presetName
        presetName = name
        let messages = rename(labels)
        guard isInPluginMode, !isLearning else { return [] }
        return messages + (isNew ? [trackName] : [])
    }

    /// Takes new names: the messages for those on the page that changed, but for a knob that is still to be
    /// told of its new control or that the device hasn't asked for yet. Such a knob gets its name when it is told.
    private mutating func rename(_ labels: [String?]) -> [MacroPageMessage] {
        let before = names
        names = Self.fitted(labels, layout)
        return shown.filter { layout[$0].isUsed && !untold.contains($0) && asked[$0] != nil && (!before.indices.contains($0) || names[$0] != before[$0]) }.map { knob in
            let (number, hash) = parameter(of: knob)
            return .message(.mappedControlName(parameterIndex: number, hash: hash, name: names[knob]))
        }
    }

    /// The parameter number and hash a knob on the page shown goes by: those the device asked with, or, until
    /// it has, its number on the page and Bitwig's hash for that.
    private func parameter(of knob: Int) -> (number: Int, hash: RotoHash) {
        if let mapping = asked[knob] { return (mapping.parameterIndex, mapping.parameterHash) }
        let number = knob - shown.lowerBound + 1
        return (number, .macroParameter(number))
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
        // In learn mode a LEARN PARAM would go to the knob being learned.
        guard !isLearning else { return [] }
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
            if let shownNow = shownText[knob], shownNow != texts[knob],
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
        let name = names.indices.contains(knob) ? names[knob] : ""
        let (number, hash) = parameter(of: knob)
        return .message(.learnParameter(RotoParameterDetails(index: number, hash: hash, name: name, position: position, isMacro: true)))
    }

    // MARK: From the Roto-Control

    /// The device entered PLUGIN mode, or said again that it is in it: lists the instrument.
    public mutating func enterPluginMode() -> [MacroPageMessage] {
        isInPluginMode = true
        endLearning()
        forgetKnobs()
        return listed()
    }

    /// The device left PLUGIN mode, or the page lost it to another owner.
    public mutating func leavePluginMode() {
        isInPluginMode = false
        endLearning()
        forgetKnobs()
    }

    /// The user chose this instrument while the device is in its learn mode: goes on with that, and lists the instrument
    /// once it ends.
    mutating func enterLearning() {
        _ = enterPluginMode()
        (isLearning, needsList) = (true, true)
    }

    /// The user chose this instrument on the device, which has the list: selects it there too, as Melbourne Instruments'
    /// integrations do. The device then asks for its knobs (an inference from test 15; docs/ROTO-CONTROL.md).
    mutating func enterChosenOnDevice() -> [MacroPageMessage] {
        isInPluginMode = true
        endLearning()
        forgetKnobs()
        // Under a new hash the device must have the list first.
        return isSpoiled ? listed() : [selection(force: false), trackName]
    }

    /// Lists the plugins again, because another one of the list has changed.
    mutating func relist() -> [MacroPageMessage] {
        forgetKnobs()
        return listed()
    }

    private mutating func endLearning() { (isLearning, needsList, offered, learnedCount) = (false, false, nil, 0) }

    /// The user pressed LEARN: the device is in its learn mode, or has left it and asks for its knobs again.
    private mutating func setLearning(_ on: Bool) -> Answer {
        guard !on else {
            isLearning = true
            return Answer(learning: true)
        }
        let lists = isSpoiled || needsList
        endLearning()
        forgetKnobs()
        return Answer(messages: lists ? listed() : [trackName], learning: false)
    }

    /// What `fromDevice` returns.
    public struct Answer: Equatable, Sendable {
        /// The messages for the device.
        public var messages: [MacroPageMessage] = []
        /// The knob the user turned to move its control.
        public var turn: KnobTurn?
        /// Whether the device has now entered its learn mode (true) or left it (false).
        public var learning: Bool?
        /// The knob that took the control offered in learn mode.
        public var learned: LearnedKnob?
        /// The instrument the user has now chosen on the device; only from `InstrumentPages`.
        public var chosen: UUID?
    }

    /// Takes one message or control of PLUGIN mode from the Roto-Control.
    public mutating func fromDevice(_ input: RotoInput, now: TimeInterval) -> Answer {
        guard isInPluginMode else { return Answer() }
        switch input {
        case .message(.setFirstPlugin(0)):
            guard !isLearning else {
                needsList = true
                return Answer()
            }
            startNewRound()
            return Answer(messages: pluginList(force: false))
        case .message(.learnMode(let on)):
            return setLearning(on)
        case .message(.controlLearned(let kind, let control)):
            // Whatever took it, a button too, the device now keeps it under this hash.
            guard isLearning else { return Answer() }
            isSpoiled = true
            learnedCount += 1
            // The knob is counted from the first page's first: 10 for the second page's third knob (observed 2026-12-26).
            // One past the last page adds its page, once the layout with it comes.
            guard kind == .knob, (0..<KnobLayout.maximumKnobs).contains(control), instrumentName != nil,
                  let taken = offered else { return Answer() }
            offered = nil
            // The device shows the knob's page, also where it sent nothing on the way there.
            let page = control / Self.pageSize
            newPage = page < layout.pageCount ? nil : page
            if newPage == nil { pageIndex = page }
            return Answer(learned: LearnedKnob(knob: control, control: taken))
        case .message(.macroPage(let index)):
            // The device then asks for its eight knobs again (`asked` says with which numbers).
            pageIndex = min(max(index, 0), layout.pageCount - 1)
            forgetKnobs()
            return Answer()
        case .message(.controlMapped(let mapping)):
            followPage(of: mapping)
            let number = mapping.parameterIndex, knob = shown.lowerBound + mapping.control
            guard instrumentName != nil, !isLearning else { return Answer() }
            if number >= Self.firstOffered, (number - Self.firstOffered) / Self.offeredPerRound == round % Self.offeredRounds {
                // Learned under this very hash, in a round that was not kept: the other knobs would stay dark.
                isSpoiled = true
                forgetKnobs()
                return Answer(messages: listed())
            }
            // Only a knob's own parameter, numbered on its page or on from the pages before; not a button's.
            guard mapping.kind == .knob, (0..<Self.pageSize).contains(mapping.control),
                  number == mapping.control + 1 || number == knob + 1 else { return Answer() }
            asked[knob] = mapping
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

    /// Goes to the page the device shows, where a knob's number tells. Under a hash of the project's own, an arrow
    /// button has been observed to bring no page index (`macroPage`), only ROTO PAGE LEFT or RIGHT and then the
    /// knobs by number (2026-12-26). Under Bitwig's, the index came and the numbers were 1 to 8 on every page.
    private mutating func followPage(of mapping: RotoControlMapping) {
        let number = mapping.parameterIndex - 1, page = number / Self.pageSize
        guard mapping.kind == .knob, instrumentName != nil, number >= 0,
              number % Self.pageSize == mapping.control, number < KnobLayout.maximumKnobs else { return }
        if page > 0 { numbersRunOn = true }
        guard page < layout.pageCount else {
            // A blank page that isn't in the app: a turn there must not move what the last page shown had.
            forgetKnobs()
            return
        }
        guard numbersRunOn, page != pageIndex else { return }
        pageIndex = page
        forgetKnobs()
    }

    private mutating func turned(_ knob: Int, to position: Int, now: TimeInterval) -> Answer {
        guard !isLearning else { return Answer() }
        lastTurn[knob] = now
        knobPosition[knob] = position
        guard layout[knob].isUsed, !untold.contains(knob) else { return Answer() }
        if unsettled.contains(knob) {
            guard abs(position - RotoFeedback.position(values[knob])) <= Self.settledDistance else { return Answer() }
            unsettled.remove(knob)
        }
        let value = RotoFeedback.fraction(position)
        values[knob] = value
        return Answer(turn: KnobTurn(knob: knob, value: value, revision: layout.revision))
    }

    /// The knobs on the page shown, the empty ones too; none without an instrument.
    private var shown: Range<Int> {
        let first = pageIndex * Self.pageSize
        return first..<(instrumentName == nil ? first : first + Self.pageSize)
    }

    /// Makes room for every knob on the pages there are.
    private mutating func resize() {
        let count = instrumentName == nil ? 0 : layout.pageCount * Self.pageSize
        func fit<Value>(_ list: inout [Value], _ filler: Value) {
            list = Array(list.prefix(count)) + [Value](repeating: filler, count: max(0, count - list.count))
        }
        fit(&values, 0)
        fit(&texts, "")
        fit(&knobPosition, nil)
        fit(&lastTurn, nil)
        fit(&lastText, nil)
        fit(&shownText, nil)
        fit(&asked, nil)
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
        asked = [RotoControlMapping?](repeating: nil, count: values.count)
    }

    /// The whole page, the list of plugins and the MENU window's bottom line, in PLUGIN mode. In learn mode it
    /// waits until that ends.
    private mutating func listed(force: Bool = false) -> [MacroPageMessage] {
        guard isInPluginMode else { return [] }
        guard !isLearning else {
            needsList = true
            return []
        }
        startNewRound()
        return pluginList(force: force) + [trackName]
    }

    /// Goes on to a new hash if the device has learned a knob under this one.
    private mutating func startNewRound() { (round, isSpoiled) = (isSpoiled ? nextRound ?? round + 1 : round, false) }

    /// The page as PLUGIN DETAILS describes it. Not under the hash Bitwig's integration uses, with which LEARN
    /// has been observed to send nothing (docs/ROTO-CONTROL.md, test 23).
    static func details(index: Int = 0, name: String, pages: Int, round: Int) -> RotoPluginDetails {
        var details = RotoPluginDetails.macro(index: index, name: name, pages: pages)
        details.hash = .of("performance-bridge instrument \(round)", length: 8)
        return details
    }

    /// This instrument as PLUGIN DETAILS describes it, at a place in the list.
    func details(index: Int) -> RotoPluginDetails {
        Self.details(index: index, name: instrumentName ?? "", pages: layout.pageCount, round: round)
    }

    private func pluginList(force: Bool) -> [MacroPageMessage] {
        guard instrumentName != nil else {
            return [.message(.pluginCount(0)), .message(.firstPlugin(0)), .message(.pluginDetailsEnd)]
        }
        let all = before + [details(index: before.count)] + after
        return [.message(.pluginCount(all.count)), .message(.firstPlugin(0))] + all.map { .message(.pluginDetails($0)) }
            + [.message(.pluginDetailsEnd), selection(force: force)]
    }

    private func selection(force: Bool) -> MacroPageMessage {
        .message(.dawSelectPlugin(index: before.count, macroPage: pageIndex, force: force))
    }

    /// SET CURRENT TRACK NAME, the MENU window's bottom line: the preset's name, or empty while there is none, so
    /// that no earlier one stays.
    private var trackName: MacroPageMessage { .message(.currentTrackName(presetName ?? "")) }
}
