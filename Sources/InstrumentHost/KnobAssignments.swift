import Foundation

// What each of the Roto-Control's knobs controls in the hosted instrument: a macro, a control the user
// has assigned, or nothing; and the file of assignments. No Apple code.

/// One of an instrument's controls, or of an effect's after it (an Audio Unit's parameter), by the number and the name the plugin gave
/// as it opened, before a preset could rename it. Both must match for it to be the same control: an
/// update of the plugin may number its controls anew.
public struct PluginControl: Codable, Hashable, Sendable {
    /// The parameter's number (its address).
    public var number: UInt64
    /// Its name.
    public var name: String
    /// The effect whose control it is, by its place in the setup (`EffectSetup.id`), or `nil` for the instrument's own.
    public var effect: UUID?

    /// Makes a control.
    public init(number: UInt64, name: String, effect: UUID? = nil) {
        self.number = number
        self.name = name
        self.effect = effect
    }
}

/// A control the user has assigned to a knob.
public struct KnobAssignment: Codable, Equatable, Sendable {
    /// The knob, from 0; knob 8 is the first of the second page.
    public var knob: Int
    /// The control.
    public var control: PluginControl
    /// The name the user typed for the knob, or `nil` for the plugin's own.
    public var label: String?

    /// Makes an assignment.
    public init(knob: Int, control: PluginControl, label: String? = nil) {
        self.knob = knob
        self.control = control
        self.label = label
    }
}

/// What a knob controls.
public enum KnobContent: Equatable, Sendable {
    /// Nothing.
    case empty
    /// A macro, from 0.
    case macro(Int)
    /// A control the user assigned.
    case control(PluginControl)
    /// A control the user assigned that the instrument no longer has under its number and name, or one of an effect that
    /// isn't loaded now. The knob does nothing.
    case missing(PluginControl)

    /// Whether turning the knob moves something.
    public var isUsed: Bool {
        switch self {
        case .macro, .control: return true
        case .empty, .missing: return false
        }
    }
}

/// The one list that drives the knobs.
public struct KnobLayout: Equatable, Sendable {
    /// The knobs on a page.
    public static let pageSize = 8
    /// The most knobs: four pages.
    public static let maximumKnobs = 4 * pageSize

    /// What each knob controls, up to the last that isn't empty.
    public private(set) var contents: [KnobContent]
    /// Which of an instrument's sets of macros `.macro` means: 0, or 1 for those of a preset with two parts
    /// (Analog Lab V). With another set, every knob with a macro controls something else.
    public var macroSet: Int
    /// Counts the changes, so that a value read or a turn made before one isn't taken for the control
    /// that came after it.
    public var revision: Int

    /// Makes a layout; empty knobs at the end are left out, and any past `maximumKnobs`.
    public init(_ contents: [KnobContent] = [], macroSet: Int = 0, revision: Int = 0) {
        var kept = Array(contents.prefix(Self.maximumKnobs))
        while kept.last == .empty { kept.removeLast() }
        self.contents = kept
        self.macroSet = macroSet
        self.revision = revision
    }

    /// The macros alone, each on its own knob.
    public static func macros(_ count: Int) -> KnobLayout {
        KnobLayout((0..<min(max(count, 0), MacroPageDriver.maximumMacros)).map { .macro($0) })
    }

    /// What a knob controls.
    public subscript(knob: Int) -> KnobContent { contents.indices.contains(knob) ? contents[knob] : .empty }

    /// Whether a knob controls something else than in another layout.
    func differs(from other: KnobLayout, at knob: Int) -> Bool {
        if case .macro = self[knob], macroSet != other.macroSet { return true }
        return self[knob] != other[knob]
    }

    /// The number of pages: as many as hold every knob that isn't empty, at least one, and at most four.
    public var pageCount: Int { max(1, (contents.count + Self.pageSize - 1) / Self.pageSize) }

    /// The pages and, once they are full, an empty one to choose controls for.
    public var pageCountWithRoom: Int {
        let isFull = contents.count == pageCount * Self.pageSize && !contents.contains(.empty)
        return isFull ? min(pageCount + 1, Self.maximumKnobs / Self.pageSize) : pageCount
    }
}

/// The controls the user has assigned to one instrument's knobs. The macros aren't in it: they have the
/// first knobs, except where something is assigned over them.
public struct KnobAssignments: Codable, Equatable, Sendable {
    /// The assignments, by knob, at most one each.
    public private(set) var all: [KnobAssignment] = []

    /// None.
    public init() {}

    /// Assignments from a file: those for knobs that don't exist, or for a knob that already has one, are
    /// left out.
    public init(_ assignments: [KnobAssignment]) {
        for assignment in assignments where self[assignment.knob] == nil { put(assignment) }
    }

