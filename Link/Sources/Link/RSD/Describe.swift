import Foundation

extension XPCObject: CustomStringConvertible {
    public var description: String { XPCDescribe.render(self, indent: 0) }
}

/// Readable text for XPC values, for linktool output.
public enum XPCDescribe {
    public static func render(_ object: XPCObject, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        switch object {
        case .null: return "null"
        case .bool(let b): return b ? "true" : "false"
        case .int64(let i): return "\(i)"
        case .uint64(let u): return "\(u)u"
        case .double(let d): return "\(d)"
        case .date(let ns): return ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(ns) / 1e9))
        case .data(let d):
            let hex = d.prefix(32).map { String(format: "%02x", $0) }.joined()
            return "<\(d.count) bytes \(hex)\(d.count > 32 ? "…" : "")>"
        case .string(let s): return "\"\(s)\""
        case .uuid(let u): return u.uuidString
        case .fd(let fd): return "fd(\(fd))"
        case .shmem(let length): return "shmem(\(length) bytes)"
        case .array(let items):
            if items.isEmpty { return "[]" }
            return "[\n" + items.map { pad + "  " + render($0, indent: indent + 1) }.joined(separator: "\n") + "\n" + pad + "]"
        case .dictionary(let d):
            if d.isEmpty { return "{}" }
            return "{\n" + d.map { pad + "  " + $0.key + ": " + render($0.value, indent: indent + 1) }.joined(separator: "\n") + "\n" + pad + "}"
        case .fileTransfer(let id, let d):
            return "file(\(id)) " + render(.dictionary(d), indent: indent)
        }
    }
}
