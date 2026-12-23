import Foundation
#if canImport(RotoControl)
import RotoControl
#endif

// A prototype driver for a plugin that this project hosts itself (`sbdev host`,
// docs/OWN-HOST-PROTOTYPE.md): the plugin's macros (four, or up to eight) on the knobs of one macro page in the
// Roto-Control's PLUGIN mode. The messages and their order are those of `ArturiaRotoDriver` with
// `waitsForControlMapped`, which worked on the device (docs/ROTO-CONTROL.md, test 15;
// docs/ARTURIA.md, test 2). Here the host reads the plugin's values directly, so they are always
// known and are not cut to 7 bits.

/// What `MacroPageDriver` wants done after one call.
public struct MacroPageOutput: Equatable, Sendable {
    /// Messages for the Roto-Control, in order.
    public var toDevice: [ArturiaRotoDeviceMessage] = []
    /// A macro (from 0) the user turned, with its new value from 0 to 1.
    public var turned: Turn?

    /// A macro and its new value.
    public struct Turn: Equatable, Sendable {
        /// The macro, from 0.
        public var macro: Int
        /// The value, 0–1.
        public var value: Double
    }

    /// Makes an output.
    public init(toDevice: [ArturiaRotoDeviceMessage] = [], turned: Turn? = nil) {
        self.toDevice = toDevice
        self.turned = turned
    }
}

/// A hosted plugin's macros, up to eight, on one macro page of the Roto-Control. Pure: no I/O, and the
/// time is passed in, in seconds. It sends the device nothing outside PLUGIN mode.
public struct MacroPageDriver: Sendable {
    /// The number of macros, 1–8: knob 1 is macro 1, and so on.
    public let macroCount: Int

    /// The plugin's name, as the MENU window's top line shows it.
    public let pluginName: String
    /// Whether the Roto-Control is in PLUGIN mode, by what it last sent.
    public private(set) var isInPluginMode = false
    /// The loaded preset's name, or `nil` while it is unknown.
    public private(set) var presetName: String?
    /// The names on the knobs, fitted to the device's screens.
    public private(set) var names: [String]

    private var values: [Double]
    private var texts: [String]
    /// The position each knob stands at, by its last report or the last position sent to it.
    private var knobPosition: [Int?] = []
    private var lastTurn: [TimeInterval?] = []
    private var lastText: [TimeInterval?] = []
    private var shownText: [String?] = []

    /// Makes a driver for a plugin. Until `setPreset`, the knobs are named "Macro 1" and so on.
    public init(pluginName: String, macroCount: Int = 4) {
        self.pluginName = String(pluginName.prefix(RotoSysEx.nameFieldLength - 1))
        self.macroCount = min(max(macroCount, 1), 8)
        names = Self.fitted([], count: self.macroCount)
        values = [Double](repeating: 0, count: self.macroCount)
        texts = [String](repeating: "", count: self.macroCount)
        forgetKnobs()
    }

    private static func fitted(_ labels: [String?], count: Int) -> [String] {
        let full = (0..<count).map { index -> String in
            let label = index < labels.count ? labels[index] ?? "" : ""
            return label.isEmpty ? "Macro \(index + 1)" : label
        }
        return RotoNameFit.fit(full, to: [Int](repeating: RotoSysEx.nameFieldLength - 1, count: count))
    }

    private static func position(_ value: Double) -> Int {
        Int((min(max(value, 0), 1) * Double(RotoSysEx.maximum14Bit)).rounded())
    }

    // MARK: From the plugin

    /// Sets the loaded preset's name and its labels for the macros. A missing or empty label
    /// leaves the knob "Macro 1" and so on.
    public mutating func setPreset(name: String?, labels: [String?]) -> MacroPageOutput {
        let before = names, nameBefore = presetName
        names = Self.fitted(labels, count: macroCount)
        presetName = name
        guard isInPluginMode else { return MacroPageOutput() }
        var messages: [ArturiaRotoDeviceMessage] = []
        for macro in 0..<macroCount where names[macro] != before[macro] {
            messages.append(.message(.mappedControlName(parameterIndex: macro + 1, hash: .macroParameter(macro + 1), name: names[macro])))
        }
        if presetName != nameBefore { messages += trackName }
        return MacroPageOutput(toDevice: messages)
    }

