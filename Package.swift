// swift-tools-version:5.9
import PackageDescription
import Foundation

// performance-bridge: Performance Bridge, a macOS app that connects hardware control surfaces to
// RME TotalMix FX through its Global OSC interface, and the Swift libraries behind it.
// Not affiliated with or endorsed by RME, Melbourne Instruments, or Novation.
//
//   OSCCodec       OSC 1.0 messages and bundles, encoded and decoded; Foundation only, builds on
//                  macOS, Linux, and Windows
//   TotalMixOSC    TotalMix FX Global OSC: addresses, the values TotalMix FX sends and accepts, and the
//                  fader curve; Foundation only
//   RotoControl    Melbourne Instruments Roto-Control: SysEx messages, CCs, 14-bit knobs, and the
//                  handshake; Foundation only
//   LaunchControl  Novation Launch Control XL 3 and Launch Control 3: DAW mode's controls, colors,
//                  screen, and feature controls, from Novation's programmer's reference guides;
//                  Foundation only
//   ArturiaControl what an Arturia instrument sends a controller it takes for a first KeyLab, and
//                  what the controller sends back (docs/ARTURIA.md); Foundation only
//   RotoRelay      a relay between a Roto-Control and Bitwig Studio's integration, routed by the
//                  device's mode (docs/PLUGIN-MODE-PLAN.md); used by BridgeEngine and sbdev; Foundation only
//   ArturiaRotoDriver  an Arturia instrument as one macro plugin on the Roto-Control's PLUGIN
//                  mode (docs/PLUGIN-MODE-PLAN.md, section 6; a prototype for sbdev); Foundation only
//   ArturiaNameRelay   an Arturia plugin's own names put into a DAW integration's messages to the
//                  Roto-Control (docs/PLUGIN-MODE-PLAN.md, section 10; a prototype for sbdev);
//                  Foundation only
//   InstrumentHost  an instrument the app hosts itself: its Audio Unit, the audio, MIDI in, its
//                  window, and its state (macOS only; a placeholder elsewhere), and its macros on
//                  the Roto-Control's PLUGIN mode (docs/INSTRUMENT-HOST.md)
//   MIDITransport  a MIDI connection through CoreMIDI (macOS only; elsewhere it lists no ports and
//                  throws), and the conversion between MIDI 1.0 bytes and CoreMIDI's packets
//   UDPTransport   a small UDP socket for talking to TotalMix FX (POSIX on macOS and Linux; not yet
//                  implemented on Windows, where it throws)
//   SurfaceCore    the surface-neutral core: TotalMix FX's state, channel strips, paging, the home
//                  submix, and the rules between surfaces and TotalMix FX; Foundation only
//   RotoDriver     the Roto-Control's driver: its MIX mode on top of SurfaceCore; Foundation only
//   LaunchControlDriver  the Launch Controls' driver on top of SurfaceCore; Foundation only
//   OXIE16         OXI Instruments E16: its Remote Mode (the host draws the screen and the rings,
//                  the device sends plain MIDI), from OXI's spec sheet; Foundation only
//   E16Driver      the E16's driver on top of SurfaceCore; Foundation only
//   BridgeEngine   TotalMix FX and a Roto-Control (and, if set, a Launch Control) connected through
//                  SurfaceCore and the drivers, with the sockets, the MIDI ports, and a clock: what
//                  the app runs
//   sbdev          developer tool for checking the libraries against TotalMix FX and the surfaces
//
// The PerformanceBridge app (SwiftUI, macOS only, built by make-app.sh) is added below on a Mac.
// Planned: the Launch Controls in the app's Settings (for now, a command-line option).
//
// On a Mac the test targets are opt-in (PERFORMANCE_BRIDGE_TESTS=1), as in 3rd-wave-tools: with only
// the Command Line Tools, SwiftPM fails while looking for XCTest even for a plain `swift build`.

let onMac: Bool = {
    #if os(macOS)
    return true
    #else
    return false
    #endif
}()
let includeTests = !onMac || ProcessInfo.processInfo.environment["PERFORMANCE_BRIDGE_TESTS"] != nil

