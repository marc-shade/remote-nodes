import Foundation

/// A secondary video feed still needs a current fallback. A fully hidden
/// viewer has no such latency requirement. Neither mode stops the read loop.
package enum FramebufferDemand: Sendable, Equatable {
    case visible, auxiliary, hidden

    var pollDelay: Duration? {
        switch self {
        case .visible: nil
        case .auxiliary: .milliseconds(250)
        case .hidden: .seconds(1)
        }
    }

    func losslessInterval(_ normal: Int32) -> Int32 {
        // Zero is a different negotiation (DCT or uncapped). Leave it alone.
        self == .hidden && normal > 0 ? max(1_000, normal) : normal
    }
}

/// Actor-confined policy for a conventional RFB connection. One server reply
/// can satisfy several requests (RFC 6143 §7.5.3), so never count responses as
/// individual request acknowledgements. Bound speculative work by both time
/// and number of sends since the last real picture.
struct PortableUpdatePacer {
    enum Action: Equatable {
        case poll, full, subscribe, paced, wait
    }

    enum InputAction: Equatable {
        case none, request, pausePushAndRequest
    }

    private(set) var delivery: FramebufferDelivery = .requested
    private(set) var preRequests: UInt64 = 0
    private(set) var inputRequests: UInt64 = 0
    private(set) var pushPauses: UInt64 = 0
    private(set) var peakRequestRate = 0
    var requestRate: Int? { delivery == .paced ? currentRate : nil }
    private(set) var enabled = false
    private var supportsPush = false
    private var pushEnded = false
    private var sawPixels = false
    private var retriedInitialPicture = false
    private var lastPicture: UInt64?
    private var lastRequest: UInt64?
    private var slowPictures = 0
    private var requestsSincePicture = 0
    private var targetRate = 30
    private var currentRate = 30
    private var interval: UInt64 { 1_000_000_000 / UInt64(currentRate) }
    private var baseRate: Int { min(30, targetRate) }
    private var lightPictures = 0
    private var fastWindowStart: UInt64?
    private var fastWindowPictures = 0
    private var rateHoldUntil: UInt64 = 0
    private static let millisecond: UInt64 = 1_000_000
    private var greeting: UInt64 = 0
    private var burstLimit: Int {
        max(currentRate > 30 ? 12 : 8, Int(greeting / interval) + 3)
    }
    private var burstWindow = 300 * Self.millisecond
    private var motionWindow = 450 * Self.millisecond
    private var inputStarted: UInt64?
    private var lastInput: UInt64?
    private var slowInputs = 0
    private var inputRequestSent: UInt64?
    private var pushPaused = false
    private var expectingPushStop = false
    private var recoveryPictures = 0
    private var lastRecoveryPicture: UInt64?
    private var resumeAfterMotion = false
    private(set) var demand: FramebufferDemand = .visible

    /// Returns true only when the client must terminate a push subscription.
    /// Keep the pending end-of-continuous-updates acknowledgement across a
    /// quick return. It must never look like the server rejecting a new push.
    mutating func setDemand(_ value: FramebufferDemand) -> Bool {
        guard enabled, demand != value else { return false }
        let disablePush = delivery == .continuous
        if disablePush {
            delivery = .requested
            expectingPushStop = true
            pushPauses &+= 1
        }
        demand = value
        stopPacing()
        lastPicture = nil
        inputStarted = nil
        inputRequestSent = nil
        lastInput = nil
        slowInputs = 0
        pushPaused = false
        recoveryPictures = 0
        lastRecoveryPicture = nil
        resumeAfterMotion = false
        return disablePush
    }

    /// Resume without waiting for a new incremental update on a static screen.
    mutating func resumeAction(full: Bool) -> Action {
        guard enabled, demand == .visible else { return .wait }
        if supportsPush && sawPixels && !expectingPushStop && !pushPaused {
            delivery = .continuous
            return full ? .full : .subscribe
        }
        return full ? .full : .poll
    }

    mutating func begin(frameRate: Int) {
        self = Self()
        enabled = true
        targetRate = min(60, max(1, frameRate))
        currentRate = baseRate
    }

    /// A protocol round trip includes the tunnel and the server. A slow
    /// greeting increases the lookahead budget but never starts a burst.
    mutating func observeGreeting(wait: UInt64) {
        guard enabled else { return }
        let bounded = min(wait, 600 * Self.millisecond)
        greeting = bounded
        burstWindow = max(burstWindow, bounded + 100 * Self.millisecond)
        motionWindow = max(motionWindow, bounded + 200 * Self.millisecond)
    }