    /// Takes the macros' values (0–1) and value texts as the plugin has them now. Call it
    /// every 20 ms or so: a value held back while its knob is turned is sent by a later call.
    public mutating func setValues(_ values: [Double], texts: [String], now: TimeInterval) -> MacroPageOutput {
        guard values.count == macroCount, texts.count == macroCount else { return MacroPageOutput() }
        self.values = values
        self.texts = texts
        guard isInPluginMode else { return MacroPageOutput() }
        var messages: [ArturiaRotoDeviceMessage] = []
        for macro in 0..<macroCount {
            let isHeld = lastTurn[macro].map { now - $0 < ArturiaRotoDriver.holdSeconds } ?? false
            let position = Self.position(values[macro])
            // A knob not yet asked for with CONTROL MAPPED has no position and is left alone.
            if !isHeld, let stands = knobPosition[macro], abs(stands - position) > 1 {
                messages.append(.knob(macro, position: position))
                knobPosition[macro] = position
            }
            if let shown = shownText[macro], shown != texts[macro],
               lastText[macro].map({ now - $0 >= ArturiaRotoDriver.valueTextInterval }) ?? true {
                shownText[macro] = texts[macro]
                lastText[macro] = now
                messages.append(.message(.showValue(.knob, control: macro, text: texts[macro])))
            }
        }
        return MacroPageOutput(toDevice: messages)
    }

    // MARK: From the Roto-Control

    /// Takes one message or control from the Roto-Control.
    public mutating func fromDevice(_ input: RotoInput, now: TimeInterval) -> MacroPageOutput {
        switch input {
        case .message(.pluginMode):
            isInPluginMode = true
            forgetKnobs()
            return MacroPageOutput(toDevice: pluginList + trackName)
        case .message(.allTracksMode), .message(.singleTrackMode):
            isInPluginMode = false
            forgetKnobs()
            return MacroPageOutput()
        case .message(.setFirstPlugin(0)) where isInPluginMode:
            return MacroPageOutput(toDevice: pluginList)
        case .message(.controlMapped(let mapping)) where isInPluginMode:
            let macro = mapping.parameterIndex - 1
            guard (0..<macroCount).contains(macro) else { return MacroPageOutput() }
            let position = Self.position(values[macro])
            knobPosition[macro] = position
            shownText[macro] = texts[macro]
            return MacroPageOutput(toDevice: [.message(.learnParameter(.macro(macro + 1, name: names[macro], position: position)))])
        case .control(.knob(let knob, let position)) where isInPluginMode && (0..<macroCount).contains(knob):
            lastTurn[knob] = now
            knobPosition[knob] = position
            let value = Double(position) / Double(RotoSysEx.maximum14Bit)
            values[knob] = value
            return MacroPageOutput(turned: .init(macro: knob, value: value))
        default:
            return MacroPageOutput()
        }
    }

    private mutating func forgetKnobs() {
        knobPosition = [Int?](repeating: nil, count: macroCount)
        lastTurn = [TimeInterval?](repeating: nil, count: macroCount)
        lastText = [TimeInterval?](repeating: nil, count: macroCount)
        shownText = [String?](repeating: nil, count: macroCount)
    }

    private var pluginList: [ArturiaRotoDeviceMessage] {
        [.message(.pluginCount(1)), .message(.firstPlugin(0)),
         .message(.pluginDetails(.macro(index: 0, name: pluginName, pages: 1))),
         .message(.pluginDetailsEnd),
         .message(.dawSelectPlugin(index: 0, macroPage: 0, force: false))]
    }

    /// SET CURRENT TRACK NAME with the preset's name, for the MENU window's bottom line.
    private var trackName: [ArturiaRotoDeviceMessage] {
        presetName.map { [.message(.currentTrackName($0))] } ?? []
    }
}
