import Foundation
#if canImport(OSCCodec)
import OSCCodec
#endif
#if canImport(TotalMixOSC)
import TotalMixOSC
#endif
#if canImport(RotoControl)
import RotoControl
#endif
#if canImport(MIDITransport)
import MIDITransport
#endif
#if canImport(UDPTransport)
import UDPTransport
#endif
#if canImport(SurfaceCore)
import SurfaceCore
#endif
#if canImport(RotoDriver)
import RotoDriver
#endif
#if canImport(RotoRelay)
import RotoRelay
#endif
#if canImport(LaunchControl)
import LaunchControl
#endif
#if canImport(LaunchControlDriver)
import LaunchControlDriver
#endif
#if canImport(OXIE16)
import OXIE16
#endif
#if canImport(E16Driver)
import E16Driver
#endif
#if canImport(InstrumentHost)
import InstrumentHost
#endif

/// A Launch Control for the engine to use: which layout runs on which model, and its MIDI port.
public struct LaunchControlSetting: Equatable, Sendable {
    /// The layout that runs: the XL 3's or the Launch Control 3's.
    public var layout: LaunchControlModel
    /// The model connected; the XL 3 with the Launch Control 3's layout for the simulation.
    public var device: LaunchControlModel
    /// The name, or part of the name, of its DAW MIDI ports; `nil` to find them by the model's
    /// port names (`LaunchControlModel.dawPort(among:)`), as the app does (Adam, 2026-11-02: each
    /// model's DAW port has a fixed name, so there is nothing for the user to choose).
    public var portName: String?

    /// A setting for `layout` on `device` (by default the same model); with no port name, the
    /// device's DAW ports are found by their names.
    public init(layout: LaunchControlModel, device: LaunchControlModel? = nil, portName: String? = nil) {
        self.layout = layout
        self.device = device ?? layout
        self.portName = portName
    }

    /// A setting from command-line arguments, for trying a Launch Control before the app has a
    /// setting for it: `--launch-control xl3`, `lc3`, or `lc3-sim` (the Launch Control 3's layout on
    /// an XL 3), with `--launch-control-port NAME`. `nil` without `--launch-control` or with a value it doesn't know.
    public init?(arguments: [String]) {
        func value(_ option: String) -> String? {
            guard let index = arguments.firstIndex(of: option), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        let layout: LaunchControlModel, device: LaunchControlModel
        switch value("--launch-control")?.lowercased() {
        case "xl3": (layout, device) = (.xl3, .xl3)
        case "lc3": (layout, device) = (.lc3, .lc3)
        case "lc3-sim": (layout, device) = (.lc3, .xl3)
        default: return nil
        }
        self.init(layout: layout, device: device, portName: value("--launch-control-port"))
    }

    /// The name the menu and the log use: the model, or the simulation's description.
    public var name: String {
        layout == device ? layout.name : "\(layout.name) on a \(device.name)"
    }
}

/// Where the engine finds TotalMix FX and the Roto-Control.
public struct BridgeSettings: Equatable, Sendable {
    /// TotalMix FX's host and ports.
    public var endpoint: TotalMixEndpoint
    /// The name, or part of the name, of the Roto-Control's MIDI ports.
    public var rotoPortName: String
    /// The home submix's output channel (0-based), or `nil` for TotalMix FX's Main Out.
    public var homeSubmix: Int?
    /// Whether the first playback starts a new page (`PerformanceLayout.playbacksOnNewPage`).
    public var playbacksOnNewPage = false
    /// The layout to start with: the channel order and labels saved by the app.
    public var layout = PerformanceLayout()
    /// A Launch Control to connect, or `nil` for none.
    public var launchControl: LaunchControlSetting?
    /// Each Launch Control layout's send rows as the app saved them (`LaunchControlSendRows.choices`).
    /// The engine holds both layouts' rows, connected or not, so the app can set them with no
    /// device plugged in (Adam, 2026-11-02).
    public var launchControlSends: [LaunchControlModel: [Int?]] = [:]
    /// Whether a Launch Control's level and send encoders show their level by brightness
    /// (`LaunchControlDriver.levelBrightness`); off by default (Adam, 2026-11-02).
    public var launchControlLevelBrightness = false
    /// Whether a Launch Control's home screen shows meters (`LaunchControlDriver.showsMeters`); off
    /// by default (Adam, 2026-11-10).
    public var launchControlMeters = false
    /// Whether to connect the Roto-Control. The app uses one hardware controller at a time (Adam,
    /// 2026-11-01), so it turns this off when a Launch Control or the E16 is chosen.
    public var rotoEnabled = true
    /// The name of the virtual MIDI port the app publishes for a DAW's Roto-Control integration (run
    /// with Bitwig Studio's), or `nil` for none, the default. With it, the transport switches go to whatever
    /// uses the port, and so does PLUGIN mode unless `pluginModeOwner` is the app's instrument; MIX mode stays
    /// on TotalMix FX unless `rotoHostHasMixMode`.
    public var rotoHostPortName: String?
    /// Whether the program on `rotoHostPortName` has MIX mode too: for a user without TotalMix FX,
    /// or away from the interface (Adam, 2026-12-06). It changes when the user changes it, and goes back to
    /// TotalMix FX when that program stops answering (Adam, 2026-12-28; `RotoSession.pingInterval`). Without that port it has no effect.
    public var rotoHostHasMixMode = false
    /// Whether pressing both of the Roto-Control's arrow buttons chooses who has MIX mode (Adam, 2026-12-23):
    /// TotalMix FX with "MIX-TRACKS" on the device's screen, and the program on `rotoHostPortName` with "MIX-RTN".
    public var rotoArrowsChooseMixer = false
    /// Whether PLUGIN mode starts with that program or with the instruments the app hosts itself
    /// (`setPluginModeOwner(_:)` changes it).
    public var pluginModeOwner = RotoPluginModeOwner.program
    /// Whether the app can host an instrument, so that the engine follows the Roto-Control's mode also without that
    /// port, for an instrument activated while the device is in PLUGIN mode.
    public var hostsInstruments = false
    /// Whether the SysEx passed between the Roto-Control and that program is logged, for tests.
    public var logsRotoRelay = false
    /// The usual name for `rotoHostPortName`. It must not contain the Roto-Control's own port name
    /// (`rotoPortName`), by which the engine finds the device.
    public static let defaultRotoHostPortName = "Performance Bridge"
    /// Whether to connect an OXI E16 (in its Remote Mode).
    public var e16Enabled = false
    /// The name of the E16's first USB MIDI port.
    public var e16PortName = E16Driver.defaultPortName
    /// How bright the E16's rings are (`E16Driver.brightness`, kept within the range below); a must-have setting, since
    /// how bright is right depends on the room and is the user's call (Adam, 2026-11-04).
    public var e16Brightness = E16Driver.defaultBrightness
    /// The E16's layout: channel strips rather than 16 channels (Adam, 2026-11-05/06), as saved
    /// by the app (`e16FourChannelStrips`), from Settings or the E16's Shift page.
    public var e16FourChannelStrips = false
    /// Whether the E16 shows meters under the names (`E16Driver.showsMeters`; `e16Meters`): on unless
    /// the user turned them off (Adam, 2026-11-10).
    public var e16Meters = true
    /// The 4-channel layout's send rows' outputs (A, B), 0-based (`E16Driver.sendOutputs`;
    /// `e16Sends`; the app saves `nil` as -1), as saved by the app, from Settings or the E16's Shift page.
    public var e16Sends: [Int?] = []
    /// How often the engine tries again to open TotalMix FX's port or the Roto-Control's MIDI ports
    /// while either is not open, in seconds.
    public var retryInterval: Double = 3

