import Foundation

/// Property lists framed the lockdown way: a 32-bit big-endian length, then the plist.
public enum PlistFraming {
    public static func frame(_ object: Any) throws -> Data {
        let body = try PropertyListSerialization.data(fromPropertyList: object, format: .xml, options: 0)
        var out = Data()
        out.appendBigEndian(UInt32(body.count))
        out.append(body)
        return out
    }

    public static func read(from reader: StreamReader) async throws -> [String: Any] {
        let header = [UInt8](try await reader.read(exactly: 4))
        let length = Int(header[0]) << 24 | Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        let body = try await reader.read(exactly: length)
        let object = try PropertyListSerialization.propertyList(from: body, options: [], format: nil)
        return (object as? [String: Any]) ?? [:]
    }
}

public enum CheckinError: Error, CustomStringConvertible {
    case refused([String: Any])

    public var description: String {
        switch self {
        case .refused(let reply): return "the service refused the checkin: \(reply)"
        }
    }
}

/// The checkin a lockdown-style service in the RSD list (the `.shim.remote` ones) takes
/// before it speaks its own protocol on the same connection.
public enum ServiceCheckin {
    public static func request(label: String = "linktool") -> [String: Any] {
        ["Label": label, "ProtocolVersion": "2", "Request": "RSDCheckin"]
    }

    /// Runs the checkin and returns the stream to use afterwards (holding any bytes read past the
    /// checkin) and the two replies (the echo and StartService).
    public static func run(on stream: ByteStream, label: String = "linktool", timeout: Double = 5) async throws -> (stream: ByteStream, replies: [[String: Any]]) {
        try await stream.write(try PlistFraming.frame(request(label: label)))
        let reader = StreamReader(stream)
        let replies = try await withTimeout(timeout, "the RSD checkin") {
            let first = try await PlistFraming.read(from: reader)
            guard first["Request"] as? String == "RSDCheckin" else { throw CheckinError.refused(first) }
            let second = try await PlistFraming.read(from: reader)
            guard second["Request"] as? String == "StartService", second["Error"] == nil else { throw CheckinError.refused(second) }
            return [first, second]
        }
        return (ReaderStream(reader), replies)
    }
}

/// A stream that hands out a `StreamReader`'s buffered bytes before reading on.
final class ReaderStream: ByteStream {
    let reader: StreamReader

    init(_ reader: StreamReader) {
        self.reader = reader
    }

    func readSome(max: Int) async throws -> Data { try await reader.readSome(max: max) }
    func write(_ data: Data) async throws { try await reader.stream.write(data) }
    func close() { reader.stream.close() }
}
