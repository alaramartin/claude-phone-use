import Foundation

/// Writes a line to the system log and to `Documents/card.log` in the card's
/// own container, which `xcrun devicectl device copy from` can read from the
/// phone with the domain identifier `dev.alara.phoneuse.chat`. The file keeps
/// the latest 2000 lines.
func cardLog(_ format: String, _ arguments: CVarArg...) {
    let line = String(format: format, arguments: arguments)
    NSLog("%@", line)
    CardLog.queue.async { CardLog.append(line) }
}

private enum CardLog {
    static let queue = DispatchQueue(label: "dev.alara.phoneuse.chat.log")
    static let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("card.log")
    static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    static func append(_ line: String) {
        let text = "\(stamp.string(from: Date())) \(line)\n"
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: file)
        }
        if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 400_000,
            let all = try? String(contentsOf: file, encoding: .utf8)
        {
            try? all.split(separator: "\n").suffix(2000).joined(separator: "\n").appending("\n").write(
                to: file, atomically: true, encoding: .utf8)
        }
    }
}
