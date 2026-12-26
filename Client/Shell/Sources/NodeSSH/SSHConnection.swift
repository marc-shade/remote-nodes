import Foundation
import NIOCore
import NIOPosix
import NIOSSH

private enum StreamPurpose: Sendable {
    case primary(SSHChannelPurpose)
    case video
}

/// One demand-driven child stream. Only the primary stream owns the transport.
public final class SSHConnection: @unchecked Sendable {
    public typealias VerifyHost = @Sendable (SSHHostKey) async throws -> Void
    private let lock = NSLock()
    private var parent: Channel?
    private var child: Channel?
    private var purpose: StreamPurpose?
    private weak var video: SSHConnection?
    private var failure: SSHFailure?
    private var ready: CheckedContinuation<Void, Error>?
    // Keep incoming NIO slices until consumed. Do not rebuild the entire
    // unread tail each time the protocol asks for a one-byte field.
    private var incoming = CircularBuffer<ByteBuffer>(initialCapacity: 4)
    private var bufferedBytes = 0
    private var pending: (Int, CheckedContinuation<Data, Error>)?
    private var disconnected: (@Sendable (SSHFailure) -> Void)?
    private var lastReceive: UInt64 = 0

    public init() {}
    deinit { close() }

    public var lastReceiveUptimeNanoseconds: UInt64 { lock.withLock { lastReceive } }
    public var localIP: String? { lock.withLock { parent?.localAddress?.ipAddress } }
    public var peerIP: String? { lock.withLock { parent?.remoteAddress?.ipAddress } }

    public func onDisconnect(_ callback: (@Sendable (SSHFailure) -> Void)?) {
        let ended = lock.withLock {
            if failure == nil { disconnected = callback }
            return failure
        }
        if let ended, ended != .closed { callback?(ended) }
    }

    public func connect(to address: SSHEndpoint, method: SSHMethod, purpose: SSHChannelPurpose,
                        localAddress: String? = nil,
                        dialFailed: (@Sendable () -> Void)? = nil,
                        verifyHost: @escaping VerifyHost) async throws {
        try lock.withLock {
            guard self.purpose == nil, failure == nil else { throw SSHFailure.closed }
            if case .desktop(let port) = purpose, port == 0 { throw SSHFailure.endpoint }
            self.purpose = .primary(purpose)
        }
        try await withTaskCancellationHandler {
            let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .connectTimeout(.seconds(12))
                .channelOption(ChannelOptions.socketOption(.tcp_nodelay), value: 1)
                .channelInitializer { [weak self] channel in
                    channel.eventLoop.makeCompletedFuture {
                        guard let self else { throw SSHFailure.closed }
                        let auth = SignIn(account: address.account, method: method, check: verifyHost, owner: self)
                        let handler = NIOSSHHandler(role: .client(.init(userAuthDelegate: auth, serverAuthDelegate: auth)),
                            allocator: channel.allocator, inboundChildChannelInitializer: nil)
                        try channel.pipeline.syncOperations.addHandler(handler)
                        try channel.pipeline.syncOperations.addHandler(ConnectionEvents(owner: self))
                    }
                }
            let channel: Channel
            do {
                if let localAddress {
                    _ = try bootstrap.bind(to: SocketAddress(ipAddress: localAddress, port: 0))
                }
                channel = try await bootstrap.connect(host: address.host, port: Int(address.port)).get()
            }
            catch {
                if !Task.isCancelled, isRunning { dialFailed?() }
                let reason = lock.withLock { failure } ?? ((error as? ChannelError) == .connectTimeout(.seconds(12)) ? .timeout : .disconnected)
                finish(reason)
                throw reason
            }
            try await openStream(over: channel, purpose: .primary(purpose), timeout: .seconds(90))
        } onCancel: { self.close() }
    }

    /// Start the fixed video companion on this desktop's authenticated SSH
    /// transport. The caller keeps the desktop open for the lifetime of the video.
    public func openVideoChannel() async throws -> SSHConnection {
        let stream = SSHConnection()
        stream.purpose = .video
        let transport = try lock.withLock {
            guard failure == nil, child?.isActive == true else { throw SSHFailure.closed }
            guard case .primary(.desktop) = purpose, let parent, parent.isActive,
                  video?.isRunning != true else { throw SSHFailure.unsupported }
            video = stream
            return parent
        }
        return try await withTaskCancellationHandler {
            try await stream.openStream(over: transport, purpose: .video, timeout: .seconds(5))
            guard !Task.isCancelled, stream.isRunning else { throw SSHFailure.closed }
            return stream
        } onCancel: { stream.close() }
    }

    private var isRunning: Bool { lock.withLock { failure == nil } }