    /// Called at the serialized write, once per batch. Only retain timings.
    /// Never put speculative requests ahead of the key or button transition.
    mutating func input(at now: UInt64, motion: Bool) -> InputAction {
        guard enabled, sawPixels, demand == .visible else { return .none }
        if motion {
            resumeAfterMotion = true
            slowInputs = 0
            inputStarted = nil
            return .none
        }
        resumeAfterMotion = false
        if let lastInput, now &- lastInput > 1_000 * Self.millisecond {
            slowInputs = 0
            inputStarted = nil
        }
        lastInput = now
        if inputStarted == nil { inputStarted = now }
        recoveryPictures = 0
        lastRecoveryPicture = nil
        guard inputRequestSent == nil else { return .none }
        let pause = delivery == .continuous
        if pause {
            guard slowInputs >= 2 else { return .none }
            pushPaused = true
            expectingPushStop = true
            delivery = .requested
            pushPauses &+= 1
        } else {
            // A response already on its way may consume the outstanding
            // request before this key reaches the server. Pair the key with
            // at most one new request per picture, even for key repeat.
            guard lastRequest.map({ now &- $0 >= interval }) ?? true else { return .none }
            if slowInputs >= 2 { stopPacing() }
        }
        inputRequests &+= 1
        inputRequestSent = now
        sent(at: now, preRequest: false)
        return pause ? .pausePushAndRequest : .request
    }

    /// Time to the first subsequent picture is a pressure signal. It cannot
    /// identify which picture actually contains the effect of an input.
    /// Sample on receipt, before handing the picture to a possibly suspended
    /// decoder. Consuming the same timestamp at completion is idempotent.
    mutating func receivedPicture(started: UInt64, at received: UInt64) {
        if let sent = inputRequestSent, started >= sent { inputRequestSent = nil }
        guard let input = inputStarted, started >= input else { return }
        inputStarted = nil
        let limit = max(65 * Self.millisecond, greeting + 45 * Self.millisecond, greeting * 3 / 2)
        let elapsed = received - input
        if elapsed > limit && elapsed < 1_000 * Self.millisecond {
            slowInputs = min(2, slowInputs + 1)
        } else {
            slowInputs = 0
        }
    }

    /// The first server message of type 150 confirms support. Only a stop
    /// requested by this client permits a later subscription to resume.
    mutating func endOfContinuousUpdates() -> Action {
        guard enabled, !pushEnded else { return .wait }
        if expectingPushStop {
            expectingPushStop = false
            if demand == .visible && !pushPaused && supportsPush && sawPixels {
                delivery = .continuous
                return .subscribe
            }
            return .wait
        }
        if pushPaused {
            pushPaused = false
            supportsPush = false
            pushEnded = true
            return .wait
        }
        if delivery == .continuous {
            supportsPush = false
            pushEnded = true
            delivery = .requested
            lastPicture = nil
            slowPictures = 0
            return .poll
        }
        supportsPush = true
        guard sawPixels, demand == .visible else { return .wait }
        delivery = .continuous
        return .subscribe
    }

    private mutating func resetRate() {
        currentRate = baseRate
        lightPictures = 0
        fastWindowStart = nil
        fastWindowPictures = 0
    }

    /// Probe a higher rate only during sustained, inexpensive motion. If
    /// it buys no extra pictures, give the server a rest before probing again.
    private mutating func adaptRate(started: UInt64, cost: UInt64, bytes: Int) {
        guard targetRate > 30, started >= rateHoldUntil else { return }
        let budget = 1_000_000_000 / UInt64(targetRate)
        guard cost <= budget * 3 / 4, bytes < 262_144 else {
            resetRate()
            rateHoldUntil = started &+ 300 * Self.millisecond
            return
        }
        if let start = fastWindowStart {
            fastWindowPictures += 1
            let elapsed = started &- start
            if elapsed >= 600 * Self.millisecond {
                if UInt64(fastWindowPictures) * 1_000_000_000 <= elapsed * 32 {
                    resetRate()
                    rateHoldUntil = started &+ 2_000 * Self.millisecond
                } else {
                    fastWindowStart = started
                    fastWindowPictures = 0
                }
            }
        } else {
            lightPictures += 1
            if lightPictures >= 4 {
                currentRate = targetRate
                fastWindowStart = started
            }
        }
    }

