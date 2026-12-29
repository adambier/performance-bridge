// The Knobs list in Settings' Instruments tab: what each of the Roto-Control's knobs controls in the hosted
// instrument, and its name.

import AppKit
import SwiftUI
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// One row for each knob of a page, all of them in view, and a choice of page once there is more than one.
/// Changes take effect at once.
struct InstrumentKnobsView: View {
    @ObservedObject var instruments: InstrumentController
    /// What the chosen instrument is called.
    let name: String
    @State private var chosenPage = 0
    @State private var isAsking = false
    /// Names this view for Undo in the Edit menu.
    @State private var id = UUID()

    var body: some View {
        HStack {
            Text("Knobs")
                .font(.headline)
            Spacer()
            // Only when it would do something: dimmed, it didn't say why (Adam, 2026-12-26).
            if instruments.canRestoreMacros {
                Button("Restore All Macros…") { isAsking = true }
            }
            if pageCount > 1 {
                Picker("Page", selection: Binding(get: { page }, set: { chosenPage = $0 })) {
                    ForEach(0..<pageCount, id: \.self) { Text("Page \($0 + 1)").tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        .alert("Restore all macros?", isPresented: $isAsking) {
            Button("Restore", role: .destructive) { instruments.restoreMacros() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(name)’s macros go back on their knobs. The controls assigned to those knobs, and any names you gave them, are removed.")
        }
        // No name box is selected as Settings opens (Adam, 2026-12-26): a key pressed by mistake would rename a
        // knob. Once the window is up, since macOS selects its first text box.
        .onAppear {
            Windows.setSettingsUndo(instruments.knobUndo, for: id)
            DispatchQueue.main.async { Windows.selectNothing("settings") }
        }
        .onDisappear { Windows.setSettingsUndo(nil, for: id) }
        // The page with the knob that Undo or Redo changed.
        .onChange(of: instruments.undoneKnob) { knob in
            guard let knob else { return }
            chosenPage = knob / KnobLayout.pageSize
            instruments.undoneKnob = nil
        }
        Text("Choose a control for a knob here, or use LEARN on the Roto-Control: in PLUGIN mode, press LEARN, turn a knob, then move a control in the window of the instrument or of one of its effects. Press LEARN again when you’re done.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        rows
        if hasMissing {
            Text("\(name) doesn’t have the controls marked “not found”. Those knobs do nothing. Choose another control for them, or click Clear or Restore Macro.")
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
        instruments.layout.contents.contains { if case .missing(let control) = $0 { return !instruments.waitsForEffect(control) } else { return false } }
    }

    private var rows: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text("Knob")
                Text("Instrument Control")
                Text("Name on Roto-Control")
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            // By the knob's own number, so that another page's rows start fresh.
            ForEach(page * KnobLayout.pageSize..<(page + 1) * KnobLayout.pageSize, id: \.self) { knob in
                KnobRow(instruments: instruments, instrument: instruments.rack.selectedID, knob: knob)
            }
        }
    }
}

/// One knob: its number on its page, its control, its name, and a button to take away what was assigned.
private struct KnobRow: View {
    @ObservedObject var instruments: InstrumentController
    /// The place in the setup of the instrument that the knob belongs to.
    let instrument: UUID?
    let knob: Int
    @State private var isChoosing = false
    /// What is in the name box while it differs from the knob's name.
    @State private var typed: String?
    @FocusState private var isTyping: Bool
    /// Whether Escape ended the typing, so that nothing typed is kept.
    @State private var isCanceled = false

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
            // Only on a knob the user has assigned. The column keeps its width.
            HStack(spacing: 0) {
                if instruments.assignments[knob] != nil {
                    Button(instruments.hasMacro(knob) ? restore : "Clear") { instruments.clear(knob) }
                        .fixedSize()
                        .accessibilityLabel(instruments.hasMacro(knob) ? "\(restore) on knob \(spokenNumber)" : "Clear knob \(spokenNumber)")
                }
            }
            .frame(width: 115, alignment: .leading)
        }
    }

    /// "Restore Macro" or, for Analog Lab V's others, "Restore Knob" or "Restore Slider".
    private var restore: String { "Restore " + instruments.title(ofMacro: knob).prefix { $0 != " " } }

    private var number: Int { knob % KnobLayout.pageSize + 1 }
    private var spokenNumber: String {
        knob < KnobLayout.pageSize ? "\(number)" : "\(number) on page \(knob / KnobLayout.pageSize + 1)"
    }

    private var control: String {
        switch instruments.layout[knob] {
        case .empty: return "None"
        case .macro(let macro): return instruments.title(ofMacro: macro)
        case .control(let control): return title(control)
        case .missing(let control): return title(control) + (instruments.waitsForEffect(control) ? " (effect not loaded)" : " (not found)")
        }
    }

    /// A control's name, after its effect's if it is one of an effect's.
    private func title(_ control: PluginControl) -> String { (instruments.effect(of: control).map { "\($0.effect.name): " } ?? "") + control.name }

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
                // Escape takes back what was typed and leaves the box, so that Undo then works on the knobs again.
                .onExitCommand {
                    isCanceled = isTyping
                    typed = nil
                    isTyping = false
                }
                .onChange(of: isTyping) { typing in
                    guard !typing else { return }
                    if isCanceled { typed = nil } else { rename() }
                    isCanceled = false
                }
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
        instruments.rename(knob, to: name, of: instrument)
    }
}

/// A searchable list of the instrument's controls. The arrow keys move through it from the search box, and Return
/// chooses. It is a lazy stack, not a SwiftUI `List`: a `List` has been observed to make macOS log "Application
/// performed a reentrant operation in its NSTableView delegate" as it opened and as a search was cleared, which macOS
/// says will become an assertion (docs/INSTRUMENT-HOST.md, section 9).
private struct ControlChooser: View {
    @State private var list: ControlSearch
    private let choose: (PluginControl) -> Void
    @FocusState private var isSearching: Bool

    init(controls: [PluginControl], choose: @escaping (PluginControl) -> Void) {
        _list = State(initialValue: ControlSearch(controls))
        self.choose = choose
    }

    var body: some View {
        VStack(spacing: 8) {
            TextField("Search", text: $list.text, prompt: Text("Search"))
                .textFieldStyle(.roundedBorder)
                .focused($isSearching)
                .onSubmit { if let chosen = list.chosen { choose(chosen) } }
            if list.found.isEmpty {
                Text("No Controls Found")
                    .foregroundStyle(.secondary)
                    .frame(maxHeight: .infinity)
            } else {
                rows
            }
        }
        .padding(12)
        .frame(width: 300, height: 340)
        .background(ArrowKeys { move(down: $0) })
        .onAppear { isSearching = true }
    }

    private var rows: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(list.found.enumerated()), id: \.offset) { row, control in
                        ControlRow(name: control.name, isSelected: row == list.selected) { choose(control) }
                    }
                }
            }
            .onAppear { if let row = list.selected { scroll.scrollTo(row) } }
            // Another search starts at its top, or at the selected row.
            .id(list.text)
            .onChange(of: list.selected) { row in if let row { scroll.scrollTo(row) } }
        }
    }

    /// Moves the selection. The insertion point stays in the search box, so VoiceOver is told which row is selected.
    private func move(down: Bool) {
        var moved = list
        moved.move(down: down)
        list = moved
        guard moved.selected != nil, let control = moved.chosen else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: control.name, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }
}