    private func openStream(over channel: Channel, purpose: StreamPurpose, timeout: TimeAmount) async throws {
        let limit = channel.eventLoop.scheduleTask(in: timeout) { [weak self] in
            self?.finish(.timeout)
        }
        defer { limit.cancel() }
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            let stopped = lock.withLock {
                if failure == nil {
                    if case .primary = purpose { parent = channel }
                    ready = reply
                }
                return failure
            }
            if let stopped {
                if case .primary = purpose { channel.close(promise: nil) }
                reply.resume(throwing: stopped)
                return
            }
            channel.eventLoop.execute { [weak self] in
                guard let self, self.isRunning else { return }
                guard channel.isActive else { self.finish(.disconnected); return }
                do {
                    let client = try channel.pipeline.syncOperations.handler(type: NIOSSHHandler.self)
                    let type: SSHChannelType
                    switch purpose {
                    case .primary(.shell), .video: type = .session
                    case .primary(.desktop(let port)):
                        guard let local = channel.localAddress else { throw SSHFailure.disconnected }
                        type = .directTCPIP(.init(targetHost: "127.0.0.1", targetPort: Int(port), originatorAddress: local))
                    }
                    let opened = channel.eventLoop.makePromise(of: Channel.self)
                    opened.futureResult.whenFailure { [weak self] error in
                        self?.finish(error as? SSHFailure ?? .unsupported)
                    }
                    client.createChannel(opened, channelType: type) { [weak self] child, actual in
                        guard let self, self.isRunning, actual == type else {
                            return child.eventLoop.makeFailedFuture(SSHFailure.closed)
                        }
                        return child.setOption(ChannelOptions.autoRead, value: false).flatMapThrowing {
                            try child.pipeline.syncOperations.addHandler(StreamEvents(owner: self, purpose: purpose))
                        }
                    }
                } catch { self.finish(error as? SSHFailure ?? .disconnected) }
            }
        }
    }

    // Retain the session before exec so a timeout or cancellation can close it
    // even if the server never acknowledges the command.
    fileprivate func beginExec(_ stream: Channel) -> Bool {
        lock.withLock {
            guard failure == nil, ready != nil else { return false }
            child = stream
            return true
        }
    }

    fileprivate var needsRead: Bool { lock.withLock { pending != nil } }

    fileprivate func connected(_ stream: Channel) {
        let reply = lock.withLock {
            guard failure == nil, let reply = ready else { return nil as CheckedContinuation<Void, Error>? }
            ready = nil
            child = stream
            return reply
        }
        if let reply { reply.resume() } else { stream.close(promise: nil) }
    }

    fileprivate func finish(_ reason: SSHFailure) {
        lock.lock()
        guard failure == nil else { lock.unlock(); return }
        failure = reason
        let socket = parent, stream = child, start = ready, wait = pending, notify = disconnected
        let companion = video
        video = nil
        parent = nil
        child = nil
        ready = nil
        pending = nil
        disconnected = nil
        if reason == .closed {
            incoming.removeAll(keepingCapacity: false)
            bufferedBytes = 0
        }
        lock.unlock()
        companion?.finish(reason)
        start?.resume(throwing: reason)
        wait?.1.resume(throwing: reason)
        stream?.close(promise: nil)
        socket?.close(promise: nil)
        if reason != .closed { notify?(reason) }
    }

    public func close() { finish(.closed) }

    private func take(_ limit: Int) -> Data {
        precondition(bufferedBytes > 0 && limit > 0)
        let index = incoming.startIndex
        let count = min(limit, incoming[index].readableBytes)
        let value = incoming[index].withUnsafeReadableBytes { Data($0.prefix(count)) }
        bufferedBytes -= count
        if count == incoming[index].readableBytes { incoming.removeFirst() }
        else { incoming[index].moveReaderIndex(forwardBy: count) }
        return value
    }

    fileprivate func append(_ buffer: ByteBuffer) {
        guard buffer.readableBytes > 0 else { return }
        lock.lock()
        guard failure == nil else { lock.unlock(); return }
        guard bufferedBytes + buffer.readableBytes <= 8 * 1024 * 1024, incoming.count < 4096 else {
            lock.unlock()
            finish(.slowClient)
            return
        }
        lastReceive = DispatchTime.now().uptimeNanoseconds
        incoming.append(buffer)
        bufferedBytes += buffer.readableBytes
        if let (limit, reply) = pending {
            pending = nil
            let data = take(limit)
            lock.unlock()
            reply.resume(returning: data)
        } else { lock.unlock() }
    }

    public func read(upTo limit: Int) async throws -> Data {
        guard limit > 0 else { return Data() }
        if Task.isCancelled { close(); throw SSHFailure.closed }
        if let immediate = lock.withLock({ bufferedBytes > 0 ? take(limit) : nil }) { return immediate }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                lock.lock()
                if bufferedBytes > 0 {
                    let data = take(limit)
                    lock.unlock()
                    reply.resume(returning: data)
                } else if failure == nil, pending == nil, let channel = child {
                    pending = (limit, reply)
                    lock.unlock()
                    channel.read()
                } else {
                    let error = failure ?? SSHFailure.closed
                    lock.unlock()
                    reply.resume(throwing: error)
                }
            }
        } onCancel: { self.close() }
    }

    public func read(exactly count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        var bytes = try await read(upTo: count)
        if bytes.count == count { return bytes }
        bytes.reserveCapacity(min(count, 512 * 1024))
        while bytes.count < count { bytes.append(try await read(upTo: count - bytes.count)) }
        return bytes
    }

    public func send(_ bytes: Data) async throws {
        guard !bytes.isEmpty else { return }
        guard let channel = lock.withLock({ child }) else { throw SSHFailure.closed }
        try await channel.writeAndFlush(SSHChannelData(type: .channel,
            data: .byteBuffer(channel.allocator.buffer(bytes: bytes)))).get()
    }

    public func resize(columns: Int, rows: Int) {
        guard let channel = lock.withLock({ () -> Channel? in
            guard case .primary(.shell) = purpose else { return nil }
            return child
        }) else { return }
        channel.triggerUserOutboundEvent(SSHChannelRequestEvent.WindowChangeRequest(
            terminalCharacterWidth: min(max(1, columns), 65535), terminalRowHeight: min(max(1, rows), 65535),
            terminalPixelWidth: 0, terminalPixelHeight: 0), promise: nil)
    }
}

