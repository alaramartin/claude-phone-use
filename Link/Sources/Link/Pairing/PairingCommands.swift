import Foundation

/// linktool commands for the pairing, tunnel and stack layers.
public enum PairingCommands {
    public static func register() {
        Tool.commands["browse"] = browse
        Tool.commands["handshake"] = handshake
        Tool.commands["verify"] = verify
        Tool.commands["tunnel"] = tunnel
        Tool.commands["pair-usb"] = pairUSB
    }

    static func say(_ text: String) {
        print(text)
        fflush(stdout)
    }

    static func hostPort(_ arguments: [String], at index: Int) -> (String, UInt16)? {
        guard arguments.count > index + 1, let port = UInt16(arguments[index + 1]) else { return nil }
        return (arguments[index], port)
    }

    /// `browse`: lists the remote pairing and RSD services Bonjour sees.
    static func browse(_ arguments: [String]) async {
        for type in [Bonjour.remotePairing, Bonjour.remoteServiceDiscovery] {
            let found = await Bonjour.browse(type, seconds: 4)
            say("\(type): \(found.count) found")
            for item in found { say("  \(item)") }
        }
    }

    /// `handshake <host> <port>`: the opening request only. It changes nothing on the device.
    static func handshake(_ arguments: [String]) async {
        guard let (host, port) = hostPort(arguments, at: 0) else {
            say("usage: linktool handshake <host> <port>")
            return
        }
        do {
            let socket = try await SocketStream.connect(host: host, port: port)
            let transport = FramedTransport(socket)
            transport.log = { say($0) }
            let channel = ControlChannel(transport: transport)
            let reply = try await withTimeout(10, "handshake reply") { try await channel.handshake() }
            say("wireProtocolVersion \(reply.wireProtocolVersion.map(String.init) ?? "?"), minimum \(reply.minimumSupportedWireProtocolVersion.map(String.init) ?? "?")")
            for (key, value) in reply.deviceOptions.sorted(by: { $0.key < $1.key }) { say("  \(key): \(value)") }
            if let info = reply.peerDeviceInfo { say("peerDeviceInfo: \(info.jsonString(pretty: true))") }
            do {
                let next = try await withTimeout(3, "a further message") { try await transport.receive() }
                say("further message: \(next)")
            } catch {
                say("no further message within 3 s")
            }
            channel.close()
        } catch {
            say("handshake failed: \(error)")
        }
    }

    /// `verify <record> <host> <port>`: handshake and pair-verify with a pair record.
    static func verify(_ arguments: [String]) async {
        guard arguments.count == 3, let (host, port) = hostPort(arguments, at: 1) else {
            say("usage: linktool verify <record.plist> <host> <port>")
            return
        }
        do {
            let record = try PairRecord.load(URL(fileURLWithPath: arguments[0]))
            say("record: host \(record.hostIdentifier), device \(record.deviceIdentifier ?? "?")")
            let socket = try await SocketStream.connect(host: host, port: port)
            let channel = ControlChannel(transport: FramedTransport(socket))
            let reply = try await withTimeout(10, "handshake") { try await channel.handshake() }
            say("handshake: wire protocol \(reply.wireProtocolVersion.map(String.init) ?? "?")")
            let session = try await withTimeout(15, "pair-verify") { try await PairVerify.run(channel, record: record, log: say) }
            say("pair-verify succeeded; device \(session.deviceIdentifier ?? "?"), device signature \(session.deviceSignatureValid.map { $0 ? "valid" : "INVALID" } ?? "unchecked")")
            channel.close()
        } catch {
            say("verify failed: \(error)")
        }
    }

    /// `tunnel <record> <host> <port>`: opens the tunnel and lists RSD's services through it.
    static func tunnel(_ arguments: [String]) async {
        guard arguments.count == 3, let (host, port) = hostPort(arguments, at: 1) else {
            say("usage: linktool tunnel <record.plist> <host> <port>")
            return
        }
        do {
            let record = try PairRecord.load(URL(fileURLWithPath: arguments[0]))
            let opened = try await DeviceTunnel.open(host: host, port: port, record: record, log: say)
            opened.tunnel.log = { say($0) }
            say("connecting to RSD at [\(opened.tunnel.parameters.serverAddress)]:\(opened.tunnel.parameters.serverRSDPort) inside the tunnel")
            let rsd = try await opened.tunnel.connectRSD()
            say("TCP connected from \(rsd.local) to \(rsd.remote)")
            let info = try await RSDClient.discover(on: rsd)
            say("RSD lists \(info.services.count) services:")
            for service in info.services.sorted(by: { $0.name < $1.name }) { say("  \(service.port) \(service.name)") }
            opened.tunnel.close()
            opened.control.close()
        } catch {
            say("tunnel failed: \(error)")
        }
    }