/// One control in the list. A click chooses it.
private struct ControlRow: View {
    let name: String
    let isSelected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            Text(name)
                .lineLimit(1)
                .foregroundStyle(Color(nsColor: isSelected ? .alternateSelectedControlTextColor : .labelColor))
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 5).fill(isSelected ? Color(nsColor: .selectedContentBackgroundColor) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The arrow keys choose a row from the search box, so Tab doesn't stop at each one.
        .focusable(false)
        .help(name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Takes the up and down arrow keys typed while its window is on screen, there or in the window it belongs to, which a
/// text box would otherwise use to move the insertion point. SwiftUI's own way, `onKeyPress`, needs macOS 14.
private struct ArrowKeys: NSViewRepresentable {
    /// Called with whether the key was the down arrow.
    let move: (Bool) -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.move = move }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }

    final class KeyView: NSView {
        var move: ((Bool) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.take(event) == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Whether the key was an arrow that moves the selection: not with a modifier key, and not while an input
        /// method (e.g., for Japanese) is showing its own choices. While the list is open, macOS has been observed to
        /// send keys to the Settings window, the parent of the list's own (macOS 27.2.1, 2026-12-26).
        private func take(_ event: NSEvent) -> Bool {
            let isDown = event.keyCode == 125, isUp = event.keyCode == 126
            guard isDown || isUp, let window, window.isVisible,
                  let target = event.window, target === window || target === window.parent,
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  ![window, target].contains(where: { ($0.firstResponder as? NSTextView)?.hasMarkedText() == true })
            else { return false }
            move?(isDown)
            return true
        }
    }
}
