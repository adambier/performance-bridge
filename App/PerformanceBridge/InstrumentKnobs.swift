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
    @State private var isAsking = false

    var body: some View {
        HStack {
            Text("Knobs")
                .font(.headline)
            Spacer()
            if pageCount > 1 {
                Picker("Page", selection: Binding(get: { page }, set: { chosenPage = $0 })) {
                    ForEach(0..<pageCount, id: \.self) { Text("\($0 + 1)").tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Button("Reset Knobs to Macros…") { isAsking = true }
                .disabled(!instruments.canRestoreMacros)
                .alert("Reset knobs to macros?", isPresented: $isAsking) {
                    Button("Reset", role: .destructive) { instruments.restoreMacros() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("\(instruments.name)’s macros go back on their knobs. The controls assigned to those knobs, and any names you gave them, are removed.")
                }
        }
        // No name box is selected as Settings opens (Adam, 2026-12-26): a key pressed by mistake would rename a
        // knob. Once the window is up, since macOS selects its first text box.
        .onAppear { DispatchQueue.main.async { Windows.selectNothing("settings") } }
        Text("To assign knobs, put the Roto-Control in PLUGIN mode and press LEARN. Turn a knob, then move a control in the instrument’s window to assign that control to the knob. Repeat for other knobs, then press LEARN again. You can also choose controls here.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        rows
        if hasMissing {
            Text("\(instruments.name) doesn’t have the controls marked “not found”. Those knobs do nothing. Choose another control for them or clear them.")
                .font(.callout)
                .foregroundStyle(Color.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The pages in use and, once those are full, an empty one to choose controls for.
    private var pageCount: Int { instruments.layout.pageCountWithRoom }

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
    /// What is in the name box while it differs from the knob's name.
    @State private var typed: String?
    @FocusState private var isTyping: Bool

    var body: some View {
        GridRow {
            Text("\(number)")
                .monospacedDigit()
                .gridColumnAlignment(.trailing)
            Button { isChoosing = true } label: {
                HStack(spacing: 4) {
                    Text(control)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    // As on the Instrument menu: a list opens (Adam, 2026-12-26).
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
                .frame(width: 160)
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
            // The name the knob has now, also one the user didn't type, so that the box doesn't look empty
            // (Adam, 2026-12-26). Left as it is, that name goes on following the plugin's.
            TextField("Name", text: Binding(get: { typed ?? shown }, set: { typed = $0 == shown ? nil : $0 }))
                .labelsHidden()
                .accessibilityLabel("Name of knob \(spokenNumber)")
                .focused($isTyping)
                .onSubmit(rename)
                .onChange(of: isTyping) { if !$0 { rename() } }
                .onChange(of: instruments.assignments[knob]) { _ in typed = nil }
        case .macro:
            Text(instruments.label(knob) ?? control)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .empty, .missing:
            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
        }
    }

    /// The name the knob has: the one the user typed, or else the plugin's.
    private var shown: String { instruments.label(knob) ?? "" }

    /// Gives the knob the name typed, or the plugin's again if the box was emptied.
    private func rename() {
        guard let name = typed else { return }
        typed = nil
        instruments.rename(knob, to: name)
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
                .onSubmit {
                    // A row that the search has since left out doesn't count as selected.
                    let row = selected.flatMap { found.contains($0) ? $0 : nil }
                    if let chosen = row ?? (search.isEmpty ? nil : found.first) { choose(chosen) }
                }
            if found.isEmpty {
                Text("No Controls Found")
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            } else {
                List(found, id: \.self, selection: $selected) { control in
                    Text(control.name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        // Once the list has dealt with the click: choosing closes the list.
                        .onTapGesture { DispatchQueue.main.async { choose(control) } }
                }
            }
        }
        .padding(12)
        .frame(width: 300, height: 340)
        .onAppear { isSearching = true }
    }

    /// The controls whose names have every word typed.
    private var found: [PluginControl] {
        let words = search.split(separator: " ")
        return words.isEmpty ? controls : controls.filter { control in words.allSatisfy { control.name.localizedCaseInsensitiveContains($0) } }
    }
}
