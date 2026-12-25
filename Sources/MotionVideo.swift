import Foundation
import QuartzCore
import Combine
import rootshellVNC

import NodeSSH
extension SSHConnection: MotionPipe {}

/// An optional video overlay. The authenticated VNC session owns the desktop,
/// cursor, keyboard, resize, clipboard and recovery for the entire connection.
@MainActor final class MotionVideo: ObservableObject {
    typealias Open = @MainActor @Sendable () async throws -> any MotionPipe
    private weak var session: VNCSession?
    private let port: UInt16
    private let open: Open
    private let overlay = CALayer()
    private var current: MotionPicture?
    private var display: MotionDisplay?
    private var attempt: UUID?
    private var stream: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var pipe: (any MotionPipe)?
    private var started = 0.0
    private var received = 0.0
    private var frames = 0
    private var bytes = 0
    @Published private(set) var status = "VNC"
    @Published private(set) var canRetry = false
    var statistics: String { "\(frames) decoded frames · \(bytes / 1024) KiB video" }

    init(session: VNCSession, port: UInt16, open: @escaping Open) {
        self.session = session
        self.port = port
        self.open = open
        overlay.isHidden = true
        overlay.isOpaque = true
        overlay.contentsGravity = .resize
        overlay.minificationFilter = .linear
    }

    deinit {
        stream?.cancel()
        watchdog?.cancel()
        if let pipe { Task { await pipe.close() } }
    }

    func update() {
        guard let session, session.connectionState.isConnected else { stop(); return }
        guard session.isDisplayVisible, session.framebufferWidth > 0, session.framebufferHeight > 0 else {
            stop(retainFailure: true)
            return
        }
        let size = MotionDisplay(port: port, width: session.framebufferWidth, height: session.framebufferHeight)
        guard !canRetry, size != display else { return }
        stop()
        guard (try? size.hello()) != nil else {
            fail("Unsupported screen size")
            return
        }
        let request = UUID()
        attempt = request
        display = size
        started = CACurrentMediaTime()
        received = 0
        frames = 0
        bytes = 0
        status = "VNC · Starting Linux video"
        stream = Task { [weak self, open, closing] in
            do {
                await closing?.value
                try Task.checkCancellation()
                let next = try await open()
                guard self?.attempt == request, !Task.isCancelled else { await next.close(); return }
                self?.pipe = next
                self?.started = CACurrentMediaTime()
                try await MotionReader.receive(next, display: size) { [weak self] picture, count in
                    guard let self, self.attempt == request, let session = self.session,
                          session.connectionState.isConnected, session.isDisplayVisible,
                          session.framebufferWidth == size.width, session.framebufferHeight == size.height else {
                        throw MotionError.inactive
                    }
                    self.received = CACurrentMediaTime()
                    if picture != nil { self.frames += 1; self.bytes += count }
                    self.show(picture)
                }
            } catch {
                guard self?.attempt == request else { return }
                switch error {
                case MotionError.hardware: self?.fail("Hardware decoder unavailable")
                case MotionError.mismatch: self?.fail("Shared display does not match")
                case is MotionError: self?.fail("Invalid video stream")
                default: self?.fail("Check the Linux helper and shared display")
                }
            }
        }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, self.attempt == request else { return }
                let now = CACurrentMediaTime()
                if self.received == 0 {
                    // Bound opening and first capture independently. Resolving the
                    // PipeWire serial may take three seconds before capture begins.
                    let limit: Double = self.pipe == nil ? 8 : 10
                    if now - self.started > limit { self.fail("No initial video frame"); return }
                } else if now - self.received > 30 {
                    self.fail("Video connection timed out")
                    return
                } else if self.current != nil && now - self.received > 0.45 {
                    self.show(nil)
                }
            }
        }
    }

    func retry() {
        guard canRetry else { return }
        stop()
        update()
    }

    private func fail(_ reason: String) {
        stop()
        canRetry = true
        status = "VNC · " + reason
    }

    func stop(retainFailure: Bool = false) {
        attempt = nil
        display = nil
        stream?.cancel()
        stream = nil
        watchdog?.cancel()
        watchdog = nil
        if let pipe {
            closing = Task { await pipe.close() }
            self.pipe = nil
        }
        if current != nil { show(nil) }
        if !retainFailure || !canRetry {
            canRetry = false
            status = "VNC"
        }
    }

    private func show(_ picture: MotionPicture?) {
        guard let session else { return }
        let visible = picture != nil
        if visible != (current != nil) {
            session.setAuxiliaryVideoActive(visible)
            status = visible ? "Hardware H.264 over SSH" : "VNC · Video ready"
        }
        // Use the renderer's existing, aspect-fitted bounds. The container is
        // moved between canvases by AppKit during full screen transitions.
        let parent = session.standardFramebufferRenderer.containerLayer
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let picture {
            if overlay.superlayer !== parent { parent.addSublayer(overlay) }
            overlay.frame = parent.bounds
            overlay.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            overlay.contents = picture.surface
            overlay.isHidden = false
        } else {
            overlay.isHidden = true
            overlay.contents = nil
            overlay.removeFromSuperlayer()
        }
        current = picture
        CATransaction.commit()
    }
}