/// NIOSSH invokes these delegates serially on the connection's event loop.
private final class SignIn: NIOSSHClientUserAuthenticationDelegate, NIOSSHClientServerAuthenticationDelegate {
    private let account: String
    private var method: SSHMethod?
    private let check: SSHConnection.VerifyHost
    private weak var owner: SSHConnection?

    init(account: String, method: SSHMethod, check: @escaping SSHConnection.VerifyHost, owner: SSHConnection) {
        self.account = account
        self.method = method
        self.check = check
        self.owner = owner
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise reply: EventLoopPromise<Void>) {
        let check = check
        Task { [weak owner] in
            do {
                guard owner != nil else { throw SSHFailure.closed }
                try await check(SSHHostKey(hostKey))
                reply.succeed(())
            } catch {
                let failure = error as? SSHFailure ?? .untrusted
                owner?.finish(failure)
                reply.fail(failure)
            }
        }
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                              nextChallengePromise reply: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        let offer: NIOSSHUserAuthenticationOffer.Offer
        switch method {
        case .password(let value)? where availableMethods.contains(.password):
            offer = .password(.init(password: value))
        case .deviceKey(let key)? where availableMethods.contains(.publicKey):
            offer = .privateKey(.init(privateKey: NIOSSHPrivateKey(ed25519Key: key)))
        default:
            let error: SSHFailure = method == nil ? .auth : .noAuth
            owner?.finish(error)
            reply.fail(error)
            return
        }
        method = nil
        reply.succeed(.init(username: account, serviceName: "", offer: offer))
    }
}

private final class ConnectionEvents: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    private weak var owner: SSHConnection?
    init(owner: SSHConnection) { self.owner = owner }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        owner?.finish(error as? SSHFailure ?? .disconnected)
        context.close(promise: nil)
    }
    func channelInactive(context: ChannelHandlerContext) {
        owner?.finish(.disconnected)
        context.fireChannelInactive()
    }
}

private final class StreamEvents: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private weak var owner: SSHConnection?
    private let purpose: StreamPurpose
    private enum Stage { case pty, start, ready }
    private var stage = Stage.pty
    init(owner: SSHConnection, purpose: StreamPurpose) { self.owner = owner; self.purpose = purpose }

    func channelActive(context: ChannelHandlerContext) {
        switch purpose {
        case .primary(.desktop):
            stage = .ready
            owner?.connected(context.channel)
        case .video:
            guard owner?.beginExec(context.channel) == true else { context.close(promise: nil); return }
            stage = .start
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(
                command: #"exec "$HOME/.local/bin/remote-nodes-video""#, wantReply: true), promise: nil)
        case .primary(.shell(let columns, let rows)):
            context.triggerUserOutboundEvent(SSHChannelRequestEvent.PseudoTerminalRequest(wantReply: true,
                term: "xterm-256color", terminalCharacterWidth: min(max(1, columns), 65535),
                terminalRowHeight: min(max(1, rows), 65535), terminalPixelWidth: 0, terminalPixelHeight: 0,
                terminalModes: .init([:])), promise: nil)
        }
        context.fireChannelActive()
    }
    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is ChannelSuccessEvent {
            switch stage {
            case .pty:
                stage = .start
                context.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true), promise: nil)
            case .start:
                stage = .ready
                owner?.connected(context.channel)
            case .ready: break
            }
        } else if event is ChannelFailureEvent {
            owner?.finish(.unsupported)
        } else {
            context.fireUserInboundEventTriggered(event)
        }
    }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = part.data else { owner?.finish(.unsupported); return }
        if part.type != .channel {
            switch purpose {
            case .primary(.shell): break
            case .video where part.type == .stdErr: return
            default: owner?.finish(.unsupported); return
            }
        }
        owner?.append(buffer)
    }
    func channelReadComplete(context: ChannelHandlerContext) {
        // A read containing only stderr consumed NIO's demand, not the caller's.
        if case .video = purpose, owner?.needsRead == true { context.read() }
        context.fireChannelReadComplete()
    }
    func channelInactive(context: ChannelHandlerContext) {
        owner?.finish(.disconnected)
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        owner?.finish(error as? SSHFailure ?? .disconnected)
        context.close(promise: nil)
    }
}
