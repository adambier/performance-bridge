// sbdev auhost: what an instrument's Audio Unit tells a host about its parameters.
//
// A probe for docs/PLUGIN-MODE-PLAN.md, section 10: it loads an Audio Unit with no audio running,
// prints its parameters as a host sees them, and, with --window, shows the plugin's own window
// and prints each parameter whose name or value changes, so that a preset change shows whether
// the names follow the preset. With --state, it also saves the state the Audio Unit gives its
// host (fullState) after each change, to see whether that state names the loaded preset.
//
// Written on Linux, where it compiles out; first compiled and run on macOS on 2026-11-30, with
// Pigments 7.0.1. --state was added that day and had not yet been compiled when written.

import Foundation

let auHostUsage = """
    Usage: sbdev auhost [NAME] [options]

      With no NAME, lists the instrument Audio Units installed. With a NAME (part of a name is
      enough, e.g. Pigments), loads that one and prints the first parameters a host is given.

      --all            every parameter, not the first 40
      --window         shows the plugin's window; then prints each parameter whose name or value
                       text changes, and the preset's name, until Control-C
      --count N        how many parameters to print and watch (default 40)
      --state DIR      with --window: saves the state the Audio Unit gives its host in DIR
                       (state-1.plist, state-2.plist, ...), once on loading and again 1 s after
                       each burst of changes, and prints the state's top-level keys
    """

#if canImport(AVFoundation) && canImport(AppKit) && canImport(CoreAudioKit)
import AppKit
import AVFoundation
import CoreAudioKit

private struct AUHostParameter: Equatable {
    var name: String
    var text: String
}

private func auHostRead(_ unit: AUAudioUnit, count: Int?) -> [(address: AUParameterAddress, identifier: String, parameter: AUHostParameter)] {
    let all = unit.parameterTree?.allParameters ?? []
    let shown = count.map { Array(all.prefix($0)) } ?? all
    return shown.map { parameter in
        (parameter.address, parameter.identifier,
         AUHostParameter(name: parameter.displayName, text: parameter.string(fromValue: nil)))
    }
}

private func auHostStamp(_ started: Date) -> String {
    String(format: "%9.3f", Date().timeIntervalSince(started))
}

/// Saves the Audio Unit's state as an XML property list and prints its top-level keys, with the
/// value of each key that holds a string or a number and the size of each that holds data.
private func auHostSaveState(_ unit: AUAudioUnit, in directory: URL, number: Int, started: Date) {
    guard let state = unit.fullState else {
        print("\(auHostStamp(started))  state \(number): the Audio Unit gave none")
        return
    }
    let file = directory.appendingPathComponent("state-\(number).plist")
    do {
        let data = try PropertyListSerialization.data(fromPropertyList: state, format: .xml, options: 0)
        try data.write(to: file)
    } catch {
        print("\(auHostStamp(started))  state \(number): could not save it (\(error.localizedDescription))")
    }
    let keys = state.keys.sorted().map { key -> String in
        switch state[key] {
        case let text as String: return "\(key) = \"\(text)\""
        case let bytes as Data: return "\(key) = <\(bytes.count) bytes>"
        case let number as NSNumber: return "\(key) = \(number)"
        case let inner as [String: Any]: return "\(key) = {\(inner.count) keys}"
        default: return key
        }
    }
    print("\(auHostStamp(started))  state \(number) (\(file.lastPathComponent)): " + keys.joined(separator: "; "))
}

