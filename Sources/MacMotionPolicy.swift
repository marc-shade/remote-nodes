import Foundation
import rootshellVNC

/// Times are monotonic uptime nanoseconds, matching the renderer. Only a
/// burst that actually changed the display can earn a full-picture request.
struct MacMotionBurst {
    enum Step: Equatable {
        case wait(UInt64, coalesce: Bool)
        case finish(refine: Bool)
    }

    private let first: UInt64
    private var latest: UInt64
    private var repeated = false

    init(at now: UInt64) {
        first = now
        latest = now
    }

    mutating func note(at now: UInt64) {
        latest = now
        repeated = true
    }

    func step(at now: UInt64, picture: UInt64, previousRequest: UInt64?) -> Step {
        guard now >= latest else { return .finish(refine: false) }
        let quiet = now - latest
        if quiet < 180_000_000 { return .wait(180_000_000 - quiet, coalesce: false) }
        guard repeated else { return .finish(refine: false) }
        let changed = picture > first && picture <= now
        if quiet < 460_000_000 { return .wait(460_000_000 - quiet, coalesce: changed) }
        // Skip a continuously animated screen, a slow reply still arriving,
        // and timers delivered late after a sleep or a long main-thread stall.
        guard changed, quiet < 1_500_000_000, now - picture >= 200_000_000 else {
            return .finish(refine: false)
        }
        if let previousRequest, now < previousRequest || now - previousRequest < 8_000_000_000 {
            return .finish(refine: false)
        }
        return .finish(refine: true)
    }
}

/// The standard Apple stream already negotiates adaptive DCT and receives
/// server refinements. Keep decoding those in order. Coalesce presentation
/// only during the short tail following a scroll or drag.
@MainActor final class MacMotionPolicy {
    private weak var session: VNCSession?
    private var active = false
    private var burst: MacMotionBurst?
    private var timer: Task<Void, Never>?
    private var refinement: Task<Void, Never>?
    private var previousRequest: UInt64?
    private var originalRate: Int?

    init(session: VNCSession) { self.session = session }

    func setActive(_ active: Bool) {
        self.active = active
        if !active {
            timer?.cancel()
            refinement?.cancel()
            refinement = nil
            endBurst()
        }
    }

    private var eligible: Bool {
        guard active, let session else { return false }
        return session.isDisplayVisible && session.connectionState.isConnected &&
            session.configuration.videoQualityMode == .standard &&
            !session.suspendsDisplayPresentation && !session.isHighPerformanceMode &&
            session.hasPresentedStandardPicture && session.getDiagnostics().clientVersion?.isApple == true
    }

    func noteMotion() {
        guard eligible, let session else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if burst == nil {
            refinement?.cancel()
            refinement = nil
            originalRate = session.configuration.targetFrameRate
            burst = MacMotionBurst(at: now)
        } else {
            burst?.note(at: now)
        }
        if session.configuration.targetFrameRate != 60 { session.configuration.targetFrameRate = 60 }
        guard timer == nil else { return }
        // One sleeper per burst, even on high-frequency trackpad events.
        timer = Task { [weak self] in
            while !Task.isCancelled, let delay = self?.advance() {
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
            }
        }
    }

    private func advance() -> UInt64? {
        guard eligible, let session, let burst else { endBurst(); return nil }
        let now = DispatchTime.now().uptimeNanoseconds
        switch burst.step(at: now, picture: session.lastStandardPictureTime, previousRequest: previousRequest) {
        case .wait(let delay, let coalesce):
            if coalesce { session.configuration.targetFrameRate = 30 }
            return delay
        case .finish(let refine):
            endBurst()
            if refine {
                previousRequest = now
                refinement = Task { [weak session] in
                    guard !Task.isCancelled else { return }
                    _ = await session?.requestMotionRefinement()
                }
            }
            return nil
        }
    }

    private func endBurst() {
        if let session, let originalRate, session.configuration.targetFrameRate != originalRate {
            session.configuration.targetFrameRate = originalRate
        }
        originalRate = nil
        timer = nil
        burst = nil
    }
}
