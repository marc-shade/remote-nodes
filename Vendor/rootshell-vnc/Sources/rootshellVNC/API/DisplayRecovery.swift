/// A static desktop is healthy. Only the first picture, a visible return,
/// deliberate input or a manual refresh starts a check. The client's own
/// outbound traffic is never evidence of an answer.
struct DisplayRecovery {
    enum Action: Equatable { case none, request, retry, reconnect, offerReconnect, recovered }
    private enum Phase {
        case idle
        case waiting(since: UInt64, delay: UInt64)
        case probing(first: UInt64, sent: UInt64, repeated: Bool)
        case stalled(since: UInt64, resumed: UInt64? = nil)
    }

    private var phase: Phase = .idle
    private var lastProbe: UInt64?
    private static let second: UInt64 = 1_000_000_000

    private func elapsed(_ now: UInt64, _ then: UInt64) -> UInt64 {
        now >= then ? now - then : 0
    }

    mutating func becameVisible(at now: UInt64, firstPicture: Bool = false) {
        guard case .idle = phase else { return }
        phase = .waiting(since: now, delay: (firstPicture ? 7 : 1) * Self.second)
    }

    /// A visible but inactive viewer may already have exhausted its probes.
    /// A real focus or wake transition earns one fresh check. The periodic
    /// missing-picture check must never rearm a stalled session by itself.
    mutating func resumed(at now: UInt64) {
        if case .stalled(let since, nil) = phase {
            phase = .stalled(since: since, resumed: now)
        } else {
            becameVisible(at: now)
        }
    }

    /// A hidden session can already have a current decoded picture. Only ask
    /// for a new base if it is stale, or a different feed just stopped. Never
    /// restart an in-flight probe or override bootstrap or stalled safeguards.
    mutating func requestOnReturn(at now: UInt64, picture: UInt64, fallback: Bool) -> Bool {
        switch phase {
        case .idle: break
        case .waiting(_, let delay) where delay == Self.second || (fallback && delay == 4 * Self.second):
            break
        default: return false
        }
        guard fallback || (picture > 0 && elapsed(now, picture) >= 3 * Self.second) else { return false }
        if let lastProbe, elapsed(now, lastProbe) < (fallback ? 2 : 12) * Self.second { return false }
        return probe(at: now) == .request
    }

    mutating func input(at now: UInt64) {
        guard case .idle = phase else { return }
        phase = .waiting(since: now, delay: 4 * Self.second)
    }

    mutating func manual(at now: UInt64) -> Action {
        if let lastProbe, elapsed(now, lastProbe) < 2 * Self.second { return .none }
        return probe(at: now)
    }

    private mutating func probe(at now: UInt64) -> Action {
        lastProbe = now
        phase = .probing(first: now, sent: now, repeated: false)
        return .request
    }

    mutating func tick(at now: UInt64, picture: UInt64, received: UInt64,
                       mayReconnect: Bool) -> Action {
        switch phase {
        case .idle:
            return .none
        case .waiting(let since, let delay):
            if picture > 0 && (picture >= since || elapsed(now, picture) < 3 * Self.second) {
                phase = .idle
                return .none
            }
            guard elapsed(now, since) >= delay else { return .none }
            if let lastProbe, elapsed(now, lastProbe) < 12 * Self.second { return .none }
            return probe(at: now)
        case .probing(let first, let sent, let repeated):
            if picture > first {
                phase = .idle
                return .recovered
            }
            guard elapsed(now, sent) >= 7 * Self.second else { return .none }
            // Do not pile requests on top of an in-flight transfer, nor
            // automatically disconnect a live control channel.
            if received > first && elapsed(now, received) < 3 * Self.second {
                guard elapsed(now, first) >= 21 * Self.second else { return .none }
                phase = .stalled(since: first)
                return .offerReconnect
            }
            if !repeated {
                lastProbe = now
                phase = .probing(first: first, sent: now, repeated: true)
                return .retry
            }
            phase = .stalled(since: first)
            return received <= first && mayReconnect ? .reconnect : .offerReconnect
        case .stalled(let since, let resumed):
            if picture > since {
                phase = .idle
                return .recovered
            }
            guard let resumed, elapsed(now, resumed) >= Self.second else { return .none }
            if let lastProbe, elapsed(now, lastProbe) < 12 * Self.second { return .none }
            // Re-establish silence from scratch. Never disconnect based on
            // expired background probes or dismiss a live control response.
            return probe(at: now)
        }
    }
}