var targets: [Target] = [
    .target(name: "OSCCodec"),
    .target(name: "TotalMixOSC", dependencies: ["OSCCodec"]),
    .target(name: "RotoControl"),
    .target(name: "LaunchControl"),
    .target(name: "ArturiaControl"),
    .target(name: "RotoRelay", dependencies: ["RotoControl"]),
    .target(name: "ArturiaRotoDriver", dependencies: ["RotoControl", "ArturiaControl"]),
    .target(name: "ArturiaNameRelay", dependencies: ["RotoControl", "ArturiaControl"]),
    .target(name: "InstrumentHost", dependencies: ["RotoControl", "ArturiaControl"]),
    .target(name: "MIDITransport"),
    .target(name: "UDPTransport"),
    .target(name: "SurfaceCore", dependencies: ["OSCCodec", "TotalMixOSC"]),
    .target(name: "RotoDriver", dependencies: ["OSCCodec", "TotalMixOSC", "RotoControl", "SurfaceCore"]),
    .target(name: "LaunchControlDriver", dependencies: ["OSCCodec", "TotalMixOSC", "LaunchControl", "SurfaceCore"]),
    .target(name: "OXIE16"),
    .target(name: "E16Driver", dependencies: ["OSCCodec", "TotalMixOSC", "OXIE16", "SurfaceCore"]),
    .target(name: "BridgeEngine", dependencies: ["OSCCodec", "TotalMixOSC", "RotoControl", "MIDITransport", "UDPTransport",
                                                 "SurfaceCore", "RotoDriver", "RotoRelay", "InstrumentHost", "LaunchControl", "LaunchControlDriver", "OXIE16", "E16Driver"]),
    .executableTarget(name: "sbdev", dependencies: ["OSCCodec", "TotalMixOSC", "RotoControl", "LaunchControl", "ArturiaControl", "RotoRelay", "ArturiaRotoDriver", "ArturiaNameRelay", "InstrumentHost", "MIDITransport", "UDPTransport",
                                                   "SurfaceCore", "RotoDriver", "LaunchControlDriver", "OXIE16", "E16Driver"]),
]
let products: [Product] = [
    .library(name: "OSCCodec", targets: ["OSCCodec"]),
    .library(name: "TotalMixOSC", targets: ["TotalMixOSC"]),
    .library(name: "RotoControl", targets: ["RotoControl"]),
    .library(name: "LaunchControl", targets: ["LaunchControl"]),
    .library(name: "ArturiaControl", targets: ["ArturiaControl"]),
    .library(name: "RotoRelay", targets: ["RotoRelay"]),
    .library(name: "ArturiaRotoDriver", targets: ["ArturiaRotoDriver"]),
    .library(name: "ArturiaNameRelay", targets: ["ArturiaNameRelay"]),
    .library(name: "InstrumentHost", targets: ["InstrumentHost"]),
    .library(name: "MIDITransport", targets: ["MIDITransport"]),
    .library(name: "UDPTransport", targets: ["UDPTransport"]),
    .library(name: "SurfaceCore", targets: ["SurfaceCore"]),
    .library(name: "RotoDriver", targets: ["RotoDriver"]),
    .library(name: "LaunchControlDriver", targets: ["LaunchControlDriver"]),
    .library(name: "OXIE16", targets: ["OXIE16"]),
    .library(name: "E16Driver", targets: ["E16Driver"]),
    .library(name: "BridgeEngine", targets: ["BridgeEngine"]),
    .executable(name: "sbdev", targets: ["sbdev"]),
]

// A first look at the menu-bar app, run with `swift run PerformanceBridge` (macOS only).
if onMac {
    targets.append(.executableTarget(name: "PerformanceBridge", dependencies: ["BridgeEngine", "InstrumentHost", "TotalMixOSC", "SurfaceCore", "MIDITransport", "LaunchControl", "LaunchControlDriver", "E16Driver"],
                                     path: "App/PerformanceBridge", resources: [.process("Resources")]))
}

if includeTests {
    targets.append(.testTarget(name: "OSCCodecTests", dependencies: ["OSCCodec"]))
    targets.append(.testTarget(name: "TotalMixOSCTests", dependencies: ["OSCCodec", "TotalMixOSC"]))
    targets.append(.testTarget(name: "RotoControlTests", dependencies: ["RotoControl"]))
    targets.append(.testTarget(name: "LaunchControlTests", dependencies: ["LaunchControl"]))
    targets.append(.testTarget(name: "ArturiaControlTests", dependencies: ["ArturiaControl"]))
    targets.append(.testTarget(name: "RotoRelayTests", dependencies: ["RotoRelay", "RotoControl"]))
    targets.append(.testTarget(name: "ArturiaRotoDriverTests", dependencies: ["ArturiaRotoDriver", "RotoControl", "ArturiaControl"]))
    targets.append(.testTarget(name: "ArturiaNameRelayTests", dependencies: ["ArturiaNameRelay", "RotoControl", "ArturiaControl"]))
    targets.append(.testTarget(name: "InstrumentHostTests", dependencies: ["InstrumentHost", "RotoControl"]))
    targets.append(.testTarget(name: "MIDITransportTests", dependencies: ["MIDITransport", "RotoControl"]))
    targets.append(.testTarget(name: "UDPTransportTests", dependencies: ["UDPTransport"]))
    targets.append(.testTarget(name: "SurfaceCoreTests", dependencies: ["SurfaceCore", "TotalMixOSC", "OSCCodec"]))
    targets.append(.testTarget(name: "BridgeEngineTests", dependencies: ["BridgeEngine", "SurfaceCore", "TotalMixOSC", "OSCCodec", "UDPTransport",
                                                                   "LaunchControl", "LaunchControlDriver", "MIDITransport",
                                                                   "RotoControl", "RotoDriver", "RotoRelay", "InstrumentHost"]))
    targets.append(.testTarget(name: "LaunchControlDriverTests", dependencies: ["LaunchControlDriver", "LaunchControl", "SurfaceCore", "TotalMixOSC", "OSCCodec"]))
    targets.append(.testTarget(name: "RotoDriverTests", dependencies: ["RotoDriver", "RotoControl", "SurfaceCore", "TotalMixOSC", "OSCCodec"]))
    targets.append(.testTarget(name: "OXIE16Tests", dependencies: ["OXIE16"]))
    targets.append(.testTarget(name: "E16DriverTests", dependencies: ["E16Driver", "OXIE16", "SurfaceCore", "TotalMixOSC", "OSCCodec"]))
}

let package = Package(
    name: "performance-bridge",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
