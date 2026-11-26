import Foundation

/// Timestamped log, kept in memory for the lab screen and appended to
/// `Documents/lab.log`.
final class Lab: ObservableObject {
    static let shared = Lab()

    @Published private(set) var lines: [String] = []

    let logURL: URL
    let dumpURL: URL

    private let queue = DispatchQueue(label: "phoneuse.lab")
    private let handle: FileHandle?
    private let formatter: DateFormatter

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        logURL = docs.appendingPathComponent("lab.log")
        dumpURL = docs.appendingPathComponent("classdump.txt")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        handle = try? FileHandle(forWritingTo: logURL)
        formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
    }

    static func log(_ message: String) {
        shared.append(message)
    }

    private func append(_ message: String) {
        let now = Date()
        queue.async {
            let line = "\(self.formatter.string(from: now)) \(message)"
            if let data = (line + "\n").data(using: .utf8) {
                self.handle?.write(data)
            }
            DispatchQueue.main.async {
                self.lines.append(line)
                if self.lines.count > 400 {
                    self.lines.removeFirst(self.lines.count - 400)
                }
            }
        }
    }

    func writeDump(_ text: String) {
        queue.async {
            try? text.data(using: .utf8)?.write(to: self.dumpURL)
        }
    }
}
