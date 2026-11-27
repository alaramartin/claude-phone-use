import Foundation

/// A timestamped log, appended to `Documents/lab.log`.
enum Lab {
    private static let queue = DispatchQueue(label: "phoneuse.lab")
    private static let handle: FileHandle? = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("lab.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    static func log(_ message: String) {
        let now = Date()
        queue.async {
            let line = "\(formatter.string(from: now)) \(message)\n"
            handle?.write(Data(line.utf8))
        }
    }
}
