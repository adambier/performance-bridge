import Foundation

// Choosing one of a hosted instrument's controls from a searchable list with the keyboard. No Apple code.

/// The list of controls to choose from: what the search leaves, which row is selected, and what Return chooses.
public struct ControlSearch: Equatable, Sendable {
    /// Every control, in the instrument's order.
    public let controls: [PluginControl]
    /// What is typed in the search box.
    public var text = "" {
        didSet { if text != oldValue { search() } }
    }
    /// The controls whose names have every word typed, or all of them.
    public private(set) var found: [PluginControl]
    /// The row selected with the arrow keys, as an index into `found`.
    public private(set) var selected: Int?

    /// A list with nothing typed and nothing selected.
    public init(_ controls: [PluginControl]) {
        self.controls = controls
        found = controls
    }

    /// Selects the next row, or the one before. The first press selects the first row, or the last one going up.
    /// At either end the selection stays.
    public mutating func move(down: Bool) {
        guard !found.isEmpty else { return }
        guard let row = selected else { selected = down ? 0 : found.count - 1; return }
        selected = min(max(row + (down ? 1 : -1), 0), found.count - 1)
    }

    /// What Return chooses: the selected row, or else the first one found once something is typed.
    public var chosen: PluginControl? {
        if let selected { return found[selected] }
        return text.isEmpty ? nil : found.first
    }

    /// Searches again. A selected row stays selected while the search still finds it. Once a search leaves it
    /// out, nothing is selected, also after the search is cleared.
    private mutating func search() {
        let control = selected.map { found[$0] }
        let words = text.split(whereSeparator: \.isWhitespace)
        found = words.isEmpty ? controls : controls.filter { control in
            words.allSatisfy { control.name.localizedCaseInsensitiveContains($0) }
        }
        selected = control.flatMap { found.firstIndex(of: $0) }
    }
}
