import Foundation

private enum Pending<T: Sendable>: Sendable {
    case waiting
    case done(Result<T, FridgeError>)
}

public actor FridgeConnection {
    public nonisolated let events: AsyncStream<FridgeEvent>

    private let transport: BLETransport
    private let reassembler = FrameReassembler()
    private let eventContinuation: AsyncStream<FridgeEvent>.Continuation
    private let commandTimeout: Duration
    private var pollInterval: Duration = .seconds(2)

    private var pollTask: Task<Void, Never>?
    private var lastStatus: FridgeStatus?
    private var isConnected = false

    private var waitingForBind = false
    private var waitingForQuery = false
    private var waitingForSet = false

    private struct ZoneTargetRequest: Sendable {
        var zone: Int
        var requested: Int8
        var awaitingReadback: Bool
    }

    private var zoneTargetRequests: [UUID: ZoneTargetRequest] = [:]

    private var bindWaiters: [UUID: Pending<Void>] = [:]
    private var queryWaiters: [UUID: Pending<FridgeStatus>] = [:]
    private var setWaiters: [UUID: Pending<FridgeStatus>] = [:]
    private var zoneTargetWaiters: [UUID: Pending<Int8>] = [:]

    public init(transport: BLETransport, commandTimeout: Duration = .seconds(5)) {
        self.transport = transport
        self.commandTimeout = commandTimeout

        var continuation: AsyncStream<FridgeEvent>.Continuation!
        events = AsyncStream { continuation = $0 }
        eventContinuation = continuation!

        Task { await self.listenToTransport() }
    }

    deinit {
        pollTask?.cancel()
        eventContinuation.finish()
    }

    public func startScanning() async {
        await transport.startScanning()
    }

    public func stopScanning() async {
        await transport.stopScanning()
    }

    public func connect(to id: UUID) async {
        do {
            try await transport.connect(to: id)
            // Asking CoreBluetooth to connect returns immediately; the link is only
            // usable once the peripheral is connected AND its characteristics are
            // discovered. On real hardware that takes a second or two, so callers
            // must not be handed back a connection that cannot yet be written to.
            try await waitUntilConnected()
        } catch {
            emit(.connectionState(.disconnected))
        }
    }

    /// Waits for the transport to report a usable connection.
    public func waitUntilConnected(timeout: Duration = .seconds(20)) async throws {
        if isConnected { return }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if isConnected { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw FridgeError.timeout
    }

    /// Binding needs a long window: the fridge only acknowledges after the user
    /// physically presses SET on the unit, which happens after this command goes out.
    public static let bindTimeout: Duration = .seconds(30)

    public func bind() async throws {
        try await waitUntilConnected()
        try await withTimeout(Self.bindTimeout) { try await self.performBind() }
    }

    public func refresh() async {
        guard isConnected else { return }
        do {
            _ = try await sendQuery()
        } catch {
            // Timeouts are surfaced only on throwing command paths.
        }
    }

    public func setZoneTarget(zone: Int, temperature: Int8) async throws -> Int8 {
        try ensureConnected()
        guard zone == 1 || zone == 2 else {
            throw FridgeError.invalidZone
        }

        return try await withTimeout {
            try await self.performSetZoneTarget(zone: zone, temperature: temperature)
        }
    }

    public func apply(_ mutate: (inout FridgeStatus) -> Void) async throws -> FridgeStatus {
        try ensureConnected()

        var baseline = try await sendQuery()
        overlayPendingZoneTargets(into: &baseline)

        var updated = baseline
        mutate(&updated)

        return try await withTimeout { try await self.performSet(updated) }
    }

    private func overlayPendingZoneTargets(into status: inout FridgeStatus) {
        for request in zoneTargetRequests.values {
            switch request.zone {
            case 1:
                status.zone1.targetTemperature = request.requested
            case 2 where status.zone2 != nil:
                status.zone2?.targetTemperature = request.requested
            default:
                break
            }
        }
    }

    /// Live readings while the user is watching; slow when backgrounded to save power.
    public func setPollInterval(_ interval: Duration) {
        pollInterval = interval
    }

    public func disconnect() async {
        pollTask?.cancel()
        pollTask = nil
        isConnected = false
        await transport.disconnect()
    }

    // MARK: - Command performers

    private func performBind() async throws {
        let token = UUID()
        bindWaiters[token] = .waiting
        waitingForBind = true
        defer {
            bindWaiters.removeValue(forKey: token)
            if bindWaiters.isEmpty { waitingForBind = false }
        }

        try await transport.write(FrameCodec.encodeBind())
        _ = try await waitForBind(token: token)
    }

    private func performSetZoneTarget(zone: Int, temperature: Int8) async throws -> Int8 {
        let token = UUID()
        zoneTargetWaiters[token] = .waiting
        zoneTargetRequests[token] = ZoneTargetRequest(zone: zone, requested: temperature, awaitingReadback: false)
        defer {
            zoneTargetWaiters.removeValue(forKey: token)
            zoneTargetRequests.removeValue(forKey: token)
        }

        try await transport.write(FrameCodec.encodeSetZoneTarget(zone: zone, temperature: temperature))
        return try await waitForZoneTarget(token: token)
    }

    private func performSet(_ status: FridgeStatus) async throws -> FridgeStatus {
        let token = UUID()
        setWaiters[token] = .waiting
        waitingForSet = true
        defer {
            setWaiters.removeValue(forKey: token)
            if setWaiters.isEmpty { waitingForSet = false }
        }

        try await transport.write(FrameCodec.encodeSet(status))
        return try await waitForSet(token: token)
    }

    private func sendQuery() async throws -> FridgeStatus {
        try await withTimeout { try await self.performQuery() }
    }

    private func performQuery() async throws -> FridgeStatus {
        let token = UUID()
        queryWaiters[token] = .waiting
        waitingForQuery = true
        defer {
            queryWaiters.removeValue(forKey: token)
            if queryWaiters.isEmpty { waitingForQuery = false }
        }

        try await transport.write(FrameCodec.encodeQuery())
        return try await waitForQuery(token: token)
    }

    // MARK: - Wait helpers

    private func waitForBind(token: UUID) async throws {
        let clock = ContinuousClock()
        // Matches Self.bindTimeout: the user must physically press SET on the fridge
        // after this command goes out, so the short command timeout does not apply.
        let deadline = clock.now + Self.bindTimeout
        while clock.now < deadline {
            switch bindWaiters[token] {
            case let .done(result):
                return try result.get()
            case .waiting, nil:
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        bindWaiters.removeValue(forKey: token)
        throw FridgeError.timeout
    }

    private func waitForQuery(token: UUID) async throws -> FridgeStatus {
        let clock = ContinuousClock()
        let deadline = clock.now + commandTimeout
        while clock.now < deadline {
            switch queryWaiters[token] {
            case let .done(result):
                return try result.get()
            case .waiting, nil:
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        queryWaiters.removeValue(forKey: token)
        throw FridgeError.timeout
    }

    private func waitForSet(token: UUID) async throws -> FridgeStatus {
        let clock = ContinuousClock()
        let deadline = clock.now + commandTimeout
        while clock.now < deadline {
            switch setWaiters[token] {
            case let .done(result):
                return try result.get()
            case .waiting, nil:
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        setWaiters.removeValue(forKey: token)
        throw FridgeError.timeout
    }

    private func waitForZoneTarget(token: UUID) async throws -> Int8 {
        let clock = ContinuousClock()
        let deadline = clock.now + commandTimeout
        while clock.now < deadline {
            switch zoneTargetWaiters[token] {
            case let .done(result):
                return try result.get()
            case .waiting, nil:
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        zoneTargetWaiters.removeValue(forKey: token)
        throw FridgeError.timeout
    }

    private func fulfillBindWaiters(with result: Result<Void, FridgeError>) {
        fulfill(waiters: &bindWaiters, with: result)
        waitingForBind = false
    }

    private func fulfillQueryWaiters(with result: Result<FridgeStatus, FridgeError>) {
        fulfill(waiters: &queryWaiters, with: result)
        waitingForQuery = false
    }

    private func fulfillSetWaiters(with result: Result<FridgeStatus, FridgeError>) {
        fulfill(waiters: &setWaiters, with: result)
        waitingForSet = false
    }

    private func fulfillZoneTargetWaiter(token: UUID, with result: Result<Int8, FridgeError>) {
        guard case .waiting = zoneTargetWaiters[token] else { return }
        zoneTargetWaiters[token] = .done(result)
    }

    private func fulfillAllZoneTargetWaiters(with result: Result<Int8, FridgeError>) {
        fulfill(waiters: &zoneTargetWaiters, with: result)
        zoneTargetRequests.removeAll()
    }

    private func fulfill<T: Sendable>(
        waiters: inout [UUID: Pending<T>],
        with result: Result<T, FridgeError>
    ) {
        for token in waiters.keys {
            if case .waiting = waiters[token] {
                waiters[token] = .done(result)
            }
        }
    }

    private func failAllPendingWaiters() {
        fulfillBindWaiters(with: .failure(.disconnected))
        fulfillQueryWaiters(with: .failure(.disconnected))
        fulfillSetWaiters(with: .failure(.disconnected))
        fulfillAllZoneTargetWaiters(with: .failure(.disconnected))
    }

    // MARK: - Transport loop

    private func listenToTransport() async {
        let stream = await transport.events
        for await event in stream {
            handleTransportEvent(event)
        }
    }

    private func handleTransportEvent(_ event: BLETransportEvent) {
        switch event {
        case let .discovered(advertisement):
            emit(.discovered(advertisement))
        case let .connectionState(state):
            handleConnectionState(state)
        case let .notification(data):
            handleNotification(data)
        }
    }

    private func handleConnectionState(_ state: ConnectionState) {
        switch state {
        case .connected:
            isConnected = true
            emit(.connectionState(.connected))
            startPolling()
            Task { await refresh() }
        case .connecting:
            emit(.connectionState(.connecting))
        case .reconnecting:
            emit(.connectionState(.reconnecting))
        case .disconnected:
            isConnected = false
            pollTask?.cancel()
            pollTask = nil
            failAllPendingWaiters()
            emit(.connectionState(.disconnected))
        }
    }

    private func handleNotification(_ data: [UInt8]) {
        let packets = reassembler.feed(data)
        for packet in packets {
            guard let payload = FrameCodec.extractPayload(packet),
                  let notification = FrameCodec.decodeNotification(payload)
            else {
                continue
            }
            dispatchNotification(notification)
        }
    }

    private func dispatchNotification(_ notification: FridgeNotification) {
        switch notification {
        case .bind:
            emit(.bindConfirmed)
            fulfillBindWaiters(with: .success(()))
        case let .status(status, echoOf: command):
            lastStatus = status
            emit(.status(status))
            switch command {
            case .query:
                fulfillQueryWaiters(with: .success(status))
                completeZoneTargetIfNeeded(status: status)
            case .set:
                fulfillSetWaiters(with: .success(status))
            default:
                break
            }
        case let .zoneTargetAck(zone: zone, temp: temp):
            handleZoneTargetAck(zone: zone, temp: temp)
        }
    }

    private func handleZoneTargetAck(zone: Int, temp: Int8) {
        var needsReadback = false

        for (token, request) in zoneTargetRequests where request.zone == zone {
            if temp != request.requested {
                fulfillZoneTargetWaiter(token: token, with: .success(temp))
                zoneTargetRequests.removeValue(forKey: token)
            } else {
                zoneTargetRequests[token] = ZoneTargetRequest(
                    zone: request.zone,
                    requested: request.requested,
                    awaitingReadback: true
                )
                needsReadback = true
            }
        }

        guard needsReadback else { return }
        Task { try? await self.sendQuery() }
    }

    private func completeZoneTargetIfNeeded(status: FridgeStatus) {
        for (token, request) in zoneTargetRequests where request.awaitingReadback {
            let readback: Int8?
            switch request.zone {
            case 1:
                readback = status.zone1.targetTemperature
            case 2:
                readback = status.zone2?.targetTemperature
            default:
                readback = nil
            }

            guard let readback else { continue }
            fulfillZoneTargetWaiter(token: token, with: .success(readback))
            zoneTargetRequests.removeValue(forKey: token)
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = await self?.pollInterval ?? .seconds(2)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                guard let self else { return }
                await self.refresh()
            }
        }
    }

    private func emit(_ event: FridgeEvent) {
        eventContinuation.yield(event)
    }

    private func ensureConnected() throws {
        guard isConnected else {
            throw FridgeError.notConnected
        }
    }

    private func withTimeout<T: Sendable>(
        _ timeoutOverride: Duration? = nil,
        _ operation: @Sendable @escaping () async throws -> T
    ) async throws -> T {
        let timeout = timeoutOverride ?? commandTimeout
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw FridgeError.timeout
            }

            guard let result = try await group.next() else {
                throw FridgeError.timeout
            }
            group.cancelAll()
            return result
        }
    }
}