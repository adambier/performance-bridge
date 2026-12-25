// The Knobs list in Settings' Instruments tab: what each of the Roto-Control's knobs controls in the hosted
// instrument, and its name.

import SwiftUI
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// One row for each knob of a page, all of them in view, and a choice of page once there is more than one.
/// Changes take effect at once.
struct InstrumentKnobsView: View {
    @ObservedObject var instruments: InstrumentController
    @State private var chosenPage = 0

    var body: some View {
        HStack {
            Text("Knobs")
                .font(.headline)
            Spacer()
            Button("Put Macros Back") { instruments.restoreMacros() }
                .disabled(!instruments.canRestoreMacros)
        }
        // The menu's Instrument submenu has it too.
        HStack {
            // LEARN can be turned off only on the Roto-Control.
            Toggle("Assign Knobs", isOn: instruments.assignsKnobs)
                .disabled(instruments.isLearning)
            Spacer()
            if pageCount > 1 {
                Picker("Page", selection: Binding(get: { page }, set: { chosenPage = $0 })) {
                    ForEach(0..<pageCount, id: \.self) { Text("\($0 + 1)").tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
        }
        if instruments.isAssigning {
            Text(instruments.isLearning
                ? "Turn a knob on the Roto-Control, then move the control for it in the instrument’s window. Repeat for other knobs. Press LEARN to finish."
                : "With the Roto-Control in PLUGIN mode, turn a knob, then move the control for it in the instrument’s window. Repeat for other knobs.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        rows
        if hasMissing {
            Text("\(instruments.name) doesn’t have the controls marked “not found”. Those knobs do nothing. Choose another control for them or clear them.")
                .font(.callout)
                .foregroundStyle(Color.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The pages in use and, once those are full, an empty one to choose controls for.
    private var pageCount: Int { instruments.layout.pageCount(isAssigning: true) }

    /// The page that shows: the last one if the chosen one has gone.
    private var page: Int { min(chosenPage, pageCount - 1) }

    private var hasMissing: Bool {
        instruments.layout.contents.contains { if case .missing = $0 { return true } else { return false } }
    }

    private var rows: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text("Knob")
                Text("Control")
                Text("Name")
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            // By the knob's own number, so that another page's rows start fresh.
            ForEach(page * KnobLayout.pageSize..<(page + 1) * KnobLayout.pageSize, id: \.self) { knob in
                KnobRow(instruments: instruments, knob: knob)
            }
        }
    }
}

/// One knob: its number on its page, its control, its name, and a button to clear it.
private struct KnobRow: View {
    @ObservedObject var instruments: InstrumentController
    let knob: Int
    @State private var isChoosing = false
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        GridRow {
            Text("\(number)")
                .monospacedDigit()
                .gridColumnAlignment(.trailing)
            Button { isChoosing = true } label: {
                Text(control)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: 160, alignment: .leading)
            }
            .help(control)
            .accessibilityLabel("Control for knob \(spokenNumber)")
            .accessibilityValue(control)
            .popover(isPresented: $isChoosing, arrowEdge: .trailing) {
                ControlChooser(controls: instruments.controls) { chosen in
                    isChoosing = false
                    instruments.assign(chosen, to: knob)
                }
            }
            name
                .frame(width: 130, alignment: .leading)
            Button("Clear") { instruments.clear(knob) }
                .fixedSize()
                .disabled(instruments.assignments[knob] == nil)
                .accessibilityLabel("Clear knob \(spokenNumber)")
        }
    }

    private var number: Int { knob % KnobLayout.pageSize + 1 }
    private var spokenNumber: String {
        knob < KnobLayout.pageSize ? "\(number)" : "\(number) on page \(knob / KnobLayout.pageSize + 1)"
    }

    private var control: String {
        if instruments.chosenKnob == knob { return "Learning…" }
        switch instruments.layout[knob] {
        case .empty: return "None"
        case .macro(let macro): return "Macro \(macro + 1)"
        case .control(let control): return control.name
        case .missing(let control): return "\(control.name) (not found)"
        }
    }

    /// The name the knob has: one to type for an assigned control, and a macro's own.
    @ViewBuilder
    private var name: some View {
        switch instruments.layout[knob] {
        case .control:
            TextField("Name", text: $typed, prompt: Text(instruments.label(knob) ?? ""))
                .labelsHidden()
                .accessibilityLabel("Name of knob \(spokenNumber)")
                .focused($isTyping)
                .onSubmit(rename)
                .onChange(of: isTyping) { if !$0 { rename() } }
                .onChange(of: instruments.assignments[knob]) { typed = $0?.label ?? "" }
                .onAppear { typed = instruments.assignments[knob]?.label ?? "" }
        case .macro:
            Text(instruments.label(knob) ?? control)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .empty, .missing:
            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
        }
    }

    private func rename() {
        if typed != instruments.assignments[knob]?.label ?? "" { instruments.rename(knob, to: typed) }
    }
}

/// A searchable list of the instrument's controls.
private struct ControlChooser: View {
    let controls: [PluginControl]
    let choose: (PluginControl) -> Void
    @State private var search = ""
    @State private var selected: PluginControl?
    @FocusState private var isSearching: Bool

    var body: some View {
        VStack(spacing: 8) {
            TextField("Search", text: $search, prompt: Text("Search"))
                .textFieldStyle(.roundedBorder)
                .focused($isSearching)
                .onSubmit { if let first = selected ?? (search.isEmpty ? nil : found.first) { choose(first) } }
            if found.isEmpty {
                Text("No Controls Found")
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            } else {
                List(found, id: \.self, selection: $selected) { control in
                    Text(control.name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { choose(control) }
                }
            }
        }
        .padding(12)
        .frame(width: 300, height: 340)
        .onAppear { isSearching = true }
        .onChange(of: search) { _ in selected = nil }
    }

    /// The controls whose names have every word typed.
    private var found: [PluginControl] {
        let words = search.split(separator: " ")
        return words.isEmpty ? controls : controls.filter { control in words.allSatisfy { control.name.localizedCaseInsensitiveContains($0) } }
    }
}
