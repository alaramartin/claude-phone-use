import Foundation

public enum TCPError: Error, Equatable, CustomStringConvertible {
    case refused
    case reset
    case timedOut
    case closed
    case noRoute

    public var description: String {
        switch self {
        case .refused: return "connection refused"
        case .reset: return "connection reset by peer"
        case .timedOut: return "connection timed out"
        case .closed: return "connection closed"
        case .noRoute: return "no free local port"
        }
    }
}

public struct TCPEndpoint: Hashable, CustomStringConvertible {
    public var address: IPv6Address
    public var port: UInt16

    public init(_ address: IPv6Address, _ port: UInt16) {
        self.address = address
        self.port = port
    }

    public var description: String { "[\(address)]:\(port)" }
}

/// One TCP connection's state (RFC 9293), driven by the stack with explicit times.
public final class TCPConnection {
    public enum State: String {
        case closed, listen, synSent, synReceived, established, finWait1, finWait2, closeWait, closing, lastAck, timeWait
    }

    public let local: TCPEndpoint
    public let remote: TCPEndpoint
    public private(set) var state: State
    public private(set) var error: TCPError?

    let mss: Int
    let receiveCapacity: Int
    let sendCapacity: Int
    var peerMSS = 1220

    // Send side. `sendBuffer[0]` is the byte at `sndUna` once the SYN is acknowledged.
    let iss: UInt32
    var sndUna: UInt32
    var sndNxt: UInt32
    var sndWnd: UInt32 = 0
    var sndWl1: UInt32 = 0
    var sndWl2: UInt32 = 0
    var sndMax: UInt32
    var sendBuffer = Data()
    var finQueued = false
    var finSequence: UInt32?
    var finAcked = false
    var synAcked = false

    // Receive side.
    var irs: UInt32 = 0
    var rcvNxt: UInt32 = 0
    var receiveBuffer = Data()
    var outOfOrder: [UInt32: Data] = [:]
    var outOfOrderFin: UInt32?
    public private(set) var peerClosed = false
    var advertisedWindow: Int = 0

    // Timers and congestion control.
    var rto: Double = 1.0
    var srtt: Double?
    var rttvar: Double = 0
    var rttProbe: (sequence: UInt32, sent: Double)?
    var retransmitAt: Double?
    var retries = 0
    var timeWaitUntil: Double?
    var duplicateAcks = 0
    var cwnd: Int
    var ssthresh = Int.max
    var ackNeeded = false
    var synNeeded = false

    public static let maxRetries = 10
    public static let timeWaitDuration: Double = 2.0

    init(local: TCPEndpoint, remote: TCPEndpoint, mss: Int, receiveCapacity: Int, sendCapacity: Int, state: State, iss: UInt32) {
        self.local = local
        self.remote = remote
        self.mss = mss
        self.receiveCapacity = receiveCapacity
        self.sendCapacity = sendCapacity
        self.state = state
        self.iss = iss
        self.sndUna = iss
        self.sndNxt = iss
        self.sndMax = iss
        self.cwnd = 10 * mss
    }

    var sendMSS: Int { max(64, min(mss, peerMSS)) }

    public var summary: String {
        "\(state) una \(sndUna &- iss) nxt \(sndNxt &- iss) max \(sndMax &- iss) wnd \(sndWnd) cwnd \(cwnd) "
            + "buffered \(sendBuffer.count) rcvNxt \(rcvNxt &- irs) ooo \(outOfOrder.count) rto \(rto) retries \(retries)"
            + (retransmitAt.map { " rtx at \($0)" } ?? "") + (error.map { " error \($0)" } ?? "")
    }

    var receiveWindow: Int { max(0, min(receiveCapacity, 65535) - receiveBuffer.count) }

    // MARK: App side