    /// Settings with TotalMix FX's default ports, the Roto-Control's usual port name, Main Out as the
    /// home submix, and a retry every 3 seconds.
    public init(endpoint: TotalMixEndpoint = .standard, rotoPortName: String = "Roto", homeSubmix: Int? = nil,
                playbacksOnNewPage: Bool = false, retryInterval: Double = 3) {
        self.endpoint = endpoint
        self.rotoPortName = rotoPortName
        self.homeSubmix = homeSubmix
        self.playbacksOnNewPage = playbacksOnNewPage
        self.retryInterval = retryInterval
    }

    /// Takes up the options for the relay to a DAW: `--daw` publishes the port, `--mix-to-daw` gives it MIX
    /// mode too, both whatever the app's settings say, and `--log-relay` logs what passes.
    public mutating func takeRotoHostOptions(from arguments: [String]) {
        if arguments.contains("--daw") || arguments.contains("--mix-to-daw") { rotoHostPortName = Self.defaultRotoHostPortName }
        if arguments.contains("--mix-to-daw") { rotoHostHasMixMode = true }
        if arguments.contains("--log-relay") { logsRotoRelay = true }
    }
}

/// The virtual port's name contains the name the Roto-Control is found by.
struct RotoHostPortNameError: Error, CustomStringConvertible {
    var description: String { "its name could be taken for the Roto-Control's own port" }
}

/// An output that can be the home submix, for a menu.
public struct HomeChoice: Equatable, Hashable, Sendable {
    /// The output channel, 0-based (the left channel of a stereo pair).
    public var output: Int
    /// The output's name in TotalMix FX, or "Output n" until TotalMix FX has sent it.
    public var name: String
    /// The monitoring roles assigned to it (e.g., Main Out, Phones 1); empty for other outputs.
    public var roles: [MonitoringRole]
}

/// A channel as the layout editor lists it.
public struct LayoutItem: Equatable, Sendable {
    /// The channel.
    public var channel: ChannelRef
    /// The name a strip shows (see `SurfaceHub.stripName`): the label if there is one.
    public var name: String
    /// The name a strip shows without a label: TotalMix FX's name, or "PB 1/2" for a playback.
    public var defaultName: String
    /// The label chosen in the app, if any.
    public var label: String?

    /// An item for the layout editor.
    public init(channel: ChannelRef, name: String, defaultName: String? = nil, label: String? = nil) {
        self.channel = channel
        self.name = name
        self.defaultName = defaultName ?? name
        self.label = label
    }
}

/// What the engine is doing, for the app's menu.
public struct BridgeStatus: Equatable, Sendable {
    /// Whether the engine is running.
    public var running = false
    /// Whether TotalMix FX has been heard and, after a silence, answers when asked (`TotalMixWatch`).
    public var totalMixAnswering = false
    /// Whether the engine uses a Roto-Control (`BridgeSettings.rotoEnabled`).
    public var rotoEnabled = true
    /// Whether the Roto-Control has completed the handshake.
    public var rotoConnected = false
    /// Whether TotalMix FX's outgoing port is open (another program, such as `sbdev bridge`, may have
    /// it).
    public var listening = false
    /// Whether the Roto-Control's MIDI ports are open (it is plugged in), handshake or not.
    public var rotoFound = false
    /// Whether the virtual port for a DAW is published (`BridgeSettings.rotoHostPortName`).
    public var rotoHostPortOpen = false
    /// Whether something on that port has been heard and still answers.
    public var rotoHostAnswering = false
    /// Whether that port has MIX mode.
    public var rotoHostHasMixMode = false
    /// Whether the Roto-Control's arrow buttons choose who has it (`BridgeSettings.rotoArrowsChooseMixer`).
    public var rotoArrowsChooseMixer = false
    /// Whether the Roto-Control is in PLUGIN mode. Known only with the virtual port on, or where the app can host an
    /// instrument (`BridgeSettings.hostsInstruments`).
    public var rotoInPluginMode = false
    /// Who has PLUGIN mode.
    public var pluginModeOwner = RotoPluginModeOwner.program
    /// The unique IDs of the MIDI sources the engine has open: its hardware controller's.
    public var controllerSourceIDs: Set<Int32> = []
    /// The Launch Control the engine uses, by name (e.g., "Launch Control XL 3"), or `nil` for none.
    public var launchControlName: String?
    /// Whether the Launch Control's DAW ports are open (it is plugged in).
    public var launchControlFound = false
    /// Whether the Launch Control has answered (entered DAW mode).
    public var launchControlConnected = false
    /// The layout the Launch Control runs (the XL 3's or the Launch Control 3's), or `nil` for none.
    public var launchControlLayout: LaunchControlModel?
    /// The output each send row of each Launch Control layout feeds now (XL 3: top and middle rows;
    /// Launch Control 3: the top row, `nil` for pan), whether or not a device is connected, from the
    /// send targets TotalMix FX has shown.
    public var launchControlSends: [LaunchControlModel: [Int?]] = [:]
    /// Whether a Launch Control's level and send encoders show their level by brightness.
    public var launchControlLevelBrightness = false
    /// Whether a Launch Control's home screen shows meters.
    public var launchControlMeters = false
    /// Whether the engine uses an OXI E16 (`BridgeSettings.e16Enabled`).
    public var e16Enabled = false
    /// Whether the E16's MIDI port is open (it is plugged in).
    public var e16Found = false
    /// Whether the E16 has answered (entered Remote Mode).
    public var e16Connected = false
    /// How bright the E16’s rings are (`BridgeEngine.e16MinimumBrightness`…`e16MaximumBrightness`).
    public var e16Brightness = E16Driver.defaultBrightness
    /// Whether the E16 uses channel strips rather than 16 channels, connected or not.
    public var e16FourChannelStrips = false
    /// Whether the E16 shows meters under the names.
    public var e16Meters = true
    /// The output each of the 4-channel layout's send rows (A, B) feeds now, whether or not the
    /// E16 is connected, from the send targets TotalMix FX has shown; `nil` for none.
    public var e16Sends: [Int?] = []
    /// The outputs the send controls step through, in order (`SurfaceHub.sendTargets`), with their
    /// names as the strips show them, for choosing a send row's output.
    public var sendTargets: [HomeChoice] = []
    /// Whether TotalMix FX has reported its Mute Master off: mutes are then only set and don't
    /// silence (Adam, 2026-11-02). False until TotalMix FX has reported it.
    public var muteMasterOff = false
    /// How many channels TotalMix FX has described (named or set) since the engine started: more than
    /// zero once it has answered `/sendall` with its channels, not only its status.
    public var channelCount = 0
    /// Whether TotalMix FX has sent any level (meter) message since the engine started. It sends
    /// levels only with "Send Level Data" on, and, per RME's protocol document, only when they
    /// change, so a silent mixer may send none.
    public var levelsSeen = false
    /// The home submix's output channel (0-based), if known.
    public var homeSubmix: Int?
    /// Whether the first playback starts a new page.
    public var playbacksOnNewPage = false
    /// The monitoring outputs, in output order, for choosing the home submix.
    public var monitoringOutputs: [HomeChoice] = []
    /// The other outputs TotalMix FX shows over OSC, in the layout's order, for choosing any output as
    /// the home submix.
    public var otherOutputs: [HomeChoice] = []
    /// What the engine can't open yet (TotalMix FX's port, the Roto-Control's MIDI ports, or both),
    /// in full, one line each, for a log or a tooltip; `nil` when both are open. The engine keeps
    /// trying. `listening` and `rotoFound` say the same in short.
    public var error: String?