    /// Reads the assignments as `init(_:)` takes them.
    public init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode([KnobAssignment].self))
    }

    /// Writes the assignments as a list.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(all)
    }

    /// The assignment of a knob.
    public subscript(knob: Int) -> KnobAssignment? { all.first { $0.knob == knob } }

    private mutating func put(_ assignment: KnobAssignment) {
        guard (0..<KnobLayout.maximumKnobs).contains(assignment.knob) else { return }
        all.removeAll { $0.knob == assignment.knob }
        all.append(assignment)
        all.sort { $0.knob < $1.knob }
    }

    /// Assigns a control to a knob, in place of what was there. The same control again keeps its name.
    public mutating func assign(_ control: PluginControl, to knob: Int) {
        guard self[knob]?.control != control else { return }
        put(KnobAssignment(knob: knob, control: control))
    }

    /// Takes away what the user assigned to a knob. A macro that belongs there comes back.
    public mutating func clear(_ knob: Int) { all.removeAll { $0.knob == knob } }

    /// Names an assigned knob; a blank name gives it the plugin's own again.
    public mutating func rename(_ knob: Int, to label: String) {
        guard var assignment = self[knob] else { return }
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        assignment.label = label.isEmpty ? nil : label
        put(assignment)
    }

    /// Whether anything is assigned over one of the first `macroCount` knobs.
    public func coversMacros(_ macroCount: Int) -> Bool { all.contains { $0.knob < macroCount } }

    /// Puts every macro back on its knob. Other knobs keep what they have.
    public mutating func restoreMacros(_ macroCount: Int) { all.removeAll { $0.knob < macroCount } }

    /// What each knob controls, for an instrument with `macroCount` macros and these controls. A control
    /// counts as there only with its number and its name, so that an update which numbers the controls anew
    /// moves no other one. (Two controls with one name couldn't be told apart.)
    public func layout(macroCount: Int, controls: [PluginControl], macroSet: Int = 0, revision: Int = 0) -> KnobLayout {
        var contents = KnobLayout.macros(macroCount).contents
        contents += [KnobContent](repeating: .empty, count: KnobLayout.maximumKnobs - contents.count)
        let there = Set(controls)
        for assignment in all {
            contents[assignment.knob] = there.contains(assignment.control) ? .control(assignment.control) : .missing(assignment.control)
        }
        return KnobLayout(contents, macroSet: macroSet, revision: revision)
    }

    /// The knobs' names, before they are shortened: for a macro its own (`nil` for "Macro 1" and so on), and
    /// for an assigned control the one the user typed, or else the one the plugin gives it now: the instrument in `controls`,
    /// and each effect in `effects`.
    public func labels(_ layout: KnobLayout, macros: [String?], controls: [UInt64: String], effects: [UUID: [UInt64: String]] = [:]) -> [String?] {
        layout.contents.enumerated().map { knob, content in
            switch content {
            case .empty, .missing: return nil
            case .macro(let macro): return macros.indices.contains(macro) ? macros[macro] : nil
            case .control(let control):
                if let label = self[knob]?.label { return label }
                let names = control.effect.map { effects[$0] ?? [:] } ?? controls
                let name = names[control.number]?.trimmingCharacters(in: .whitespaces) ?? ""
                return name.isEmpty ? control.name : name
            }
        }
    }
}

/// All that the user has assigned for one instrument of the setup.
public struct AssignedKnobs: Equatable, Sendable {
    /// The instrument's own controls: the same for every copy of it.
    public var own: KnobAssignments
    /// The controls of the effects after this copy. On its knob, one of these goes before one of `own`.
    public var effects: KnobAssignments

    /// Makes the assignments of an instrument and its effects.
    public init(own: KnobAssignments = KnobAssignments(), effects: KnobAssignments = KnobAssignments()) { (self.own, self.effects) = (own, effects) }

    /// What is assigned to each knob.
    public var all: KnobAssignments { KnobAssignments(effects.all + own.all) }
}

/// A change the user makes to the knobs, with its name for Undo in the Edit menu.
public enum KnobChange: Equatable, Sendable {
    /// Assigns a control to a knob.
    case assign(PluginControl, Int)
    /// Takes away what is assigned to a knob, so that a macro that belongs there comes back.
    case clear(Int)
    /// Gives an assigned knob another name.
    case rename(Int, String)
    /// Puts every macro back on its knob.
    case restoreMacros

    /// The assignments after the change, for an instrument with `macroCount` macros.
    public func applied(to assignments: KnobAssignments, macroCount: Int) -> KnobAssignments {
        var changed = assignments
        switch self {
        case .assign(let control, let knob): changed.assign(control, to: knob)
        case .clear(let knob): changed.clear(knob)
        case .rename(let knob, let name): changed.rename(knob, to: name)
        case .restoreMacros: changed.restoreMacros(macroCount)
        }
        return changed
    }