    public var readableCount: Int { receiveBuffer.count }
    public var sendSpace: Int { max(0, sendCapacity - sendBuffer.count) }
    public var isEstablished: Bool { state == .established || state == .closeWait }
    public var canWrite: Bool { (state == .established || state == .closeWait || state == .synSent || state == .synReceived) && !finQueued }

    func read(max: Int) -> Data {
        let out = Data(receiveBuffer.prefix(max))
        receiveBuffer = Data(receiveBuffer.dropFirst(out.count))
        if !out.isEmpty, advertisedWindow < sendMSS, receiveWindow >= min(receiveCapacity / 2, sendMSS) {
            ackNeeded = true
        }
        return out
    }

    func write(_ data: Data) -> Int {
        guard canWrite else { return 0 }
        let count = min(data.count, sendSpace)
        sendBuffer.append(data.prefix(count))
        return count
    }

    func close() {
        switch state {
        case .synSent, .listen:
            state = .closed
        case .synReceived, .established:
            finQueued = true
            state = .finWait1
        case .closeWait:
            finQueued = true
            state = .lastAck
        default:
            break
        }
    }

    func abort() -> TCPSegment? {
        defer {
            state = .closed
            if error == nil { error = .closed }
        }
        guard state != .closed, state != .listen, state != .synSent, state != .timeWait else { return nil }
        return TCPSegment(sourcePort: local.port, destinationPort: remote.port, sequence: sndNxt, acknowledgment: rcvNxt,
                          flags: [.rst, .ack], window: 0)
    }

    // MARK: Output

    private func segment(_ flags: TCPFlags, sequence: UInt32, payload: Data = Data(), mss: UInt16? = nil) -> TCPSegment {
        var allFlags = flags
        if state != .synSent || flags.contains(.ack) { allFlags.insert(.ack) }
        if state == .synSent && !synAcked && flags == [.syn] { allFlags = [.syn] }
        let window = receiveWindow
        advertisedWindow = window
        return TCPSegment(sourcePort: local.port, destinationPort: remote.port, sequence: sequence,
                          acknowledgment: allFlags.contains(.ack) ? rcvNxt : 0, flags: allFlags,
                          window: UInt16(min(window, 65535)), mss: mss, payload: payload)
    }

    func startConnect(now: Double) -> [TCPSegment] {
        sndNxt = iss &+ 1
        sndMax = sndNxt
        retransmitAt = now + rto
        rttProbe = (iss, now)
        return [segment([.syn], sequence: iss, mss: UInt16(mss))]
    }

    /// Segments to send now: data within the peer's window and the congestion window, a FIN once
    /// everything is sent, or an ACK when one is owed.
    func output(now: Double) -> [TCPSegment] {
        if state == .closed { return [] }
        var out: [TCPSegment] = []
        if synNeeded {
            synNeeded = false
            if state == .synSent {
                out.append(segment([.syn], sequence: iss, mss: UInt16(mss)))
            } else if state == .synReceived {
                out.append(segment([.syn, .ack], sequence: iss, mss: UInt16(mss)))
            }
            ackNeeded = false
        }
        guard synAcked else {
            if ackNeeded, state != .synSent {
                out.append(segment([.ack], sequence: sndNxt))
                ackNeeded = false
            }
            return out
        }

        while !finAcked {
            let sentOffset = Int(sndNxt &- sndUna)
            let finOut = sentOffset > sendBuffer.count
            let unsent = max(0, sendBuffer.count - sentOffset)
            let window = min(Int(sndWnd), cwnd)
            var usable = window - sentOffset
            if usable <= 0, sndWnd == 0, sentOffset == 0, unsent > 0 {
                usable = 1
            }
            if unsent > 0, usable > 0 {
                let count = min(sendMSS, usable, unsent)
                let start = sendBuffer.startIndex + sentOffset
                let payload = sendBuffer.subdata(in: start..<(start + count))
                var flags: TCPFlags = [.ack]
                let isLast = count == unsent
                if isLast { flags.insert(.psh) }
                if isLast, finQueued {
                    flags.insert(.fin)
                    finSequence = sndNxt &+ UInt32(count)
                }
                out.append(segment(flags, sequence: sndNxt, payload: payload))
                if rttProbe == nil, seqGE(sndNxt, sndMax) { rttProbe = (sndNxt, now) }
                sndNxt = sndNxt &+ UInt32(count) &+ (flags.contains(.fin) ? 1 : 0)
                if seqGT(sndNxt, sndMax) { sndMax = sndNxt }
                if retransmitAt == nil { retransmitAt = now + rto }
                ackNeeded = false
                continue
            }
            if unsent == 0, finQueued, !finOut {
                finSequence = sndNxt
                out.append(segment([.fin, .ack], sequence: sndNxt))
                sndNxt = sndNxt &+ 1
                if seqGT(sndNxt, sndMax) { sndMax = sndNxt }
                if retransmitAt == nil { retransmitAt = now + rto }
                ackNeeded = false
            }
            break
        }
        if ackNeeded {
            out.append(segment([.ack], sequence: sndNxt))
            ackNeeded = false
        }
        return out
    }