    /// Nothing running yet.
    public init() {}
}

/// TotalMix FX and a Roto-Control (or a Launch Control, or an OXI E16) connected through
/// `SurfaceHub` and the controller's driver: the sockets, the MIDI ports, and a clock. This is
/// what the app runs; `sbdev bridge` does the same with test commands of its own.
///
/// TotalMix FX and the Roto-Control connect independently: while either can't be opened, the engine
/// tries again every `BridgeSettings.retryInterval` seconds, and it notices a Roto-Control that is
/// unplugged and opens it again when it comes back. When TotalMix FX falls silent, the engine asks it
/// for its state until it answers, so a restarted TotalMix FX is mirrored again.
///
/// Every change happens with a lock held. Callbacks (`onLog`, `onStatus`) are called with the lock
/// released, on whatever thread caused them. MIDI ports are opened and closed with the lock
/// released, since CoreMIDI may wait for a delivery in progress, and a delivery waits for the lock.
public final class BridgeEngine: @unchecked Sendable {
    /// The settings the engine was made with.
    public let settings: BridgeSettings
    /// Called with a line of text for a log.
    public var onLog: (@Sendable (String) -> Void)?
    /// Called when the status changes.
    public var onStatus: (@Sendable (BridgeStatus) -> Void)?
    /// Called when a hardware controller asks for TotalMix FX's window (the Launch Control's
    /// Novation button), with the lock released. The app brings TotalMix FX to the front.
    public var onShowTotalMix: (@Sendable () -> Void)?
    /// Called with a layout and its send rows' choices (`LaunchControlSendRows.choices`) whenever
    /// the user changes them, on the device or in the app, so the app can save them. Called with the
    /// lock released.
    public var onLaunchControlSendsChange: (@Sendable (LaunchControlModel, [Int?]) -> Void)?
    /// Called with the new layout whenever the app changes it (order, new-page option, or labels),
    /// so the app can save it. Set it before `start()`.
    public var onLayoutChange: (@Sendable (PerformanceLayout) -> Void)?
    /// Called with whether the program on the virtual port now has MIX mode, whenever the Roto-Control's arrow
    /// buttons change that or the program stops answering, so the app can save it: for the program, once it has answered. Called with the lock released.
    public var onRotoHostHasMixModeChange: (@Sendable (Bool) -> Void)?
    /// Called with whether the E16 now uses channel strips whenever the layout changes, on the
    /// device's Shift page or in the app, so the app can save it (`e16FourChannelStrips`). Called
    /// with the lock released.
    public var onE16LayoutChange: (@Sendable (Bool) -> Void)?
    /// Called with the E16's send rows' choices (`SendRows.choices`, A and B) whenever the user
    /// changes them, on the device or in the app, so the app can save them (`e16Sends`). Called
    /// with the lock released.
    public var onE16SendsChange: (@Sendable ([Int?]) -> Void)?

    /// Called with each knob of one of the app's own instruments that the user turns on the Roto-Control, and its
    /// value from 0 to 1, with the lock released. Set it before `start()`.
    public var onInstrumentTurn: (@Sendable (UUID, KnobTurn) -> Void)?
    /// Called with the instrument the user chooses on the Roto-Control, with the lock released. Set it before `start()`.
    public var onInstrumentChosen: (@Sendable (UUID) -> Void)?
    /// Called when the user presses LEARN on the Roto-Control with the instrument's page on it: with true as
    /// the device enters its learn mode and false as it leaves it. While it is on, give it each control the
    /// user moves (`offerInstrumentControl`). With the lock released; set it before `start()`.
    public var onInstrumentLearning: (@Sendable (Bool) -> Void)?
    /// Called with the knob that took the control offered in learn mode, with the lock released. Set it
    /// before `start()`.
    public var onInstrumentKnobLearned: (@Sendable (UUID, LearnedKnob) -> Void)?
    /// Called with a number to keep and to give to `setInstrumentPageRound` in the next launch, with the lock
    /// released. Set it before `start()`.
    public var onInstrumentPageRound: (@Sendable (Int) -> Void)?

    private let lock = NSLock()
    /// Seconds since the engine was made, or a test's own time.
    private let clock: @Sendable () -> Double
    private var hub = SurfaceHub()
    private let rotoID = SurfaceID("roto")
    /// The Roto-Control's driver, and the relay to the virtual port if there is one.
    private var roto: RotoSession
    /// The virtual port for a DAW; open whether or not the Roto-Control is plugged in, so that the
    /// DAW's port choice stays put.
    private var hostPort: VirtualMIDIPort?
    private var hostPortError: String?
    private var lastHostPortTry: Double?
    private var openingHostPort = false
    /// Bytes for the host while its port is opening: a host may be heard before `hostPort` is set.
    private var hostBacklog: [UInt8] = []
    private var socket: UDPSocket?
    private var midi: MIDIConnection?
    private var ticker: Thread?
    private var running = false
    private var totalMix = TotalMixWatch()
    private var levelsSeen = false
    private var lastStatus = BridgeStatus()
    private var socketError: String?
    private var midiError: String?
    private var lastSocketTry: Double?
    private var lastMIDITry: Double?
    private var lastMIDICheck: Double?
    private var openingMIDI = false
    private var lcDriver: LaunchControlDriver?
    private var lcMIDI: MIDIConnection?
    private var lcError: String?
    private var lastLCTry: Double?
    private var lastLCCheck: Double?
    private var openingLC = false
    /// Each layout's send rows, kept across a reconnection and while no device is connected.
    private var sendRows: [LaunchControlModel: LaunchControlSendRows]
    /// Whether a Launch Control shows levels by brightness, kept like `sendRows`.
    private var levelBrightness: Bool
    /// Whether a Launch Control's home screen shows meters, kept like `sendRows`.
    private var lcMetersOn: Bool
    private var e16Driver: E16Driver?
    /// The E16's layout (channel strips or 16 channels), as saved, then as switched on the device or in
    /// the app; kept across a reconnection and while no device is connected.
    private var e16FourStrips: Bool
    /// The E16's send rows (A, B), kept like `e16FourStrips`; a connected driver's are the ones in
    /// use (`E16Driver.sendRows`), copied here as they change.
    private var e16SendRows: SendRows
    /// Whether the E16 shows meters, kept like `e16FourStrips`.
    private var e16MetersOn: Bool
    private var e16MIDI: MIDIConnection?
    private var e16Error: String?
    private var lastE16Try: Double?
    private var lastE16Check: Double?
    private var openingE16 = false
    /// The E16's ring brightness, kept across a reconnection and while no device is connected.
    private var e16Brightness: Double

    /// How often the engine checks that the Roto-Control's ports are still there, in seconds.
    static let unplugCheckInterval: Double = 1

    /// An engine for these settings; nothing starts until `start()`.
    public convenience init(settings: BridgeSettings = BridgeSettings()) {
        let start = Date()
        self.init(settings: settings, clock: { Date().timeIntervalSince(start) })
    }

    /// An engine that takes the time from `clock`, for tests.
    init(settings: BridgeSettings, clock: @escaping @Sendable () -> Double) {
        self.settings = settings
        self.clock = clock
        let hasPort = settings.rotoHostPortName != nil
        roto = RotoSession(id: rotoID, relays: settings.rotoEnabled && (hasPort || settings.hostsInstruments),
                           hostHasMixMode: hasPort && settings.rotoHostHasMixMode, pluginModeOwner: settings.pluginModeOwner)
        roto.logsRelay = settings.logsRotoRelay
        _ = roto.setArrowsChooseMixer(hasPort && settings.rotoArrowsChooseMixer, hub: &hub, now: 0)
        var rows: [LaunchControlModel: LaunchControlSendRows] = [:]
        for model in LaunchControlModel.allCases {
            rows[model] = LaunchControlSendRows(layout: model, choices: settings.launchControlSends[model] ?? [])
        }
        self.sendRows = rows
        self.levelBrightness = settings.launchControlLevelBrightness
        self.lcMetersOn = settings.launchControlMeters
        self.e16Brightness = Self.clampedBrightness(settings.e16Brightness)
        self.e16FourStrips = settings.e16FourChannelStrips
        self.e16SendRows = SendRows(rowCount: 2, fillsEmptyRows: true, choices: settings.e16Sends)
        self.e16MetersOn = settings.e16Meters
    }

    private var now: Double { clock() }