    mutating func finishFrame(hasPixels: Bool, resized: Bool, bytes: Int,
                              started: UInt64, received: UInt64? = nil, finished: UInt64) -> Action {
        if resized {
            lastPicture = nil
            stopPacing()
            inputStarted = nil
            inputRequestSent = nil
            slowInputs = 0
            sawPixels = false
            retriedInitialPicture = true
            if delivery != .continuous { delivery = .requested }
            return .full
        }
        if hasPixels {
            sawPixels = true
            receivedPicture(started: started, at: received ?? finished)
        }
        if demand != .visible && sawPixels { return .poll }
        if delivery == .continuous { return .wait }
        if let sent = inputRequestSent, started < sent {
            // The input already carried an incremental request for the next
            // frame. A late credit for an older picture must not duplicate it.
            stopPacing()
            return .wait
        }
        if pushPaused {
            guard !expectingPushStop, hasPixels else { return .poll }
            if let lastInput, started >= lastInput {
                // A second quick picture without a new key is evidence of
                // independent motion. Requiring a typing pause here can pin
                // a scrolling terminal to one network round trip per frame.
                if let last = lastRecoveryPicture, started &- last < 100 * Self.millisecond {
                    resumeAfterMotion = true
                }
                lastRecoveryPicture = started
                if started - lastInput >= 250 * Self.millisecond { recoveryPictures += 1 }
            }
            guard recoveryPictures >= 2 || resumeAfterMotion else { return .poll }
            pushPaused = false
            slowInputs = 0
            lastRecoveryPicture = nil
        }
        if supportsPush && sawPixels && !expectingPushStop && demand == .visible {
            delivery = .continuous
            return .subscribe
        }
        // A cursor or a screen layout can be the entire first response
        // from GNOME. An incremental request alone may then wait indefinitely.
        if !sawPixels && !retriedInitialPicture {
            retriedInitialPicture = true
            return .full
        }
        guard hasPixels else {
            if delayUntilRequest(at: finished) != nil { return .paced }
            stopPacing()
            return .poll
        }

        let previous = lastPicture
        lastPicture = started
        requestsSincePicture = 0
        let processing = finished &- started
        let decoding = finished &- (received ?? started)
        // A slow transfer and a slow consumer need different responses.
        // A network-bound frame can still benefit from an early request.
        // Never build a queue behind a consumer that cannot keep up.
        guard let previous, bytes < 1_048_576, decoding <= 1_000_000_000 / UInt64(baseRate),
              processing <= 120 * Self.millisecond,
              started &- previous <= motionWindow else {
            stopPacing()
            return .poll
        }
        if let lastInput, started >= lastInput, !resumeAfterMotion,
           started - lastInput < 160 * Self.millisecond,
           (slowInputs >= 2 || started - previous >= 80 * Self.millisecond) {
            stopPacing()
            return .poll
        }
        if delivery != .paced {
            let wait = lastRequest.map { started >= $0 ? started - $0 : 0 } ?? 0
            let limited = wait > interval + 8 * Self.millisecond
            let moderate = targetRate > 30 && wait >= 18 * Self.millisecond
            slowPictures = limited || moderate ? slowPictures + 1 : 0
            if slowPictures >= (limited ? 2 : 4) { delivery = .paced }
        }
        if delivery == .paced {
            // A short read can overlap the next request. A busy decoder
            // cannot. A slow transfer also rules out the higher rate.
            adaptRate(started: started, cost: max(decoding, processing / 2), bytes: bytes)
        }
        return delivery == .paced ? .paced : .poll
    }

    mutating func sent(at now: UInt64, preRequest: Bool) {
        lastRequest = now
        if preRequest {
            peakRequestRate = max(peakRequestRate, currentRate)
            preRequests &+= 1
            requestsSincePicture += 1
        }
    }

    mutating func stopPacing() {
        if delivery == .paced { delivery = .requested }
        slowPictures = 0
        resetRate()
    }

    /// A single paced producer replaces ordinary polling for the burst.
    /// No catch-up loop after a late wakeup, sleep or delayed socket write.
    func delayUntilRequest(at now: UInt64) -> UInt64? {
        guard delivery == .paced, let lastPicture,
              now &- lastPicture < burstWindow,
              requestsSincePicture < burstLimit else { return nil }
        guard let lastRequest, now >= lastRequest else { return 0 }
        let elapsed = now - lastRequest
        return elapsed < interval ? interval - elapsed : 0
    }
}