    /// `pair-usb <out-record>`: makes our own pair record over the USB link. Shows Trust on the phone.
    static func pairUSB(_ arguments: [String]) async {
        guard arguments.count == 1 || arguments.count == 2 else {
            say("usage: linktool pair-usb <out-record.plist> [rsd-address%interface]")
            return
        }
        let givenRSD = arguments.count == 2 ? arguments[1] : nil
        let output = URL(fileURLWithPath: arguments[0])
        #if os(macOS)
        let hostName = (Host.current().localizedName ?? "Mac") + " Link"
        #else
        let hostName = ProcessInfo.processInfo.hostName + " Link"
        #endif
        say("""
            pair-usb will:
              1. \(givenRSD.map { "Use RSD at [\($0)]:\(RSDClient.port)" } ?? "Browse Bonjour for \(Bonjour.remoteServiceDiscovery) on the USB link") (the phone must be plugged in and unlocked).
              2. Connect to RSD on the phone's USB address (port \(RSDClient.port)) and read its service list.
              3. Connect to \(USBPairing.untrustedTunnelService) and send the remote pairing handshake.
              4. Try pair-verify with a fresh identity, which the phone refuses; this is what other hosts do first.
              5. Send pair-setup M1 as "\(hostName)". The phone shows Trust This Computer: tap Trust and enter the passcode.
              6. Finish SRP (code 000000) and exchange Ed25519 keys (M3 to M6).
              7. Save the record (host identifier, host Ed25519 private key, device identifier and key) to \(output.path).
              8. Open the service again and pair-verify with the new record to check it.
            Nothing else on the phone changes. Type yes to go on:
            """)
        guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
            say("stopped; nothing was sent")
            return
        }
        if FileManager.default.fileExists(atPath: output.path) {
            say("\(output.path) exists; give a new path")
            return
        }
        do {
            let rsd: USBPairing.RSDLink
            let host: String
            if let givenRSD {
                let stream = try await BSDStream.connect(host: givenRSD, port: RSDClient.port)
                rsd = try await USBPairing.openRSD(on: stream, log: say)
                host = givenRSD
            } else {
                let found = await USBPairing.findRSD()
                guard let target = found.first(where: { !$0.interfaces.contains("en0") }) ?? found.first else {
                    say("no \(Bonjour.remoteServiceDiscovery) service found; is the phone plugged in and unlocked? "
                        + "The RSD address can also be given: linktool pair-usb <out> <fe80::...%enX>")
                    return
                }
                say("found: \(found.map(\.description).joined(separator: "; ")); using \(target)")
                (rsd, host) = try await USBPairing.openRSD(target, log: say)
            }
            say("device: \(rsd.info.properties["ProductType"].map { "\($0)" } ?? "?") \(rsd.info.properties["OSVersion"].map { "\($0)" } ?? "")")
            let link = try await USBPairing.openService(rsd: rsd, host: host, log: say)
            let result = try await USBPairing.pair(link, hostName: hostName, log: say)
            try result.record.save(output)
            say("saved \(output.path): host \(result.record.hostIdentifier), device \(result.record.deviceIdentifier ?? "?"), device signature \(result.deviceSignatureValid ? "valid" : "INVALID")")
            if let info = result.deviceInfo { say("device info: \(info)") }
            link.channel.close()

            let check = try await USBPairing.openService(rsd: rsd, host: host, log: say)
            let session = try await withTimeout(15, "pair-verify") { try await PairVerify.run(check.channel, record: result.record, log: say) }
            say("pair-verify with the new record succeeded; device signature \(session.deviceSignatureValid.map { $0 ? "valid" : "INVALID" } ?? "unchecked")")
            await check.close()
        } catch {
            say("pair-usb failed: \(error)")
        }
    }
}