    /// When a hardware controller last sent a control message (a turn, a press, a touch), for the
    /// quiet the automatic refresh waits for: channel messages only, since a Launch Control
    /// answers its presence query every 5 s while idle (Tier 1 review, 2026-11-07).
    private var lastSurfaceInput = -Double.infinity
    /// When the channels were last refreshed automatically.
    private var lastAutoRefresh = 0.0
    /// How often the channels are refreshed automatically, in seconds, and how long no control
    /// must have moved first. Starting values (inferences): a refresh is one `/sendall`, about 960
    /// messages answered within 0.2 s (docs/TOTALMIX-OSC.md, tests 1 and 2).
    static let autoRefreshInterval = 30.0, autoRefreshQuiet = 5.0

    /// Starts the engine: opens TotalMix FX's port and the Roto-Control's MIDI ports, asks TotalMix FX
    /// for its state, and starts the Roto-Control's handshake and the clock. Neither side has to be
    /// there: what can't be opened (for example, TotalMix FX's port while another program, such as
    /// `sbdev bridge`, has it, or a Roto-Control that isn't plugged in) is named in `status.error`
    /// and tried again every `BridgeSettings.retryInterval` seconds.
    public func start() {
        lock.lock()
        guard !running else { lock.unlock(); return }
        running = true
        if settings.rotoEnabled { dispatch(hub.addSurface(rotoID, capabilities: RotoDriver.capabilities, now: now)) }
        if let home = settings.homeSubmix { dispatch(hub.setHomeSubmix(home, now: now)) }
        var layout = settings.layout
        if settings.playbacksOnNewPage { layout.playbacksOnNewPage = true }
        if layout != hub.layout { dispatch(hub.setLayout(layout, now: now)) }
        lock.unlock()
        log("Started: TotalMix FX at \(settings.endpoint.host), sending to port \(settings.endpoint.incomingPort), listening on \(settings.endpoint.outgoingPort)")
        openSocketIfDue(force: true)
        openHostPortIfDue(force: true)
        openMIDIIfDue(force: true)
        openLaunchControlIfDue(force: true)
        openE16IfDue(force: true)
        let thread = Thread { [weak self] in
            while let engine = self, engine.isRunning {
                engine.tick()
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        thread.name = "Performance Bridge clock"
        lock.lock()
        ticker = thread
        lock.unlock()
        thread.start()
        publishStatus()
    }

    /// Closes the socket and the ports and stops the clock.
    public func stop() {
        lock.lock()
        running = false
        // Stopped outside the lock: the socket waits for its receive thread, which may be waiting
        // for the lock in `fromTotalMix`.
        let closingSocket = socket
        socket = nil
        let closing = midi
        midi = nil
        roto.disconnect()
        let closingHostPort = hostPort
        hostPort = nil
        let closingLC = lcMIDI
        if var lc = lcDriver {
            try? lcMIDI?.send(lc.stop(hub: &hub))
            lcDriver = nil
        }
        lcMIDI = nil
        let closingE16 = e16MIDI
        if var e16 = e16Driver {
            // EXIT REMOTE MODE: without it the device stays blank (docs/OXI-E16.md).
            try? e16MIDI?.send(e16.stop(hub: &hub))
            e16Driver = nil
        }
        e16MIDI = nil
        ticker = nil
        lock.unlock()
        closingSocket?.stop()
        closing?.close()
        closingHostPort?.close()
        closingLC?.close()
        if let closingE16 {
            Thread.sleep(forTimeInterval: 0.05)  // let EXIT leave before the port closes
            closingE16.close()
        }
        publishStatus()
    }

    // MARK: Connections

    /// Opens TotalMix FX's port if it isn't open and a try is due, then asks TotalMix FX for its state.
    private func openSocketIfDue(force: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard running, socket == nil else { return }
        if !force, let last = lastSocketTry, now - last < settings.retryInterval { return }
        lastSocketTry = now
        let port = settings.endpoint.outgoingPort
        do {
            let opened = try UDPSocket(listeningOn: port)
            socket = opened
            opened.startReceiving { [weak self] bytes, _ in self?.fromTotalMix(bytes) }
            dispatch(hub.connect(now: now))
            if socketError != nil { pendingLogs.append("Listening on port \(port)") }
            socketError = nil
        } catch {
            let message = "Can't listen on port \(port): \(error)"
            if message != socketError { pendingLogs.append(message + "; trying again every \(Self.seconds(settings.retryInterval))") }
            socketError = message
        }
    }

    /// Opens the Roto-Control's MIDI ports if they aren't open and a try is due, and starts the
    /// handshake.
    private func openMIDIIfDue(force: Bool = false) {
        lock.lock()
        guard running, settings.rotoEnabled, midi == nil, !openingMIDI else { lock.unlock(); return }
        if !force, let last = lastMIDITry, now - last < settings.retryInterval { lock.unlock(); return }
        lastMIDITry = now
        openingMIDI = true
        lock.unlock()

        let name = settings.rotoPortName
        let result = Result {
            try MIDIConnection(clientName: "Performance Bridge", sourceName: name, destinationName: name) { [weak self] bytes in
                self?.fromRoto(bytes)
            }
        }

        lock.lock()
        openingMIDI = false
        var unused: MIDIConnection?
        switch result {
        case .success(let connection) where running:
            midi = connection
            sendToRoto(roto.start(now: now))
            pendingLogs.append("Found the Roto-Control (\(connection.source.name)); starting the handshake")
            midiError = nil
        case .success(let connection):
            unused = connection
        case .failure(let error):
            let message = "Roto-Control not found (\(error))"
            if message != midiError { pendingLogs.append(message + "; trying again every \(Self.seconds(settings.retryInterval))") }
            midiError = message
        }
        lock.unlock()
        unused?.close()
    }

    /// Closes the Roto-Control's ports if it has been unplugged, so that `openMIDIIfDue` opens them
    /// again when it comes back.
    private func checkMIDIIfDue() {
        lock.lock()
        guard let connection = midi else { lock.unlock(); return }
        if let last = lastMIDICheck, now - last < Self.unplugCheckInterval { lock.unlock(); return }
        lastMIDICheck = now
        lock.unlock()
        guard !connection.isAvailable else { return }
        lock.lock()
        guard midi === connection else { lock.unlock(); return }
        midi = nil
        roto.disconnect()
        lastMIDITry = now
        midiError = "Roto-Control unplugged"
        pendingLogs.append("The Roto-Control's ports are gone (unplugged?); trying again every \(Self.seconds(settings.retryInterval))")
        lock.unlock()
        connection.close()
    }

    /// Publishes the virtual port for a DAW, if one is set and isn't open and a try is due.
    private func openHostPortIfDue(force: Bool = false) {
        lock.lock()
        guard running, settings.rotoEnabled, let name = settings.rotoHostPortName, hostPort == nil, !openingHostPort
        else { lock.unlock(); return }
        if !force, let last = lastHostPortTry, now - last < settings.retryInterval { lock.unlock(); return }
        lastHostPortTry = now
        openingHostPort = true
        lock.unlock()

        let result = Result { () throws -> VirtualMIDIPort in
            // A port the engine could take for the Roto-Control would hide the device.
            guard name.range(of: settings.rotoPortName, options: .caseInsensitive) == nil else {
                throw RotoHostPortNameError()
            }
            return try VirtualMIDIPort(clientName: "Performance Bridge", name: name) { [weak self] bytes in
                self?.fromRotoHost(bytes)
            }
        }

        lock.lock()
        openingHostPort = false
        var unused: VirtualMIDIPort?
        switch result {
        case .success(let port) where running:
            hostPort = port
            if !hostBacklog.isEmpty { try? port.send(hostBacklog) }
            hostPortError = nil
            pendingLogs.append("Published the MIDI port \"\(name)\" for a DAW's Roto-Control integration")
        case .success(let port):
            unused = port
        case .failure(let error):
            let message = "Can't publish the MIDI port \"\(name)\" (\(error))"
            if message != hostPortError { pendingLogs.append(message + "; trying again every \(Self.seconds(settings.retryInterval))") }
            hostPortError = message
        }
        hostBacklog = []
        lock.unlock()
        unused?.close()
    }

    /// Opens the Launch Control's DAW ports, if one is set and they aren't open and a try is due,
    /// and starts the driver, which asks the device for DAW mode.
    private func openLaunchControlIfDue(force: Bool = false) {
        lock.lock()
        guard running, let setting = settings.launchControl, lcMIDI == nil, !openingLC else { lock.unlock(); return }
        if !force, let last = lastLCTry, now - last < settings.retryInterval { lock.unlock(); return }
        lastLCTry = now
        openingLC = true
        lock.unlock()

        let result = Result { () throws -> MIDIConnection in
            let sources = MIDIConnection.sources().map(\.name)
            guard let port = setting.portName ?? setting.device.dawPort(among: sources) else {
                throw MIDIConnectionError.endpointNotFound(setting.device.portPrefix + " 1 DAW")
            }
            return try MIDIConnection(clientName: "Performance Bridge", sourceName: port,
                                      destinationName: port) { [weak self] bytes in
                self?.fromLaunchControl(bytes)
            }
        }

        lock.lock()
        openingLC = false
        var unused: MIDIConnection?
        switch result {
        case .success(let connection) where running:
            lcMIDI = connection
            var lc = LaunchControlDriver(name: "launchcontrol", layout: setting.layout, device: setting.device,
                                         sendOutputs: sendRows[setting.layout]?.choices ?? [],
                                         levelBrightness: levelBrightness, showsMeters: lcMetersOn)
            let started = lc.start(hub: &hub, now: now)
            sendToLaunchControl(started.midi)
            lcDriver = lc
            dispatch(started.core)
            pendingLogs.append("Found the \(setting.name) (\(connection.source.name)); asking for DAW mode")
            lcError = nil
        case .success(let connection):
            unused = connection
        case .failure(let error):
            let message = "\(setting.name) not found (\(error))"
            if message != lcError { pendingLogs.append(message + "; trying again every \(Self.seconds(settings.retryInterval))") }
            lcError = message
        }
        lock.unlock()
        unused?.close()
    }

    /// Closes the Launch Control's ports if it has been unplugged, so that
    /// `openLaunchControlIfDue` opens them again when it comes back.
    private func checkLaunchControlIfDue() {
        lock.lock()
        guard let connection = lcMIDI else { lock.unlock(); return }
        if let last = lastLCCheck, now - last < Self.unplugCheckInterval { lock.unlock(); return }
        lastLCCheck = now
        lock.unlock()
        guard !connection.isAvailable else { return }
        lock.lock()
        guard lcMIDI === connection else { lock.unlock(); return }
        lcMIDI = nil
        if var lc = lcDriver {
            _ = lc.stop(hub: &hub)
            lcDriver = nil
        }
        lastLCTry = now
        let name = settings.launchControl?.name ?? "Launch Control"
        lcError = "\(name) unplugged"
        pendingLogs.append("The \(name)'s ports are gone (unplugged?); trying again every \(Self.seconds(settings.retryInterval))")
        lock.unlock()
        connection.close()
    }

    /// Opens the E16's MIDI port, if the E16 is enabled and the port isn't open and a try is due,
    /// and starts the driver, which asks the device for Remote Mode.
    private func openE16IfDue(force: Bool = false) {
        lock.lock()
        guard running, settings.e16Enabled, e16MIDI == nil, !openingE16 else { lock.unlock(); return }
        if !force, let last = lastE16Try, now - last < settings.retryInterval { lock.unlock(); return }
        lastE16Try = now
        openingE16 = true
        lock.unlock()

        let name = settings.e16PortName
        let result = Result {
            try MIDIConnection(clientName: "Performance Bridge", sourceName: name, destinationName: name) { [weak self] bytes in
                self?.fromE16(bytes)
            }
        }

        lock.lock()
        openingE16 = false
        var unused: MIDIConnection?
        switch result {
        case .success(let connection) where running:
            e16MIDI = connection
            var e16 = E16Driver(name: "e16", layout: e16FourStrips ? .four : .sixteen, sendOutputs: e16SendRows.choices)
            e16.brightness = e16Brightness
            e16.showsMeters = e16MetersOn
            let started = e16.start(hub: &hub, now: now)
            sendToE16(started.midi)
            e16Driver = e16
            dispatch(started.core)
            pendingLogs.append("Found the OXI E16 (\(connection.source.name)); asking for Remote Mode")
            e16Error = nil
        case .success(let connection):
            unused = connection
        case .failure(let error):
            let message = "OXI E16 not found (\(error))"
            if message != e16Error { pendingLogs.append(message + "; trying again every \(Self.seconds(settings.retryInterval))") }
            e16Error = message
        }
        lock.unlock()
        unused?.close()
    }

    /// Closes the E16's port if it has been unplugged, so that `openE16IfDue` opens it again when
    /// it comes back.
    private func checkE16IfDue() {
        lock.lock()
        guard let connection = e16MIDI else { lock.unlock(); return }
        if let last = lastE16Check, now - last < Self.unplugCheckInterval { lock.unlock(); return }
        lastE16Check = now
        lock.unlock()
        guard !connection.isAvailable else { return }
        lock.lock()
        guard e16MIDI === connection else { lock.unlock(); return }
        e16MIDI = nil
        if var e16 = e16Driver {
            _ = e16.stop(hub: &hub)
            e16Driver = nil
        }
        lastE16Try = now
        e16Error = "OXI E16 unplugged"
        pendingLogs.append("The OXI E16's port is gone (unplugged?); trying again every \(Self.seconds(settings.retryInterval))")
        lock.unlock()
        connection.close()
    }

    private static func seconds(_ interval: Double) -> String {
        interval == interval.rounded() ? "\(Int(interval)) s" : "\(interval) s"
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    /// The current status.
    public var status: BridgeStatus {
        lock.lock()
        defer { lock.unlock() }
        return makeStatus()
    }

    /// Makes `output` (0-based) the home submix, or TotalMix FX's Main Out for `nil`.
    public func setHomeSubmix(_ output: Int?) {
        lock.lock()
        dispatch(hub.setHomeSubmix(output, now: now))
        lock.unlock()
        publishStatus()
    }

    /// Starts the first playback on a new page, or not.
    public func setPlaybacksOnNewPage(_ on: Bool) {
        lock.lock()
        var layout = hub.layout
        layout.playbacksOnNewPage = on
        dispatch(hub.setLayout(layout, now: now))
        lock.unlock()
        layoutChanged(layout)
        publishStatus()
    }

    private func layoutChanged(_ layout: PerformanceLayout) {
        onLayoutChange?(layout)
    }

    /// Sets the label the hardware controllers show for `ref`; an empty or `nil` text removes it, so
    /// the channel shows TotalMix FX's name again (`PerformanceLayout.withLabel`).
    public func setLabel(_ text: String?, for ref: ChannelRef) {
        lock.lock()
        let layout = hub.layout.withLabel(text, for: ref)
        dispatch(hub.setLayout(layout, now: now))
        lock.unlock()
        layoutChanged(layout)
        publishStatus()
    }

    /// The layout the surfaces use now.
    public var layout: PerformanceLayout {
        lock.lock()
        defer { lock.unlock() }
        return hub.layout
    }

    /// Replaces the layout: the order, the new-page option, and the labels.
    public func setLayout(_ layout: PerformanceLayout) {
        lock.lock()
        dispatch(hub.setLayout(layout, now: now))
        lock.unlock()
        layoutChanged(layout)
        publishStatus()
    }

    /// The channels of a view for the layout editor, in the order the surfaces show them.
    /// Channels hidden from this OSC remote in TotalMix FX are not here.
    public func layoutItems(_ view: ViewKind) -> [LayoutItem] {
        lock.lock()
        defer { lock.unlock() }
        return hub.layout.channels(view, in: hub.mirror).map { ref in
            let state = hub.mirror.channels[ref]
            let label = hub.layout.label(for: ref)
            return LayoutItem(channel: ref, name: SurfaceHub.stripName(ref, state, label: label),
                              defaultName: SurfaceHub.stripName(ref, state), label: label)
        }
    }

    /// Whether a view shows its channels in TotalMix FX's own order
    /// (`PerformanceLayout.isTotalMixOrder`), for hiding Restore TotalMix FX Order when there is
    /// nothing to restore.
    public func isTotalMixOrder(_ view: ViewKind) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return hub.layout.isTotalMixOrder(view, in: hub.mirror)
    }

    /// Sets a send row's output for a Launch Control layout from the app, as Page does on the device
    /// (`LaunchControlSendRows.set`): `nil` is pan, on the Launch Control 3's top row. Takes effect
    /// at once on a connected device running that layout, and is kept for the layout otherwise.
    /// Does nothing for an output another row feeds or that isn't a send target.
    public func setLaunchControlSend(layout: LaunchControlModel, row: Int, to output: Int?) {
        lock.lock()
        let before = sendRows[layout]
        if var lc = lcDriver, lc.layout == layout {
            let step = lc.setSendOutput(row: row, to: output, hub: &hub, now: now)
            lcDriver = lc
            sendToLaunchControl(step.midi)
            dispatch(step.core)
        } else {
            sendRows[layout]?.set(row: row, to: output, targets: hub.sendTargets)
        }
        let changed = takeSendRowChange(layout, before: before)
        lock.unlock()
        if let changed { onLaunchControlSendsChange?(layout, changed) }
        publishStatusIfChanged()
    }

    /// Turns a Launch Control's level-by-brightness on or off, from the app. Takes effect at once on
    /// a connected device, and is kept for the next one otherwise.
    public func setLaunchControlLevelBrightness(_ on: Bool) {
        lock.lock()
        levelBrightness = on
        if var lc = lcDriver {
            let bytes = lc.setLevelBrightness(on, hub: hub)
            lcDriver = lc
            sendToLaunchControl(bytes)
        }
        lock.unlock()
        publishStatusIfChanged()
    }

    /// Turns a Launch Control's home-screen meters on or off, from the app: at once on a connected
    /// device, and kept for the next one otherwise.
    public func setLaunchControlMeters(_ on: Bool) {
        lock.lock()
        lcMetersOn = on
        if var lc = lcDriver {
            let bytes = lc.setShowsMeters(on, hub: hub)
            lcDriver = lc
            sendToLaunchControl(bytes)
        }
        lock.unlock()
        publishStatusIfChanged()
    }

    /// Sets the E16's layout from the app, as its Shift page's layout buttons do: at once on a
    /// connected device, and kept for the next one otherwise.
    public func setE16Layout(fourChannelStrips four: Bool) {
        lock.lock()
        guard four != e16FourStrips else { lock.unlock(); return }
        e16FourStrips = four
        if var e16 = e16Driver {
            let step = e16.setLayout(four ? .four : .sixteen, hub: &hub, now: now)
            e16Driver = e16
            sendToE16(step.midi)
            dispatch(step.core)
        }
        lock.unlock()
        onE16LayoutChange?(four)
        publishStatusIfChanged()
    }

    /// Sets a send row's output (0 for A, 1 for B) of the E16's 4-channel layout from the app, as
    /// the Shift page's arrows do: at once on a connected device, and kept otherwise. Does nothing
    /// for an output the other row feeds or that isn't a send target.
    public func setE16Send(row: Int, to output: Int) {
        lock.lock()
        let before = e16SendRows
        if var e16 = e16Driver {
            let step = e16.setSendOutput(row: row, to: output, hub: &hub, now: now)
            e16Driver = e16
            sendToE16(step.midi)
            dispatch(step.core)
            e16SendRows = e16.sendRows
        } else {
            _ = e16SendRows.set(row: row, to: output, targets: hub.sendTargets)
        }
        let changed = e16SendRows != before ? e16SendRows.choices : nil
        lock.unlock()
        if let changed { onE16SendsChange?(changed) }
        publishStatusIfChanged()
    }

    /// Turns the E16's meters on or off from the app: at once on a connected device, and kept for
    /// the next one otherwise.
    public func setE16Meters(_ on: Bool) {
        lock.lock()
        e16MetersOn = on
        if var e16 = e16Driver {
            let bytes = e16.setShowsMeters(on, hub: hub)
            e16Driver = e16
            sendToE16(bytes)
        }
        lock.unlock()
        publishStatusIfChanged()
    }

    /// The lowest brightness the engine accepts, and the highest: the usable range on the
    /// device, found by Adam with a 0–100% slider and `sbdev e16 colors` (2026-11-04): 3% is the
    /// driver's floor (`E16Driver.dimFloor`, a color's largest part at 4), where every color was
    /// still distinct with proportional dimming. The app's slider
    /// shows this range as 1–100; a pressed Shift button is always at the LEDs' full 127.
    public static let e16MinimumBrightness = 0.03
    /// See `e16MinimumBrightness`.
    public static let e16MaximumBrightness = 0.80

    /// A brightness within the range; a non-finite value (a corrupted saved setting) becomes
    /// the default, since `min(max(NaN, …))` lets NaN through (review of 2026-11-04).
    static func clampedBrightness(_ value: Double) -> Double {
        guard value.isFinite else { return E16Driver.defaultBrightness }
        return min(max(value, e16MinimumBrightness), e16MaximumBrightness)
    }

    /// Sets the E16's ring brightness (`e16MinimumBrightness`…`e16MaximumBrightness`) from the app. Takes effect at
    /// once on a connected device, and is kept for the next one otherwise.
    public func setE16Brightness(_ value: Double) {
        lock.lock()
        e16Brightness = Self.clampedBrightness(value)
        if var e16 = e16Driver {
            let bytes = e16.setBrightness(e16Brightness, hub: hub)
            e16Driver = e16
            sendToE16(bytes)
        }
        lock.unlock()
        publishStatusIfChanged()
    }

    /// The layout's new choices, if they changed since `before`: for the layout the driver runs,
    /// the driver's, copied into `sendRows`. Called with the lock held.
    private func takeSendRowChange(_ layout: LaunchControlModel, before: LaunchControlSendRows?) -> [Int?]? {
        if let lc = lcDriver, lc.layout == layout { sendRows[layout] = lc.sendRows }
        guard let rows = sendRows[layout], rows != before else { return nil }
        return rows.choices
    }

    /// Refreshes the channels from TotalMix FX (`SurfaceHub.refreshChannels`): asks for its whole
    /// state again and drops channels its answer leaves out, so channels hidden or shown in
    /// TotalMix FX since the last refresh leave or join the surfaces.
    public func refresh() {
        lock.lock()
        lastAutoRefresh = now
        dispatch(hub.refreshChannels(now: now))
        lock.unlock()
    }

    /// A refresh unless one is in progress: for the switch away from TotalMix FX.
    public func refreshIfIdle() {
        lock.lock()
        if !hub.isRefreshing {
            lastAutoRefresh = now
            dispatch(hub.refreshChannels(now: now))
        }
        lock.unlock()
    }

    /// Gives the Roto-Control's MIX mode to the program on the virtual port, or takes it back for
    /// TotalMix FX, at once. Does nothing without the port (`BridgeSettings.rotoHostPortName`).
    public func setRotoHostHasMixMode(_ on: Bool) {
        guard settings.rotoHostPortName != nil else { return }
        lock.lock()
        carryOut(roto.setHostHasMixMode(on, hub: &hub, now: now))
        lock.unlock()
        publishStatusIfChanged()
    }

    /// Sets whether the Roto-Control's arrow buttons choose who has MIX mode, at once. Does nothing without
    /// the port (`BridgeSettings.rotoHostPortName`).
    public func setRotoArrowsChooseMixer(_ on: Bool) {
        guard settings.rotoHostPortName != nil else { return }
        lock.lock()
        carryOut(roto.setArrowsChooseMixer(on, hub: &hub, now: now))
        lock.unlock()
        publishStatusIfChanged()
    }

    /// Gives PLUGIN mode to the app's own instruments or to the program on the virtual port, at once.
    public func setPluginModeOwner(_ owner: RotoPluginModeOwner) {
        lock.lock()
        carryOut(roto.setPluginModeOwner(owner, hub: &hub, now: now))
        lock.unlock()
        publishStatusIfChanged()
    }

    /// Takes the active instruments, in the order in which the Roto-Control lists them (the first eight), and which of them has
    /// the knobs. Each is blank there until `setInstrumentLoaded`.
    public func setInstruments(_ instruments: [(id: UUID, name: String)], selected: UUID?) {
        locked { $0.setInstruments(instruments, selected: selected) }
    }

    /// Gives the Roto-Control's knobs to another instrument.
    public func selectInstrument(_ id: UUID) {
        locked { $0.selectInstrument(id) }
    }

    /// Takes what the knobs of an instrument that has loaded control, or `nil` when it was closed or its process ended,
    /// which blanks its page on the Roto-Control.
    public func setInstrumentLoaded(_ id: UUID, layout: KnobLayout?) {
        locked { $0.setInstrumentLoaded(id, layout: layout) }
    }

    /// Takes a changed list of what an instrument's knobs control, with their names.
    public func setInstrumentLayout(_ id: UUID, _ layout: KnobLayout, labels: [String?]) {
        locked { $0.setInstrumentLayout(id, layout, labels: labels) }
    }

    /// Offers a control the user has moved in an instrument's window, with the name the plugin gives it now and its value
    /// (0–1), to the knob the Roto-Control is learning.
    public func offerInstrumentControl(_ id: UUID, _ control: PluginControl, name: String, value: Double) {
        locked { $0.offerInstrumentControl(id, control, name: name, value: value) }
    }

    /// Takes the number last given to `onInstrumentPageRound`, before `start()` and before `setInstruments`.
    public func setInstrumentPageRound(_ round: Int) {
        lock.lock()
        roto.setInstrumentPageRound(round)
        lock.unlock()
    }

    /// Takes the name of an instrument's preset and its knobs' names (`nil` for "Macro 1" and so on).
    public func setInstrumentPreset(_ id: UUID, name: String?, labels: [String?]) {
        locked { $0.setInstrumentPreset(id, name: name, labels: labels) }
    }

    /// Takes the values (0–1) and value texts of what an instrument's knobs control, and the
    /// layout's revision they belong to. Call it every 20 ms or so for the instrument with the knobs
    /// while the Roto-Control is in PLUGIN mode.
    public func setInstrumentValues(_ id: UUID, _ values: [Double], texts: [String], revision: Int) {
        lock.lock()
        carryOut(roto.setInstrumentValues(id, values, texts: texts, revision: revision, now: now))
        lock.unlock()
    }

    /// Carries out a change to the instruments' pages.
    private func locked(_ change: (inout RotoSession) -> RotoSessionStep) {
        lock.lock()
        carryOut(change(&roto))
        lock.unlock()
        publishStatusIfChanged()
    }

    // MARK: Input

    private func fromTotalMix(_ bytes: [UInt8]) {
        lock.lock()
        guard let packet = try? OSCPacket(decoding: bytes) else { lock.unlock(); return }
        totalMix.heard(now: now)
        for message in packet.messages {
            guard let event = TotalMixEvent(message) else { continue }
            if case .level = event { levelsSeen = true }
            dispatch(hub.handle(event, now: now))
        }
        lock.unlock()
        publishStatusIfChanged()
    }

    /// Takes what the Roto-Control sent. Not private, so that a test can stand in for the device.
    func fromRoto(_ bytes: [UInt8]) {
        lock.lock()
        if bytes.contains(where: { (0x80...0xEF).contains($0) }) { lastSurfaceInput = now }
        let step = roto.fromDevice(bytes, hub: &hub, now: now)
        carryOut(step)
        lock.unlock()
        for turn in step.turns { onInstrumentTurn?(turn.id, turn.content) }
        if let chosen = step.chosenInstrument { onInstrumentChosen?(chosen) }
        if let round = step.pageRound { onInstrumentPageRound?(round) }
        if let learned = step.learnedKnob { onInstrumentKnobLearned?(learned.id, learned.content) }
        if let learning = step.learning { onInstrumentLearning?(learning) }
        if let hasIt = step.hostHasMixMode { onRotoHostHasMixModeChange?(hasIt) }
        publishStatusIfChanged()
    }

    private func fromRotoHost(_ bytes: [UInt8]) {
        lock.lock()
        let step = roto.fromHost(bytes, hub: &hub, now: now)
        carryOut(step)
        lock.unlock()
        if let hasIt = step.hostHasMixMode { onRotoHostHasMixModeChange?(hasIt) }
        publishStatusIfChanged()
    }

    private func fromLaunchControl(_ bytes: [UInt8]) {
        lock.lock()
        if bytes.contains(where: { (0x80...0xEF).contains($0) }) { lastSurfaceInput = now }
        var changed: (LaunchControlModel, [Int?])?
        var showTotalMix = false
        if var lc = lcDriver {
            let before = sendRows[lc.layout]
            let step = lc.receive(bytes, hub: &hub, now: now)
            lcDriver = lc
            sendToLaunchControl(step.midi)
            dispatch(step.core)
            showTotalMix = step.showTotalMix
            // Compared with the rows the driver started from (both padded to the layout's rows),
            // so nothing is saved before a row actually changes (review of 2026-11-02).
            changed = takeSendRowChange(lc.layout, before: before).map { (lc.layout, $0) }
        }
        lock.unlock()
        if let changed { onLaunchControlSendsChange?(changed.0, changed.1) }
        if showTotalMix { onShowTotalMix?() }
        publishStatusIfChanged()
    }

    private func fromE16(_ bytes: [UInt8]) {
        lock.lock()
        if bytes.contains(where: { (0x80...0xEF).contains($0) }) { lastSurfaceInput = now }
        var switched: Bool?
        var sends: [Int?]?
        if var e16 = e16Driver {
            let step = e16.receive(bytes, hub: &hub, now: now)
            e16Driver = e16
            sendToE16(step.midi)
            dispatch(step.core)
            let four = e16.layout == .four
            if four != e16FourStrips {
                e16FourStrips = four
                switched = four
            }
            if e16.sendRows != e16SendRows {
                e16SendRows = e16.sendRows
                sends = e16SendRows.choices
            }
        }
        lock.unlock()
        if let switched { onE16LayoutChange?(switched) }
        if let sends { onE16SendsChange?(sends) }
        publishStatusIfChanged()
    }

    private func tick() {
        openSocketIfDue()
        checkMIDIIfDue()
        openHostPortIfDue()
        openMIDIIfDue()
        checkLaunchControlIfDue()
        openLaunchControlIfDue()
        checkE16IfDue()
        openE16IfDue()
        lock.lock()
        // TotalMix FX has gone quiet (nothing changes and "Send status" is off, or it quit, restarted, or had
        // OSC turned off): refresh the channels, asking until it answers, so the mirror is whole and
        // current again when it comes back.
        if totalMix.shouldAsk(now: now, lastInput: lastSurfaceInput) {
            lastAutoRefresh = now
            dispatch(hub.refreshChannels(now: now))
        }
        // Channels hidden or shown in TotalMix FX, which it doesn't announce: refreshed now and
        // then, while no control has moved for a while, so an answer never lands mid-gesture
        // (Adam, 2026-11-07, for 1.2.0; names and colors TotalMix FX announces itself).
        if totalMix.isAnswering(now: now), !hub.isRefreshing, now - lastAutoRefresh >= Self.autoRefreshInterval,
           now - lastSurfaceInput >= Self.autoRefreshQuiet {
            lastAutoRefresh = now
            dispatch(hub.refreshChannels(now: now))
        }
        dispatch(hub.tick(now: now))
        let rotoStep = roto.tick(hub: &hub, now: now)
        carryOut(rotoStep)
        if var lc = lcDriver {
            let step = lc.tick(hub: &hub, now: now)
            lcDriver = lc
            sendToLaunchControl(step.midi)
            dispatch(step.core)
        }
        if var e16 = e16Driver {
            let step = e16.tick(hub: &hub, now: now)
            e16Driver = e16
            sendToE16(step.midi)
            dispatch(step.core)
        }
        lock.unlock()
        if let hasIt = rotoStep.hostHasMixMode { onRotoHostHasMixModeChange?(hasIt) }
        publishStatusIfChanged()
    }

    // MARK: Output (with the lock held)

    private func dispatch(_ output: CoreOutput) {
        var output = output
        // The Launch Control's layers first: its driver takes their updates out of the output.
        if var lc = lcDriver {
            let step = lc.take(output, hub: &hub, now: now)
            lcDriver = lc
            sendToLaunchControl(step.midi)
            output = step.core
        }
        if var e16 = e16Driver {
            let step = e16.take(output, hub: &hub, now: now)
            e16Driver = e16
            sendToE16(step.midi)
            output = step.core
        }
        for message in output.messages {
            try? socket?.send(message.encoded(), to: settings.endpoint.host, port: settings.endpoint.incomingPort)
        }
        for (id, updates) in output.updates where id == rotoID {
            sendToRoto(roto.render(updates, hub: hub, now: now))
        }
    }

    private func carryOut(_ step: RotoSessionStep) {
        pendingLogs += step.log
        if !step.toHost.isEmpty {
            if hostPort == nil, openingHostPort { hostBacklog += step.toHost } else { try? hostPort?.send(step.toHost) }
        }
        sendToRoto(step.toDevice)
        dispatch(step.core)
    }

    private func sendToRoto(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        try? midi?.send(bytes)
    }

    private func sendToLaunchControl(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        try? lcMIDI?.send(bytes)
    }

    private func sendToE16(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        try? e16MIDI?.send(bytes)
    }

    // MARK: Status

    private func makeStatus() -> BridgeStatus {
        var status = BridgeStatus()
        status.running = running
        status.totalMixAnswering = totalMix.isAnswering(now: now)
        status.rotoEnabled = settings.rotoEnabled
        status.rotoConnected = roto.driver.isConnected
        status.rotoHostPortOpen = hostPort != nil
        status.rotoHostAnswering = roto.hostAnswers
        status.rotoHostHasMixMode = roto.hostHasMixMode
        status.rotoArrowsChooseMixer = roto.arrowsChooseMixer
        status.rotoInPluginMode = roto.isInPluginMode
        status.pluginModeOwner = roto.pluginModeOwner
        status.controllerSourceIDs = Set([midi, lcMIDI, e16MIDI].compactMap { $0?.source.uniqueID })
        status.listening = socket != nil
        status.rotoFound = midi != nil
        status.launchControlName = settings.launchControl?.name
        status.launchControlFound = lcMIDI != nil
        status.launchControlConnected = lcDriver?.isConnected ?? false
        status.launchControlLayout = settings.launchControl?.layout
        for (layout, rows) in sendRows {
            status.launchControlSends[layout] = rows.outputs(targets: hub.sendTargets)
        }
        status.launchControlLevelBrightness = levelBrightness
        status.launchControlMeters = lcMetersOn
        status.e16Enabled = settings.e16Enabled
        status.e16Found = e16MIDI != nil
        status.e16Connected = e16Driver?.isConnected ?? false
        status.e16Brightness = e16Brightness
        status.e16FourChannelStrips = e16FourStrips
        status.e16Meters = e16MetersOn
        status.e16Sends = (e16Driver?.sendRows ?? e16SendRows).outputs(targets: hub.sendTargets)
        status.sendTargets = hub.sendTargets.map { output in
            let ref = ChannelRef(.output, output)
            let name = hub.layout.label(for: ref) ?? hub.mirror.channels[ref]?.name ?? "Output \(output + 1)"
            return HomeChoice(output: output, name: name, roles: [])
        }
        // Only while TotalMix FX answers: a closed TotalMix FX shows no stale warning (review of
        // 2026-11-02).
        status.muteMasterOff = status.totalMixAnswering && hub.mirror.muteMaster == false
        status.channelCount = hub.mirror.channels.count
        status.levelsSeen = levelsSeen
        status.homeSubmix = hub.homeSubmix
        status.playbacksOnNewPage = hub.layout.playbacksOnNewPage
        status.monitoringOutputs = Self.monitoringChoices(hub.mirror)
        status.otherOutputs = Self.otherChoices(hub.mirror, layout: hub.layout)
        let errors = [socketError, midiError, hostPortError, lcError, e16Error].compactMap { $0 }
        status.error = errors.isEmpty ? nil : errors.joined(separator: "\n")
        return status
    }

    /// The monitoring outputs of a mirror, in output order, with their names and roles.
    public static func monitoringChoices(_ mirror: MixerMirror) -> [HomeChoice] {
        var roles: [Int: [MonitoringRole]] = [:]
        for role in MonitoringRole.allCases {
            if let output = mirror.monitoring[role] { roles[output, default: []].append(role) }
        }
        return roles.keys.sorted().map { output in
            let name = mirror.channels[ChannelRef(.output, output)]?.name ?? "Output \(output + 1)"
            return HomeChoice(output: output, name: name, roles: roles[output] ?? [])
        }
    }

    /// The outputs of a mirror that are not monitoring outputs, in the layout's order. Outputs hidden
    /// from this OSC remote in TotalMix FX are left out.
    public static func otherChoices(_ mirror: MixerMirror, layout: PerformanceLayout) -> [HomeChoice] {
        let monitoring = mirror.monitoringOutputs
        return layout.channels(.outputs, in: mirror).map(\.channel)
            .filter { !monitoring.contains($0) }.map { output in
            let name = mirror.channels[ChannelRef(.output, output)]?.name ?? "Output \(output + 1)"
            return HomeChoice(output: output, name: name, roles: [])
        }
    }

    private func publishStatus() {
        lock.lock()
        let status = makeStatus()
        lastStatus = status
        let logs = takeLogs()
        lock.unlock()
        logs.forEach(log)
        onStatus?(status)
    }

    private func publishStatusIfChanged() {
        lock.lock()
        let status = makeStatus()
        let previous = lastStatus
        let changed = status != previous
        if changed { lastStatus = status }
        let logs = takeLogs()
        lock.unlock()
        logs.forEach(log)
        guard changed else { return }
        if status.totalMixAnswering != previous.totalMixAnswering {
            log(status.totalMixAnswering ? "TotalMix FX is answering" : "No answer from TotalMix FX")
        }
        if status.rotoConnected != previous.rotoConnected {
            log(status.rotoConnected ? "Roto-Control connected" : "Roto-Control disconnected")
        }
        if status.launchControlConnected != previous.launchControlConnected, let name = status.launchControlName {
            log(status.launchControlConnected ? "\(name) connected (DAW mode)" : "\(name) disconnected")
        }
        if status.e16Connected != previous.e16Connected {
            log(status.e16Connected ? "OXI E16 connected (Remote Mode)" : "OXI E16 disconnected")
        }
        onStatus?(status)
    }

    /// Lines to log once the lock is released.
    private var pendingLogs: [String] = []

    private func takeLogs() -> [String] {
        defer { pendingLogs = [] }
        return pendingLogs
    }

    private func log(_ text: String) {
        onLog?(text)
    }
}