    // MARK: Timers

    func timer(now: Double) -> [TCPSegment] {
        if let until = timeWaitUntil, now >= until {
            state = .closed
            timeWaitUntil = nil
            return []
        }
        guard let deadline = retransmitAt, now >= deadline else { return [] }
        retries += 1
        if retries > TCPConnection.maxRetries {
            error = .timedOut
            state = .closed
            retransmitAt = nil
            return [TCPSegment(sourcePort: local.port, destinationPort: remote.port, sequence: sndNxt,
                               acknowledgment: rcvNxt, flags: [.rst, .ack], window: 0)]
        }
        rto = min(rto * 2, 30)
        rttProbe = nil
        retransmitAt = now + rto
        if state == .synSent || state == .synReceived {
            synNeeded = true
            return output(now: now)
        }
        ssthresh = max(Int(sndMax &- sndUna) / 2, 2 * sendMSS)
        cwnd = sendMSS
        sndNxt = sndUna
        return output(now: now)
    }

    var nextDeadline: Double? {
        [retransmitAt, timeWaitUntil].compactMap { $0 }.min()
    }

    // MARK: Input

    func handle(_ segment: TCPSegment, now: Double) -> [TCPSegment] {
        switch state {
        case .closed:
            return []
        case .listen:
            return []
        case .synSent:
            return handleSynSent(segment, now: now)
        default:
            return handleSynchronized(segment, now: now)
        }
    }

    func acceptSyn(_ segment: TCPSegment, now: Double) -> [TCPSegment] {
        irs = segment.sequence
        rcvNxt = segment.sequence &+ 1
        if let mss = segment.mss { peerMSS = Int(mss) }
        sndWnd = UInt32(segment.window)
        sndWl1 = segment.sequence
        sndWl2 = segment.acknowledgment
        state = .synReceived
        sndNxt = iss &+ 1
        sndMax = sndNxt
        retransmitAt = now + rto
        rttProbe = (iss, now)
        synNeeded = true
        return output(now: now)
    }

    private func handleSynSent(_ segment: TCPSegment, now: Double) -> [TCPSegment] {
        let flags = segment.flags
        if flags.contains(.ack) {
            if seqLE(segment.acknowledgment, iss) || seqGT(segment.acknowledgment, sndNxt) {
                if flags.contains(.rst) { return [] }
                return [TCPSegment(sourcePort: local.port, destinationPort: remote.port, sequence: segment.acknowledgment,
                                   acknowledgment: 0, flags: [.rst], window: 0)]
            }
        }
        if flags.contains(.rst) {
            if flags.contains(.ack) {
                error = .refused
                state = .closed
                retransmitAt = nil
            }
            return []
        }
        guard flags.contains(.syn) else { return [] }
        irs = segment.sequence
        rcvNxt = segment.sequence &+ 1
        if let mss = segment.mss { peerMSS = Int(mss) }
        if flags.contains(.ack) {
            sndUna = segment.acknowledgment
            synAcked = true
            sampleRTT(ack: segment.acknowledgment, now: now)
            retransmitAt = nil
            retries = 0
            sndWnd = UInt32(segment.window)
            sndWl1 = segment.sequence
            sndWl2 = segment.acknowledgment
            state = finQueued ? .finWait1 : .established
            ackNeeded = true
            return output(now: now)
        }
        state = .synReceived
        synNeeded = true
        return output(now: now)
    }