func auHost(_ arguments: ArraySlice<String>) -> Never {
    var rest = arguments
    var words: [String] = []
    var count: Int? = 40
    var window = false
    var stateDirectory: URL?
    while let argument = rest.popFirst() {
        switch argument {
        case "--all": count = nil
        case "--window": window = true
        case "--count":
            guard let text = rest.popFirst(), let number = Int(text), number > 0 else { fail("--count needs a number.\n\n\(auHostUsage)") }
            count = number
        case "--state":
            guard let path = rest.popFirst() else { fail("--state needs a folder.\n\n\(auHostUsage)") }
            stateDirectory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        case "-h", "--help": print(auHostUsage); exit(0)
        default: words.append(argument)
        }
    }
    if let directory = stateDirectory {
        guard window else { fail("--state works only with --window.\n\n\(auHostUsage)") }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            fail("Could not make the folder \(directory.path): \(error.localizedDescription)")
        }
    }
    let anyInstrument = AudioComponentDescription(
        componentType: kAudioUnitType_MusicDevice, componentSubType: 0, componentManufacturer: 0,
        componentFlags: 0, componentFlagsMask: 0)
    let components = AVAudioUnitComponentManager.shared().components(matching: anyInstrument)
    guard let wanted = words.first else {
        for component in components.sorted(by: { ($0.manufacturerName, $0.name) < ($1.manufacturerName, $1.name) }) {
            print("\(component.manufacturerName): \(component.name)  (version \(component.versionString))")
        }
        print("\(components.count) instrument Audio Units.")
        exit(0)
    }
    let name = words.joined(separator: " ")
    let matches = components.filter { $0.name.localizedCaseInsensitiveContains(name) }
    guard let component = matches.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) ?? (matches.count == 1 ? matches.first : nil) else {
        if matches.isEmpty { fail("No instrument Audio Unit's name contains \"\(wanted)\". `sbdev auhost` lists them.") }
        fail("More than one matches: " + matches.map(\.name).joined(separator: ", "))
    }
    print("Loading \(component.manufacturerName) \(component.name), version \(component.versionString) …")

    let application = NSApplication.shared
    application.setActivationPolicy(window ? .regular : .accessory)
    var loaded: AVAudioUnit?
    var shownWindow: NSWindow?
    var last: [AUParameterAddress: AUHostParameter] = [:]
    var lastPreset: String?
    var lastChange: Date?
    var stateNumber = 0
    let started = Date()

    /// Prints what changed since the last call; returns whether anything did.
    @discardableResult
    func report(_ unit: AUAudioUnit, first: Bool) -> Bool {
        var changed = false
        let preset = unit.currentPreset?.name ?? "(none)"
        if preset != lastPreset {
            print("\(auHostStamp(started))  preset, as the host is told: \(preset)")
            if lastPreset != nil { changed = true }
            lastPreset = preset
        }
        for (address, identifier, parameter) in auHostRead(unit, count: count) {
            if first {
                print("  \(address)  \(parameter.name)  = \(parameter.text)   [\(identifier)]")
            } else if let before = last[address], before != parameter {
                let what = before.name != parameter.name ? "name \"\(before.name)\" -> \"\(parameter.name)\"" : "\"\(parameter.name)\""
                print("\(auHostStamp(started))  \(what)  = \(parameter.text)")
                changed = true
            }
            last[address] = parameter
        }
        return changed
    }

    func saveState(_ unit: AUAudioUnit) {
        guard let directory = stateDirectory else { return }
        stateNumber += 1
        auHostSaveState(unit, in: directory, number: stateNumber, started: started)
    }

    /// One look every 0.5 s: report changes, and save the state once changes have stopped for 1 s.
    func tick(_ unit: AUAudioUnit) {
        if report(unit, first: false) { lastChange = Date() }
        if let changed = lastChange, Date().timeIntervalSince(changed) >= 1.0 {
            lastChange = nil
            saveState(unit)
        }
    }

    AVAudioUnit.instantiate(with: component.audioComponentDescription, options: []) { unit, error in
        DispatchQueue.main.async {
            guard let unit = unit else {
                fail("Could not load it: \(error?.localizedDescription ?? "no error given").")
            }
            loaded = unit
            let audioUnit = unit.auAudioUnit
            let total = audioUnit.parameterTree?.allParameters.count ?? 0
            print("\(total) parameters; factory presets the host is told of: \(audioUnit.factoryPresets?.count ?? 0).")
            report(audioUnit, first: true)
            guard window else { exit(0) }
            audioUnit.requestViewController { controller in
                DispatchQueue.main.async {
                    guard let controller = controller else { fail("The Audio Unit gave no window.") }
                    let made = NSWindow(contentViewController: controller)
                    made.title = component.name
                    made.makeKeyAndOrderFront(nil)
                    application.activate(ignoringOtherApps: true)
                    shownWindow = made
                    saveState(audioUnit)
                    print("Watching. Change presets and controls in the window; Control-C to stop.")
                    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in tick(audioUnit) }
                }
            }
        }
    }
    application.run()
    _ = (loaded, shownWindow)
    exit(0)
}
#else
func auHost(_ arguments: ArraySlice<String>) -> Never {
    if arguments.contains("-h") || arguments.contains("--help") { print(auHostUsage); exit(0) }
    fail("sbdev auhost needs macOS.")
}
#endif
