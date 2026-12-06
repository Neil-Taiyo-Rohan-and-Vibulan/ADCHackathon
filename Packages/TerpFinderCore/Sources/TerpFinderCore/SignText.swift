import Foundation

/// OCR text normalization and checkpoint matching.
/// Rules: uppercase, unify dashes, collapse whitespace, keep alphanumerics and leading zeros.
/// No character substitution (O->0, I->1, etc.): wrong guesses are worse than a rescan.
public enum SignText {
    public static func normalize(_ raw: String) -> String {
        var out = ""
        var lastWasSpace = true
        for ch in raw.uppercased() {
            if ch.isLetter || ch.isNumber {
                out.append(ch); lastWasSpace = false
            } else if "-‐‑‒–—―".contains(ch) {
                out.append("-"); lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" "); lastWasSpace = true
            }
        }
        while out.hasSuffix(" ") { out.removeLast() }
        return out
    }

    /// Tokens of the normalized text; hyphenated forms also yield their unhyphenated join.
    static func tokens(_ normalized: String) -> [String] {
        normalized.split(separator: " ").map(String.init)
    }

    /// Checkpoints whose normalized sign text appears as a whole-token sequence in the observed text.
    public static func candidates(observed raw: String, checkpoints: [Checkpoint]) -> [Checkpoint] {
        let obs = tokens(normalize(raw))
        guard !obs.isEmpty else { return [] }
        return checkpoints.filter { cp in
            guard cp.isActive else { return false }
            let target = tokens(cp.normalizedSignText)
            guard !target.isEmpty, target.count <= obs.count else { return false }
            for i in 0...(obs.count - target.count) where Array(obs[i..<(i + target.count)]) == target {
                return true
            }
            return false
        }
    }
}

/// Requires repeated consistent observations before accepting a sign.
public struct SignObservationTracker: Sendable {
    public enum Decision: Equatable, Sendable {
        case pending
        case confirmed(checkpointId: EntityID)
        case ambiguous(checkpointIds: [EntityID])
    }

    public var requiredObservations: Int
    public var window: TimeInterval
    private var history: [(time: Date, ids: Set<EntityID>)] = []

    public init(requiredObservations: Int = 3, window: TimeInterval = 3) {
        self.requiredObservations = requiredObservations; self.window = window
    }

    public mutating func reset() { history.removeAll() }

    public mutating func add(candidateIds: [EntityID], at time: Date) -> Decision {
        history.removeAll { time.timeIntervalSince($0.time) > window }
        if !candidateIds.isEmpty { history.append((time, Set(candidateIds))) }
        var counts: [EntityID: Int] = [:]
        for h in history { for id in h.ids { counts[id, default: 0] += 1 } }
        let strong = counts.filter { $0.value >= requiredObservations }.map(\.key).sorted()
        switch strong.count {
        case 0: return .pending
        case 1: return .confirmed(checkpointId: strong[0])
        default: return .ambiguous(checkpointIds: strong)
        }
    }
}