    /// The same for an instrument with effects. A knob is cleared of both kinds, so that a control that was hidden by an
    /// effect's doesn't come back in its place.
    public func applied(to knobs: AssignedKnobs, macroCount: Int) -> AssignedKnobs {
        var changed = knobs
        switch self {
        case .assign(let control, _) where control.effect != nil: changed.effects = applied(to: knobs.effects, macroCount: macroCount)
        case .assign(_, let knob):
            changed.own = applied(to: knobs.own, macroCount: macroCount)
            changed.effects.clear(knob)
        case .rename(let knob, _):
            if knobs.effects[knob] != nil { changed.effects = applied(to: knobs.effects, macroCount: macroCount) } else { changed.own = applied(to: knobs.own, macroCount: macroCount) }
        case .clear, .restoreMacros: changed = AssignedKnobs(own: applied(to: knobs.own, macroCount: macroCount), effects: applied(to: knobs.effects, macroCount: macroCount))
        }
        return changed
    }

    /// The change's name, to follow "Undo", with a knob's number as Settings shows it (e.g., "Clear Knob 3 on Page 2").
    public func title(macroCount: Int, hasWindowKnobs: Bool = false) -> String {
        switch self {
        case .assign(_, let knob): return "Assign \(Self.name(knob))"
        case .clear(let knob): return knob < macroCount ? "Restore \(InstrumentMacros.title(knob, hasWindowKnobs: hasWindowKnobs))" : "Clear \(Self.name(knob))"
        case .rename(let knob, _): return "Rename \(Self.name(knob))"
        case .restoreMacros: return "Restore All Macros"
        }
    }

    private static func name(_ knob: Int) -> String {
        let number = "Knob \(knob % KnobLayout.pageSize + 1)"
        return knob < KnobLayout.pageSize ? number : "\(number) on Page \(knob / KnobLayout.pageSize + 1)"
    }
}

extension KnobAssignments {
    /// Takes away the controls of effects that aren't among these.
    mutating func keepEffects(_ ids: Set<UUID>) { all.removeAll { $0.control.effect.map { !ids.contains($0) } ?? true } }

    /// The first knob whose assignment differs from `other`'s, to show where something changed.
    public func firstDifference(from other: KnobAssignments) -> Int? {
        (0..<KnobLayout.maximumKnobs).first { self[$0] != other[$0] }
    }
}

/// The file of every instrument's assignments. It is apart from the setup's file, which an older version of
/// the app can still read.
public struct KnobAssignmentStore: Sendable {
    /// The folder it is in.
    public let folder: URL

    private struct Entry: Codable {
        var instrument: InstrumentID
        var knobs: [KnobAssignment]
    }

    /// A store in `folder`, which is made when something is first written.
    public init(folder: URL) { self.folder = folder }

    /// The file.
    public var file: URL { folder.appendingPathComponent("Knob Assignments.plist") }

    /// What can go wrong when the file is read.
    public struct Unreadable: Error, Equatable {
        /// The name under which the file was kept, or `nil` if it couldn't be moved.
        public var keptAs: String?
    }

    /// The saved assignments, by instrument; none where there is no file. A file that can't be read is kept
    /// under another name, never over an earlier one, and `Unreadable` is thrown. One with assignments that this
    /// version of the app can't use is copied, since the next save leaves those out.
    public func load() throws -> [InstrumentID: KnobAssignments] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        do {
            let entries = try PropertyListDecoder().decode([Entry].self, from: Data(contentsOf: file))
            let read = Dictionary(entries.map { ($0.instrument, KnobAssignments($0.knobs)) }, uniquingKeysWith: { first, _ in first })
            if read.values.map(\.all.count).reduce(0, +) != entries.map(\.knobs.count).reduce(0, +) { keepCopy() }
            return read
        } catch {
            throw Unreadable(keptAs: setAside())
        }
    }

    /// Copies the file as it is, once: a copy of the same file from an earlier launch will do.
    private func keepCopy() {
        for number in 1...1000 {
            let kept = folder.appendingPathComponent("Knob Assignments (copy\(number == 1 ? "" : " \(number)")).plist")
            if FileManager.default.contentsEqual(atPath: file.path, andPath: kept.path) { return }
            if FileManager.default.fileExists(atPath: kept.path) { continue }
            try? FileManager.default.copyItem(at: file, to: kept)
            return
        }
    }

    private func setAside() -> String? {
        for number in 1...1000 {
            let name = "Knob Assignments (unreadable\(number == 1 ? "" : " \(number)")).plist"
            let kept = folder.appendingPathComponent(name)
            // Moving fails where there is already a file of that name.
            if FileManager.default.fileExists(atPath: kept.path) { continue }
            return (try? FileManager.default.moveItem(at: file, to: kept)) == nil ? nil : name
        }
        return nil
    }

    /// Saves every instrument's assignments, replacing the file in one step. Instruments with none are left
    /// out.
    public func save(_ assignments: [InstrumentID: KnobAssignments]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let entries = assignments.filter { !$0.value.all.isEmpty }.map { Entry(instrument: $0.key, knobs: $0.value.all) }
            .sorted { ($0.instrument.maker, $0.instrument.name) < ($1.instrument.maker, $1.instrument.name) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(entries).write(to: file, options: .atomic)
    }
}
