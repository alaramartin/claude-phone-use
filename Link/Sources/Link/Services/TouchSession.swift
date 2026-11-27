import Foundation

/// Input to the device: touch, typing and buttons through its HID services, with the screen stream
/// running while it happens when the device needs one before it takes host touches.
public final class TouchSession {
    public enum Route: String {
        case universalHID = "universalhid"
        case indigo
    }

    public let route: Route
    public let stream: ScreenStream?
    private let universal: UniversalHIDService?
    private let indigo: IndigoHIDService?
    private let connections: [RemoteXPCConnection]

    private init(route: Route, stream: ScreenStream?, universal: UniversalHIDService?, indigo: IndigoHIDService?, connections: [RemoteXPCConnection]) {
        self.route = route
        self.stream = stream
        self.universal = universal
        self.indigo = indigo
        self.connections = connections
    }

    /// Opens the HID service for `route`, starting a screen stream first when `bind` is given.
    public static func open(session: RSDSession, deviceAddress: String, dial: @escaping DeviceDialer, route: Route = .universalHID,
                            bind: DatagramBinder? = nil, settle: Double = 0.5, log: ((String) -> Void)? = nil) async throws -> TouchSession {
        var stream: ScreenStream?
        if let bind {
            stream = try await ScreenStream.start(session: session, deviceAddress: deviceAddress, dial: dial, bind: bind, log: log)
            let flowing = await stream!.waitForPackets(timeout: 5)
            log?(flowing ? "screen stream is sending" : "no RTP from the screen stream after 5 s")
            try await Task.sleep(nanoseconds: UInt64(settle * 1e9))
        }
        do {
            switch route {
            case .universalHID:
                let c = try await DeviceService.connect(named: UniversalHIDService.serviceName, in: session.info, dial: dial, log: log)
                return TouchSession(route: route, stream: stream, universal: UniversalHIDService(connection: c), indigo: nil, connections: [c])
            case .indigo:
                let c = try await DeviceService.connect(named: IndigoHIDService.serviceName, in: session.info, dial: dial, log: log)
                return TouchSession(route: route, stream: stream, universal: nil, indigo: IndigoHIDService(connection: c), connections: [c])
            }
        } catch {
            await stream?.stop()
            throw error
        }
    }

    /// Opens a session over the userspace tunnel: TCP to the device's services and, with
    /// `withStream`, the screen stream's UDP on the same stack.
    public static func open(session: RSDSession, tunnel: Tunnel, device: IPv6Address, route: Route = .universalHID,
                            withStream: Bool, log: ((String) -> Void)? = nil) async throws -> TouchSession {
        let net = tunnel.net
        let dial: DeviceDialer = { port in try await net.connect(to: device, port: port) }
        return try await open(session: session, deviceAddress: device.description, dial: dial, route: route,
                              bind: withStream ? TunnelDatagramSocket.binder(net: net, device: device) : nil, log: log)
    }

    public func tap(x: Double, y: Double, serviceID: UInt64 = UniversalHIDService.mainTouchscreenID) async throws {
        if let universal { try await universal.tap(x: x, y: y, serviceID: serviceID) }
        if let indigo { try await indigo.tap(x: x, y: y) }
    }

    public func swipe(from a: (Double, Double), to b: (Double, Double), duration: Double = 0.3) async throws {
        if let universal { try await universal.swipe(from: a, to: b, duration: duration) }
        if let indigo {
            try await indigo.connection.send(IndigoHIDService.digitizerMessage(x: a.0, y: a.1, phase: .down), wantingReply: false)
            for i in 1...10 {
                let t = Double(i) / 10
                try await Task.sleep(nanoseconds: UInt64(duration / 10 * 1e9))
                try await indigo.connection.send(IndigoHIDService.digitizerMessage(x: a.0 + (b.0 - a.0) * t, y: a.1 + (b.1 - a.1) * t, phase: .moved), wantingReply: false)
            }
            try await indigo.connection.send(IndigoHIDService.digitizerMessage(x: b.0, y: b.1, phase: .up), wantingReply: false)
        }
    }

    /// Types through the universal HID keyboard. Returns the characters with no key.
    @discardableResult
    public func type(_ text: String, serviceID: UInt64? = nil) async throws -> [Character] {
        guard let universal else { throw CoreDeviceError.featureNotListed(UniversalHIDService.feature) }
        var target = serviceID
        if target == nil { target = (try? await universal.connectedServices())?.first(where: \.isKeyboard)?.serviceID }
        return try await universal.type(text, serviceID: target ?? UniversalHIDService.keyboardID)
    }

    /// Stream statistics while it runs, for the log.
    public func streamCounts() async -> MediaStreamReceiver.Counts? {
        await stream?.receiver.counts
    }

    public func close() async {
        try? await Task.sleep(nanoseconds: 200_000_000)
        for c in connections { await c.close() }
        await stream?.stop()
    }
}
