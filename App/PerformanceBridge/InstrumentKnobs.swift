// The Knobs list in Settings' Instruments tab: what each of the Roto-Control's knobs controls in the hosted
// instrument, and its name.

import SwiftUI
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// One row for each knob, a page after another. Changes take effect at once.
struct InstrumentKnobsView: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        HStack {
            Text("Knobs")
                .font(.headline)
            Spacer()
            Button("Put Macros Back") { instruments.restoreMacros() }
                .disabled(!instruments.canRestoreMacros)
        }
        if pageCount == 1 {
            rows
        } else {
            // One page's height, so that the window stays on the screen.
            ScrollView { rows.padding(.trailing, 12) }
                .frame(height: 290)
        }
        if hasMissing {
            Text("\(instruments.name) doesn’t have the controls marked “not found”. Those knobs do nothing. Choose another control for them or clear them.")
                .font(.callout)
                .foregroundStyle(Color.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The pages in use and, once those are full, an empty one to choose controls for.
    private var pageCount: Int { instruments.layout.pageCount(isAssigning: true) }

    private var hasMissing: Bool {
        instruments.layout.contents.contains { if case .missing = $0 { return true } else { return false } }
    }

    private var rows: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Knob")
                Text("Control")
                Text("Name")
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            ForEach(0..<pageCount, id: \.self) { page in
                if pageCount > 1 {
                    Text("Page \(page + 1)")
                        .font(.callout.weight(.semibold))
                        .gridCellColumns(4)
                }
                ForEach(0..<KnobLayout.pageSize, id: \.self) { knob in
                    KnobRow(instruments: instruments, knob: page * KnobLayout.pageSize + knob)
                }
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
                    .frame(width: 170, alignment: .leading)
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
                .disabled(instruments.assignments[knob] == nil)
                .accessibilityLabel("Clear knob \(spokenNumber)")
        }
    }

    private var number: Int { knob % KnobLayout.pageSize + 1 }
    private var spokenNumber: String {
        knob < KnobLayout.pageSize ? "\(number)" : "\(number) on page \(knob / KnobLayout.pageSize + 1)"
    }

    private var control: String {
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
