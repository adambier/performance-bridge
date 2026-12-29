import Foundation

/// What the effects report of their controls on the knobs, kept until the instrument's own values are passed on, so that both go
/// as one list. Each plugin is read on a queue of its own, and one that is stuck must not hold up the others. Usable from
/// any thread; times are in seconds.
final class EffectValues: @unchecked Sendable {
    /// How long after a change to the knobs an effect that has reported nothing yet is waited for. Its knobs then read 0.
    static let longestWait = 1.0

    private let lock = NSLock()
    /// The effect that each knob belongs to, `nil` for the instrument or nothing.
    private var owners: [UUID?] = []
    private var revision = 0, changed = 0.0
    private var reported: [UUID: (values: [Double], texts: [String])] = [:]

    /// Takes what the knobs control as of a new revision. What was reported before is forgotten.
    func setLayout(_ layout: KnobLayout, now: Double) {
        lock.lock()
        defer { lock.unlock() }
        owners = layout.contents.map { if case .control(let control) = $0 { return control.effect } else { return nil } }
        (revision, changed, reported) = (layout.revision, now, [:])
    }

    /// Takes an effect's values and texts, one for each knob, as of a revision.
    func take(_ values: [Double], _ texts: [String], from effect: UUID, revision: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard revision == self.revision, values.count == owners.count, texts.count == owners.count else { return }
        reported[effect] = (values, texts)
    }

    /// The instrument's values and texts with the effects' in their places, or `nil` while an effect is waited for or where they
    /// are of another revision.
    func merged(_ values: [Double], _ texts: [String], revision: Int, now: Double) -> (values: [Double], texts: [String])? {
        lock.lock()
        defer { lock.unlock() }
        guard revision == self.revision, values.count == owners.count, texts.count == owners.count else { return nil }
        var (values, texts) = (values, texts)
        for (knob, owner) in owners.enumerated() {
            guard let owner else { continue }
            if let its = reported[owner] {
                (values[knob], texts[knob]) = (its.values[knob], its.texts[knob])
            } else if now - changed < Self.longestWait {
                return nil
            }
        }
        return (values, texts)
    }
}