    private func handleSynchronized(_ segment: TCPSegment, now: Double) -> [TCPSegment] {
        let flags = segment.flags
        let window = UInt32(receiveWindow)
        let dataLength = UInt32(segment.payload.count) + (flags.contains(.fin) ? 1 : 0)
        let acceptable: Bool
        if dataLength == 0 {
            acceptable = window == 0
                ? segment.sequence == rcvNxt
                : seqLE(rcvNxt, segment.sequence) && seqLT(segment.sequence, rcvNxt &+ window)
        } else if window == 0 {
            acceptable = false
        } else {
            let last = segment.sequence &+ dataLength &- 1
            acceptable = (seqLE(rcvNxt, segment.sequence) && seqLT(segment.sequence, rcvNxt &+ window))
                || (seqLE(rcvNxt, last) && seqLT(last, rcvNxt &+ window))
        }

        if !acceptable {
            if flags.contains(.syn), state == .established || state == .closeWait, segment.sequence == irs {
                ackNeeded = true
                return output(now: now)
            }
            if flags.contains(.rst) { return [] }
            let old = dataLength == 0
                ? seqLT(segment.sequence, rcvNxt)
                : seqLE(segment.sequence &+ dataLength, rcvNxt)
            if old, flags.contains(.ack), !flags.contains(.syn), state != .synReceived {
                processAck(segment, now: now)
            }
            ackNeeded = true
            return output(now: now)
        }

        if flags.contains(.rst) {
            error = state == .synReceived ? .refused : .reset
            state = .closed
            retransmitAt = nil
            return []
        }

        if flags.contains(.syn) {
            error = .reset
            state = .closed
            retransmitAt = nil
            return [TCPSegment(sourcePort: local.port, destinationPort: remote.port, sequence: sndNxt,
                               acknowledgment: rcvNxt, flags: [.rst, .ack], window: 0)]
        }

        guard flags.contains(.ack) else { return [] }

        if state == .synReceived {
            guard seqLT(sndUna, segment.acknowledgment), seqLE(segment.acknowledgment, sndNxt) else {
                return [TCPSegment(sourcePort: local.port, destinationPort: remote.port, sequence: segment.acknowledgment,
                                   acknowledgment: 0, flags: [.rst], window: 0)]
            }
            state = finQueued ? .finWait1 : .established
        }

        processAck(segment, now: now)
        if state == .closed { return [] }

        if !segment.payload.isEmpty || flags.contains(.fin) {
            receive(segment, now: now)
        }
        return output(now: now)
    }

