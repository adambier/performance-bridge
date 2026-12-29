// The hosted instruments in the menu-bar icon's menu and in the menu bar at the top of the screen.

import SwiftUI
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// The menu's status lines, one for each instrument.
struct InstrumentStatusLines: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        ForEach(instruments.items) { Text("\($0.name): \($0.state)") }
    }
}

/// The Window menu's items for the instruments' windows, titled with their names and there whether a window is open or
/// not. Apple's HIG (The menu bar) has windows in the Window menu, not in View (Adam, 2026-12-26).
struct InstrumentWindowItems: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        ForEach(instruments.items) { item in
            Button(item.name) { instruments.showWindow(item.id) }
                .disabled(item.status.phase != .loaded)
        }
    }
}

/// Adding and replacing instruments, silencing them, and activating or deactivating them: in the menu-bar icon's menu and in the
/// menu bar's Instrument menu. Activate and Deactivate are Bitwig Studio's words for what stops running and keeps its place and
/// settings (Adam, 2026-12-26). They say "Instrument", since "Deactivate Pigments" could be read as giving up its license.
struct InstrumentActions: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        // The makers are a second level of submenus, which Apple's HIG (Menus) advises against. Adam
        // chose it (2026-12-23): opening Settings to change instruments while playing is slower.
        Menu("Add Instrument") {
            InstrumentChoices(instruments: instruments) { instruments.add($0) }
        }
        .disabled(!instruments.rack.hasRoom)
        if let chosen = instruments.selected {
            Menu("Replace \(chosen.name)") {
                InstrumentChoices(instruments: instruments, chosen: chosen.setup.instrument) { instruments.replaceChosen(with: $0) }
            }
        }
        Divider()
        Button("Stop All Notes") { instruments.stopNotes() }
            .disabled(!instruments.items.contains { $0.status.phase == .loaded })
        // One that stopped by itself or didn't load is brought back by its Reload item, and can be deactivated. With none active,
        // PLUGIN mode goes to a DAW.
        Button((instruments.isWanted ? "Deactivate " : "Activate ") + (instruments.items.count > 1 ? "All Instruments" : "Instrument")) { instruments.toggleAll() }
            .disabled(instruments.items.isEmpty)
    }
}

/// Reload, for each instrument that stopped by itself, doesn't respond, or didn't load (Adam, 2026-12-26).
struct InstrumentReloadItems: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        let stopped = instruments.items.filter { $0.setup.isActive && $0.needsReload }
        if stopped.isEmpty {
            Button("Reload Instrument") {}
                .disabled(true)
        }
        ForEach(stopped) { item in
            Button("Reload \(item.name)") { instruments.load(item.id) }
        }
    }
}

/// The menu's items for the instruments, after the status lines. They keep their places, and Deactivate is last, so that a slip
/// while playing doesn't silence the instruments.
struct InstrumentMenuItems: View {
    @ObservedObject var instruments: InstrumentController

    var body: some View {
        ForEach(instruments.items) { item in
            // An instrument that needs reloading can't be shown, so Reload takes that place, under the status line that says why.
            if item.setup.isActive, item.needsReload {
                Button("Reload \(item.name)") { instruments.load(item.id) }
            } else {
                Button("Show \(item.name)") { instruments.showWindow(item.id) }
                    .disabled(item.status.phase != .loaded)
            }
        }
        InstrumentActions(instruments: instruments)
        Divider()
    }
}

/// What a menu of instruments holds: the ones chosen last, and all of them in a submenu for each maker, with a check mark at
/// the one that is there now, if any.
struct InstrumentChoices: View {
    @ObservedObject var instruments: InstrumentController
    var chosen: InstrumentID?
    let choose: (InstrumentID) -> Void

    var body: some View {
        if !recents.isEmpty {
            Section("Recent") {
                ForEach(recents, id: \.self) { PluginChoice(plugin: $0, chosen: chosen, choose: choose) }
            }
        }
        Section("All Instruments") {
            MakerMenus(plugins: instruments.installed ?? [], chosen: chosen, choose: choose)
        }
    }

    /// The recent ones that are still installed.
    private var recents: [InstrumentID] { instruments.recents.filter { instruments.installed?.contains($0) != false } }
}

/// Plugins in a submenu for each maker.
struct MakerMenus: View {
    let plugins: [InstrumentID]
    var chosen: InstrumentID?
    let choose: (InstrumentID) -> Void

    var body: some View {
        ForEach(makers, id: \.self) { maker in
            Menu(maker) {
                ForEach(plugins.filter { $0.maker == maker }, id: \.self) { PluginChoice(plugin: $0, chosen: chosen, choose: choose) }
            }
        }
    }

    private var makers: [String] {
        var seen = Set<String>()
        return plugins.map(\.maker).filter { seen.insert($0).inserted }
    }
}

/// One plugin in a menu: with a check mark where one of them is chosen already.
private struct PluginChoice: View {
    let plugin: InstrumentID
    let chosen: InstrumentID?
    let choose: (InstrumentID) -> Void

    var body: some View {
        if let chosen {
            Toggle(plugin.name, isOn: Binding(get: { plugin == chosen }, set: { _ in choose(plugin) }))
        } else {
            Button(plugin.name) { choose(plugin) }
        }
    }
}
