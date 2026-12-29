// Settings' Instruments tab: the list of instruments, the chosen one's settings, and what all of them share.

import Combine
import SwiftUI
#if canImport(BridgeEngine)
import BridgeEngine
#endif
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// The list on the left with Add and Remove under it, as in Mail's Accounts settings, the chosen instrument's settings beside
/// it, and the tempo and the buffer size of all below. Each setting takes effect at once.
struct InstrumentsView: View {
    /// The parts of an instrument's settings, one at a time, so that the window fits a small screen.
    private enum Part: String, CaseIterable {
        case instrument = "Instrument", effects = "Effects", knobs = "Knobs", inputs = "MIDI Inputs"
    }

    @ObservedObject var instruments: InstrumentController
    @State private var part = Part.instrument
    @State private var devices: [AudioOutputDevice] = []
    @State private var systemDefault: AudioOutputDevice?
    @State private var keyboards: [KeyboardID] = []
    @State private var chosenEffect: UUID?
    @State private var isRemoving = false
    @State private var isRemovingEffect = false

    /// Devices are looked for again while the tab shows.
    private let refresh = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                list
                    .frame(width: 180)
                VStack(alignment: .leading, spacing: 12) {
                    if let item = instruments.selected {
                        Picker("Settings of \(item.name)", selection: $part) {
                            ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        box { settings(item) }
                    } else {
                        box { note("To add an instrument, click the Add button (+) under the list.") }
                    }
                    ForEach([instruments.fileProblem, instruments.soundProblem, instruments.knobFileProblem].compactMap { $0 }, id: \.self) { note($0, isProblem: true) }
                }
            }
            box { shared }
        }
        .padding(20)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: look)
        .onReceive(refresh) { _ in look() }
        .task { await instruments.findInstalled() }
        // Almost all of it changes what shows; the window follows its height.
        .onReceive(instruments.objectWillChange.debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)) { fit() }
        .onChange(of: part) { _ in fit() }
        .onChange(of: shownKeyboards) { _ in fit() }
    }

    private func fit() { DispatchQueue.main.async { Windows.fitToContent("settings") } }

    private func look() {
        let found = AudioOutputDevice.all(), standard = AudioOutputDevice.systemDefault()
        let sources = KeyboardID.offered(ownPortName: BridgeSettings.defaultRotoHostPortName)
        if found != devices { devices = found }
        if standard != systemDefault { systemDefault = standard }
        if sources != keyboards { keyboards = sources }
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) { content() }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: The list

    private var list: some View {
        PluginList(
            items: instruments.items.map { PluginRow(id: $0.id, name: $0.name, state: $0.state, isDimmed: !$0.setup.isActive, isFault: $0.needsAttention) },
            selection: Binding(get: { instruments.rack.selectedID }, set: { if let id = $0 { instruments.select(id) } }),
            kind: "Instrument", height: 190, hasRoom: instruments.rack.hasRoom,
            move: { instruments.move(from: $0, to: $1) },
            remove: { isRemoving = true }) {
                InstrumentChoices(instruments: instruments) { instruments.add($0) }
            }
            .alert("Remove \(instruments.selected?.name ?? "the instrument")?", isPresented: $isRemoving, presenting: instruments.selected) { item in
                Button("Remove", role: .destructive) { instruments.remove(item.id) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text("It stops playing. Its sound is kept for the next time you add it." + (item.setup.effects.isEmpty ? "" : " Its effects and their settings are removed."))
            }
    }

    // MARK: The chosen instrument

    @ViewBuilder
    private func settings(_ item: HostedInstrument) -> some View {
        switch part {
        case .instrument: instrument(item)
        case .effects: effects(item)
        case .knobs:
            if item.status.phase == .loaded {
                InstrumentKnobsView(instruments: instruments, name: item.name)
                    // Another instrument's page and what is typed don't carry over.
                    .id(item.id)
            } else {
                note("The knobs show here while \(item.name) is active.")
            }
        case .inputs: inputs(item)
        }
    }

    @ViewBuilder
    private func instrument(_ item: HostedInstrument) -> some View {
        grid {
            row("Instrument") {
                HStack {
                    Menu(item.setup.instrument?.name ?? "None") {
                        InstrumentChoices(instruments: instruments, chosen: item.setup.instrument) { instruments.replaceChosen(with: $0) }
                    }
                    .accessibilityLabel("Instrument")
                    .accessibilityValue(item.name)
                    if item.canLoad {
                        Button(item.needsReload ? "Reload" : item.isWaiting ? "Try Again" : "Activate") { instruments.load(item.id) }
                            .fixedSize()
                    } else {
                        Button("Show Window") { instruments.showWindow(item.id) }
                            .disabled(item.status.phase != .loaded)
                            .fixedSize()
                    }
                    if item.setup.isActive {
                        // Apart from the others, so that a slip while playing doesn't silence the instrument.
                        Spacer(minLength: 24)
                        Button("Deactivate") { instruments.unload(item.id) }
                            .fixedSize()
                    }
                }
                // As wide as the box allows: left to itself, the grid gives this column half its width, which cuts the buttons off.
                .frame(width: 380, alignment: .leading)
            }
            row("Output device") {
                Picker("Output device", selection: device(item)) {
                    Text("System output" + (systemDefault.map { " (\($0.name))" } ?? "")).tag(String?.none)
                    if let uid = item.setup.outputUID, !devices.contains(where: { $0.uid == uid }) {
                        Text("\(item.setup.outputName ?? "Device") (not connected)").tag(String?.some(uid))
                    }
                    ForEach(devices, id: \.uid) { Text($0.name).tag(String?.some($0.uid)) }
                }
            }
            row("Output channels") {
                Picker("Output channels", selection: Binding(get: { item.setup.firstOutput }, set: { pair in instruments.change(item.id) { $0.firstOutput = pair } })) {
                    ForEach(pairs(item), id: \.self) { Text("\($0)–\($0 + 1)").tag($0) }
                }
                .fixedSize()
            }
            row("MIDI clock") {
                Picker("MIDI clock", selection: Binding(get: { item.setup.clockUse }, set: { use in instruments.change(item.id) { $0.clockUse = use } })) {
                    Text("Tempo and Start/Stop").tag(ClockUse.tempoAndTransport)
                    Text("Tempo Only").tag(ClockUse.tempo)
                    Text("Off").tag(ClockUse.none)
                }
                .fixedSize()
                // It does nothing while the tempo of all instruments is set by hand.
                .disabled(instruments.rack.tempo.clockSource == nil)
                .help("What \(item.name) and its effects take from the MIDI clock chosen under All Instruments")
            }
            row("Audio") {
                Button("Restart Audio") { instruments.restartAudio(item.id) }
                    .disabled(item.status.phase != .loaded)
            }
        }
        if let state = state(item) { note(state.text, isProblem: state.isProblem) }
        if item.canLoadWithoutSound {
            // In step with the button beside the instrument.
            let verb = item.needsReload ? "Reload" : item.isWaiting ? "Try" : "Activate"
            note("If \(item.name) doesn’t load with its saved sound, \(verb.lowercased()) it without that sound. The saved sound is then set aside.")
            Button("\(verb) Without Saved Sound") { instruments.loadWithoutSound(item.id) }
        }
    }

    private func chosenDevice(_ item: HostedInstrument) -> AudioOutputDevice? {
        guard let uid = item.setup.outputUID else { return systemDefault }
        return devices.first { $0.uid == uid }
    }

    private func device(_ item: HostedInstrument) -> Binding<String?> {
        Binding(get: { item.setup.outputUID }, set: { uid in
            let device = uid == nil ? systemDefault : devices.first { $0.uid == uid }
            instruments.change(item.id) {
                $0.outputUID = uid
                $0.outputName = uid == nil ? nil : device?.name
                if let device, !device.pairs.contains($0.firstOutput) { $0.firstOutput = 1 }
            }
        })
    }

    /// The device's pairs of outputs, and the chosen one even while the device is away.
    private func pairs(_ item: HostedInstrument) -> [Int] {
        Set((chosenDevice(item)?.pairs ?? []) + [item.setup.firstOutput]).sorted()
    }

    /// What the instrument is doing, where it isn't simply playing.
    private func state(_ item: HostedInstrument) -> (text: String, isProblem: Bool)? {
        let name = item.name
        if item.isWaiting {
            return ("Performance Bridge quit while instruments were loading, so \(name) hasn’t been loaded again. To load it, click Try Again. To leave it off, click Deactivate.", true)
        }
        switch item.status.phase {
        case .none: return nil
        case .loading: return ("Activating \(name)…", false)
        case .loaded: return item.status.audioProblem.map { ($0, true) } ?? (item.hasEffectFault ? ("An effect has a problem. Click Effects to see it.", true) : nil)
        case .notResponding: return ("\(name) isn’t responding. Wait, or click Reload to bring it back as it was last saved.", true)
        case .ended: return ("\(name) quit unexpectedly. To bring it back as it was last saved, click Reload.", true)
        case .failed(let reason): return (reason, true)
        }
    }

    // MARK: Effects

    private func effectStatus(_ effect: EffectSetup, _ item: HostedInstrument) -> InstrumentStatus.Phase {
        item.status.effects.first { $0.id == effect.id }?.phase ?? .none
    }

    @ViewBuilder
    private func effects(_ item: HostedInstrument) -> some View {
        let chosen = item.setup.effects.first { $0.id == chosenEffect }
        note("The sound goes through the effects from top to bottom. Drag to reorder.")
        PluginList(
            items: item.setup.effects.map { effect in
                let phase = effectStatus(effect, item)
                return PluginRow(id: effect.id, name: effect.effect.name, state: effectState(phase, isOn: effect.isOn), isDimmed: !effect.isOn, isFault: phase.isFault)
            },
            selection: $chosenEffect, kind: "Effect", height: 130, hasRoom: item.setup.effects.count < InstrumentSetup.maximumEffects,
            move: { places, place in instruments.change(item.id) { $0.effects.move(fromOffsets: places, toOffset: place) } },
            remove: { isRemovingEffect = true }) {
                MakerMenus(plugins: instruments.installedEffects ?? []) { effect in
                    instruments.addEffect(effect, to: item.id)
                    chosenEffect = instruments.rack[item.id]?.effects.last?.id
                }
            }
            .alert("Remove \(chosen?.effect.name ?? "the effect")?", isPresented: $isRemovingEffect, presenting: chosen) { effect in
                Button("Remove", role: .destructive) { instruments.change(item.id) { $0.effects.removeAll { $0.id == effect.id } } }
                Button("Cancel", role: .cancel) {}
            } message: { effect in
                Text(item.setup.effectKnobs.all.contains { $0.control.effect == effect.id } ? "Its settings are removed too, and its controls are taken off the knobs." : "Its settings are removed too.")
            }
        if let chosen {
            let phase = effectStatus(chosen, item)
            HStack {
                Toggle("\(chosen.effect.name) is on", isOn: Binding(get: { chosen.isOn }, set: { on in
                    instruments.change(item.id) { setup in
                        if let place = setup.effects.firstIndex(where: { $0.id == chosen.id }) { setup.effects[place].isOn = on }
                    }
                }))
                Spacer()
                if phase.isFault {
                    Button("Reload") { instruments.reloadEffect(chosen.id, of: item.id) }
                } else {
                    Button("Show Window") { instruments.showEffectWindow(chosen.id, of: item.id) }
                        .disabled(phase != .loaded)
                }
            }
            switch phase {
            case .failed(let reason): note(reason + " \(item.name) plays without it.", isProblem: true)
            case .ended: note("\(chosen.effect.name) quit unexpectedly. \(item.name) plays without it. To bring it back as it was last saved, click Reload.", isProblem: true)
            case .notResponding: note("\(chosen.effect.name) isn’t responding. Wait, or click Reload to bring it back as it was last saved.", isProblem: true)
            case .none, .loading, .loaded: EmptyView()
            }
        }
    }

    private func effectState(_ phase: InstrumentStatus.Phase, isOn: Bool) -> String {
        switch phase {
        case .none, .loaded: return isOn ? "On" : "Off"
        case .loading: return "Loading"
        case .notResponding: return "Not Responding"
        case .ended: return "Quit Unexpectedly"
        case .failed: return "Couldn’t Load"
        }
    }

    // MARK: MIDI inputs

    /// The MIDI inputs that can be chosen: not the hardware controller the app is using.
    private var shownKeyboards: [KeyboardID] { keyboards.filter { !instruments.controllerSourceIDs.contains($0.uniqueID) } }

    @ViewBuilder
    private func inputs(_ item: HostedInstrument) -> some View {
        if shownKeyboards.isEmpty {
            note("No MIDI input is connected.")
        } else {
            note("Choose what plays \(item.name). One input can play several instruments.")
            // In two columns, so that the window stays on a small screen.
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)], alignment: .leading, spacing: 6) {
                ForEach(shownKeyboards, id: \.uniqueID) { keyboard in
                    Toggle(keyboard.name, isOn: Binding(
                        get: { !item.setup.excludes(keyboard) },
                        set: { plays in instruments.change(item.id) { $0.setPlays(plays, keyboard) } }))
                }
            }
        }
    }

    // MARK: What all instruments share

    @ViewBuilder
    private var shared: some View {
        Text("All Instruments")
            .font(.headline)
        grid {
            row("Tempo") {
                HStack {
                    TextField("Tempo", value: Binding(
                        get: { instruments.rack.tempo.beatsPerMinute },
                        set: { tempo in instruments.changeTempo { $0.beatsPerMinute = TempoSettings.held(tempo) } }),
                              format: .number.precision(.fractionLength(0...2)))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 70)
                    Text("BPM")
                }
            }
            row("MIDI clock") {
                Picker("MIDI clock", selection: clockSource) {
                    Text("None").tag(KeyboardID?.none)
                    if let source = instruments.rack.tempo.clockSource, !shownKeyboards.contains(source) {
                        Text("\(source.name) (not connected)").tag(KeyboardID?.some(source))
                    }
                    ForEach(shownKeyboards, id: \.self) { Text($0.name).tag(KeyboardID?.some($0)) }
                }
                .fixedSize()
            }
            row("Buffer size") {
                Picker("Buffer size", selection: Binding(get: { instruments.rack.bufferSize }, set: { instruments.setBufferSize($0) })) {
                    ForEach(bufferSizes, id: \.self) { Text("\($0) samples").tag($0) }
                }
                .fixedSize()
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                Toggle("Open the window of an instrument or effect when you choose it", isOn: instruments.opensWindowOnChoice)
                    .fixedSize()
            }
        }
        if let clock { note(clock) }
        if instruments.owner == .program {
            note("While no instrument is active, the Roto-Control’s PLUGIN mode goes to the DAW, if one is connected (see the Connections tab).")
        }
    }

    private var clockSource: Binding<KeyboardID?> {
        Binding(get: { instruments.rack.tempo.clockSource }, set: { source in instruments.changeTempo { $0.clockSource = source } })
    }

    /// What the clock is doing.
    private var clock: String? {
        let name = instruments.rack.tempo.clockSource?.name ?? "the MIDI clock"
        func text(_ tempo: Double) -> String { tempo.formatted(.number.precision(.fractionLength(0...2))) }
        switch instruments.clock {
        case .off: return nil
        case .silent(let tempo): return "No clock is coming from \(name). The tempo stays at \(text(tempo)) BPM."
        case .listening: return "A clock is coming from \(name)."
        case .following(let tempo, let isStarted): return "\(name) sets the tempo: \(text(tempo)) BPM, \(isStarted ? "playing" : "stopped")."
        }
    }

    /// The sizes that every device in use takes, and the chosen one.
    private var bufferSizes: [Int] {
        let used = instruments.items.compactMap(chosenDevice)
        let sizes = InstrumentSetup.bufferSizes.filter { size in used.allSatisfy { $0.bufferRange.contains(size) } }
        return Set(sizes + [instruments.rack.bufferSize]).sorted()
    }

    // MARK: Pieces

    private func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) { content() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        GridRow {
            Text(title)
                .frame(width: 120, alignment: .trailing)
            content()
                .labelsHidden()
        }
    }

    private func note(_ text: String, isProblem: Bool = false) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(isProblem ? Color.red : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One row of a `PluginList`.
private struct PluginRow: Identifiable {
    let id: UUID
    let name: String
    let state: String
    let isDimmed: Bool
    let isFault: Bool
}

/// A list of plugins in an order the user can change by dragging, with Add and Remove under it.
private struct PluginList<Choices: View>: View {
    let items: [PluginRow]
    @Binding var selection: UUID?
    /// "Instrument" or "Effect", for what the buttons are called.
    let kind: String
    let height: CGFloat
    let hasRoom: Bool
    let move: (IndexSet, Int) -> Void
    let remove: () -> Void
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        VStack(spacing: 0) {
            List(selection: $selection) {
                ForEach(items) { item in
                    HStack(spacing: 4) {
                        Text(item.name)
                            .foregroundStyle(item.isDimmed ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if item.isFault {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .accessibilityHidden(true)
                        }
                    }
                    .help("\(item.name): \(item.state)")
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(item.state)
                    .tag(item.id)
                    // As in the Channel Layout tab's list.
                    .listRowSeparator(.hidden)
                }
                .onMove(perform: move)
            }
            .frame(height: height)
            Divider()
            HStack(spacing: 8) {
                Menu(content: choices) { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(!hasRoom)
                    .help("Add \(kind)")
                    .accessibilityLabel("Add \(kind)")
                Button(action: remove) {
                    Image(systemName: "minus")
                        .frame(width: 16, height: 16)
                        .foregroundStyle(Color(nsColor: items.contains { $0.id == selection } ? .controlTextColor : .disabledControlTextColor))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!items.contains { $0.id == selection })
                .help("Remove \(kind)")
                .accessibilityLabel("Remove \(kind)")
                Spacer()
            }
            .padding(6)
        }
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
    }
}