    private func processAck(_ segment: TCPSegment, now: Double) {
        let ack = segment.acknowledgment
        if seqGT(ack, sndMax) {
            ackNeeded = true
            return
        }
        if seqGT(ack, sndUna) {
            if !synAcked {
                synAcked = true
                sndUna = sndUna &+ 1
            }
            var acked = Int(ack &- sndUna)
            var finNowAcked = false
            if let fin = finSequence, !finAcked, seqGT(ack, fin) {
                finAcked = true
                finNowAcked = true
                acked -= 1
            }
            if acked > 0 {
                sendBuffer = Data(sendBuffer.dropFirst(min(acked, sendBuffer.count)))
            }
            sndUna = ack
            if seqLT(sndNxt, sndUna) { sndNxt = sndUna }
            sampleRTT(ack: ack, now: now)
            retries = 0
            duplicateAcks = 0
            if cwnd < ssthresh {
                cwnd += sendMSS
            } else {
                cwnd += max(1, sendMSS * sendMSS / max(cwnd, 1))
            }
            retransmitAt = sndUna == sndMax ? nil : now + rto
            if finNowAcked {
                switch state {
                case .finWait1: state = .finWait2
                case .closing: enterTimeWait(now: now)
                case .lastAck: state = .closed
                default: break
                }
            }
        } else if ack == sndUna, segment.payload.isEmpty, !segment.flags.contains(.fin), sndMax != sndUna,
                  UInt32(segment.window) == sndWnd
        {
            duplicateAcks += 1
            if duplicateAcks == 3 {
                ssthresh = max(Int(sndMax &- sndUna) / 2, 2 * sendMSS)
                cwnd = ssthresh
                sndNxt = sndUna
                rttProbe = nil
            }
        }
        if seqLT(sndWl1, segment.sequence) || (sndWl1 == segment.sequence && seqLE(sndWl2, ack)) {
            sndWnd = UInt32(segment.window)
            sndWl1 = segment.sequence
            sndWl2 = ack
        }
    }

    private func sampleRTT(ack: UInt32, now: Double) {
        guard let probe = rttProbe, seqGT(ack, probe.sequence) else { return }
        rttProbe = nil
        let sample = max(0.001, now - probe.sent)
        if let smoothed = srtt {
            rttvar = 0.75 * rttvar + 0.25 * abs(smoothed - sample)
            srtt = 0.875 * smoothed + 0.125 * sample
        } else {
            srtt = sample
            rttvar = sample / 2
        }
        rto = min(30, max(0.2, srtt! + 4 * rttvar))
    }

    private func receive(_ segment: TCPSegment, now: Double) {
        ackNeeded = true
        var sequence = segment.sequence
        var payload = segment.payload
        if seqLT(sequence, rcvNxt) {
            let skip = Int(rcvNxt &- sequence)
            if skip >= payload.count {
                payload = Data()
            } else {
                payload = Data(payload.dropFirst(skip))
            }
            sequence = rcvNxt
        }
        let room = receiveWindow
        if payload.count > room { payload = Data(payload.prefix(room)) }
        let finSequence = segment.flags.contains(.fin) && payload.count == segment.payload.count - Int(sequence &- segment.sequence)
            ? sequence &+ UInt32(payload.count) : nil

        guard state == .established || state == .finWait1 || state == .finWait2 else { return }

        if sequence == rcvNxt {
            receiveBuffer.append(payload)
            rcvNxt = rcvNxt &+ UInt32(payload.count)
            while let (start, chunk) = outOfOrder.first(where: { seqLE($0.key, rcvNxt) }) {
                outOfOrder.removeValue(forKey: start)
                let skip = Int(rcvNxt &- start)
                if skip < chunk.count {
                    let fresh = chunk.dropFirst(skip).prefix(receiveWindow)
                    receiveBuffer.append(fresh)
                    rcvNxt = rcvNxt &+ UInt32(fresh.count)
                }
            }
        } else if !payload.isEmpty {
            if let existing = outOfOrder[sequence], existing.count >= payload.count { } else {
                outOfOrder[sequence] = payload
            }
        }

        if let finSequence { outOfOrderFin = finSequence }
        if let fin = outOfOrderFin, fin == rcvNxt {
            outOfOrderFin = nil
            rcvNxt = rcvNxt &+ 1
            peerClosed = true
            switch state {
            case .established: state = .closeWait
            case .finWait1: state = .closing
            case .finWait2: enterTimeWait(now: now)
            default: break
            }
        }
    }

    private func enterTimeWait(now: Double) {
        state = .timeWait
        retransmitAt = nil
        timeWaitUntil = now + TCPConnection.timeWaitDuration
    }

}
