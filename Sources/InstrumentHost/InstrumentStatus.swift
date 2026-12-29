import Foundation

/// What one effect after an instrument is doing.
public struct EffectStatus: Equatable, Identifiable, Sendable {
    /// Its place in the setup (`EffectSetup.id`).
    public var id: UUID
    /// The stage. With `.failed` and `.ended` the instrument plays on without it.
    public var phase = InstrumentStatus.Phase.loading

    /// One that is loading.
    public init(id: UUID) { self.id = id }
}

/// What a hosted instrument is doing, for the app's menu and settings.
public struct InstrumentStatus: Equatable, Sendable {
    /// The stages of an instrument's life.
    public enum Phase: Equatable, Sendable {
        /// None is loaded.
        case none
        /// It is being loaded.
        case loading
        /// It is loaded.
        case loaded
        /// It is loaded, but it hasn't answered for a while. It may again.
        case notResponding
        /// Its process has ended by itself.
        case ended
        /// It could not be loaded, and why, as a sentence.
        case failed(String)
    }

    /// The stage.
    public var phase = Phase.none
    /// The instrument's name, or `nil` with none.
    public var name: String?
    /// Why a loaded instrument has no sound, as a sentence; `nil` while the audio runs.
    public var audioProblem: String?
    /// The loaded preset's name, if known.
    public var presetName: String?
    /// How many macros it has, up to `MacroPageDriver.maximumMacros`.
    public var macroCount = 0
    /// Whether only the first four are macros and the others the further knobs and sliders of its window (Analog Lab V).
    public var hasWindowKnobs = false
    /// Whether macOS runs it in a process of its own.
    public var isSeparate = false
    /// Its effects, in order.
    public var effects: [EffectStatus] = []

    /// Whether nothing is being loaded.
    public var isSettled: Bool { phase != .loading && !effects.contains { $0.phase == .loading } }

    /// Nothing loaded.
    public init() {}
}
