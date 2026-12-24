import Foundation

/// What the hosted instrument is doing, for the app's menu and settings.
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
    /// Whether macOS runs it in a process of its own.
    public var isSeparate = false

    /// Nothing loaded.
    public init() {}
}
