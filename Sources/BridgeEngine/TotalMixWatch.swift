/// Whether TotalMix FX is connected, judged by what comes from it.
///
/// With "Send status" on, TotalMix FX sends something about every second. With it off, it says nothing while
/// nothing changes (docs/TOTALMIX-OSC.md), so silence alone doesn't mean it has gone. After a silence it is
/// asked for its state, and it counts as gone only if it doesn't answer that. The state is asked for while no
/// control is moving, if possible, so that the answer doesn't come in the middle of a move.
/// A lost connection shows `silence + answer` (7 s) after the last message, or up to `longestSilence + answer`
/// (17 s) while controls are being moved.
///
/// Pure; times are in seconds.
struct TotalMixWatch {
    /// How long TotalMix FX may be silent before it is asked.
    static let silence = 5.0
    /// How long it has to answer. A whole answer has been observed within 0.2 s (docs/TOTALMIX-OSC.md).
    static let answer = 2.0
    /// How long no control must have moved before it is asked, and the longest silence that waits for that.
    static let pause = 1.0, longestSilence = 15.0

    private var lastHeard: Double?
    private var askedAt: Double?

    /// Something came from TotalMix FX.
    mutating func heard(now: Double) {
        lastHeard = now
        askedAt = nil
    }

    /// Whether to ask TotalMix FX for its state now: once for each silence.
    mutating func shouldAsk(now: Double, lastInput: Double) -> Bool {
        guard let lastHeard, askedAt == nil, now - lastHeard >= Self.silence,
              now - lastInput >= Self.pause || now - lastHeard >= Self.longestSilence else { return false }
        askedAt = now
        return true
    }

    /// Whether TotalMix FX has been heard and hasn't left a question unanswered.
    func isAnswering(now: Double) -> Bool {
        lastHeard != nil && askedAt.map { now - $0 < Self.answer } ?? true
    }
}
