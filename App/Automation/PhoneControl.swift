import Foundation
import UIKit

enum PhoneControlError: Error, CustomStringConvertible {
    case developerDiskMissing
    case noSession(String)
    case timedOut(String)
    case failed(String)

    var description: String {
        switch self {
        case .developerDiskMissing:
            return "The phone has restarted since it was last connected to the Mac, so Claude Phone can't tap or type yet. Plug the phone into the Mac once and it works again until the next restart."
        case .noSession(let text): return "no session with the phone's UI testing daemon: \(text)"
        case .timedOut(let what): return "\(what) got no answer within the time limit"
        case .failed(let text): return text
        }
    }
}

/// Taps, types and reads the screen through the phone's own UI testing daemon.
actor PhoneControl {
    static let shared = PhoneControl()

    private var session: AnyObject?
    private var opening: Task<AnyObject, Error>?
    /// Bundle identifiers of the processes seen so far.
    private var bundleIDs: [Int32: String] = [:]
    private(set) var log: [String] = []
    /// How many lines have been noted in all, so a caller can take only the new ones.
    private(set) var noted = 0

    /// The system's Face ID and passcode sheets. They aren't read, and the agent waits for them
    /// to go away.
    static let systemSheets: Set<String> = ["com.apple.LocalAuthenticationUIService", "com.apple.CoreAuthUI"]

    private func note(_ line: String) {
        noted += 1
        log.append(line)
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    /// The UI testing frameworks come from the developer disk image, which a Mac mounts and a
    /// restart removes.
    nonisolated static var developerDiskMounted: Bool {
        FileManager.default.fileExists(atPath: "/System/Developer/Library/Frameworks/XCTest.framework/XCTest")
            && FileManager.default.fileExists(atPath: "/System/Developer/Library/Frameworks/XCUIAutomation.framework/XCUIAutomation")
    }

    /// Opens the session and turns Automation Mode on, once. Calls made while it opens wait for it.
    func start() async throws -> AnyObject {
        if let session { return session }
        if let opening { return try await opening.value }
        let task = Task { try await self.open() }
        opening = task
        defer { opening = nil }
        return try await task.value
    }

    private func open() async throws -> AnyObject {
        let started = Date()
        guard Self.developerDiskMounted else { throw PhoneControlError.developerDiskMissing }
        let loaded = DaemonAutomation.loadFrameworks()
        note("frameworks: " + loaded)
        if loaded.contains("did not load") || loaded.contains("missing") {
            throw Self.developerDiskMounted ? PhoneControlError.noSession(loaded) : PhoneControlError.developerDiskMissing
        }
        var lines: [String] = []
        let opened: AnyObject? = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: DaemonAutomation.session(log: { lines.append($0) }) as AnyObject?)
            }
        }
        lines.forEach(note)
        guard let opened else { throw PhoneControlError.noSession(loaded) }
        let sessionSeconds = Date().timeIntervalSince(started)
        do {
            try DaemonAutomation.enableMode(opened)
        } catch {
            throw PhoneControlError.failed("Automation Mode did not turn on: \(error.localizedDescription)")
        }
        let modeSeconds = Date().timeIntervalSince(started)
        do {
            try await Self.wait("loading accessibility", seconds: 40) { DaemonAutomation.loadAccessibility(opened, completion: Self.done($0)) }
            note("accessibility loaded")
        } catch {
            note("accessibility did not load: \(error)")
        }
        note(String(format: "Automation Mode on: session %.2f s, mode %.2f s, accessibility %.2f s", sessionSeconds, modeSeconds, Date().timeIntervalSince(started)))
        session = opened
        return opened
    }

    /// Forgets the session, so the next call opens a new one.
    func reset() { session = nil }

    /// Ends the session. testmanagerd then turns Automation Mode off, which takes the
    /// "Automation Running" overlay off the screen. The next call opens a new session and turns
    /// it on again. With `check`, a second session asks the daemon for the app in front without
    /// turning the mode on, to see whether it is off.
    func stop(check: Bool = false) async {
        guard let session else { return }
        self.session = nil
        DaemonAutomation.closeSession(session)
        note("session closed")
        guard check else { return }
        try? await Task.sleep(for: .seconds(1))
        let probe: AnyObject? = await withCheckedContinuation { continuation in
            DispatchQueue.global().async { continuation.resume(returning: DaemonAutomation.session(log: { _ in }) as AnyObject?) }
        }
        guard let probe else { note("Automation Mode check: no second session"); return }
        let size = await MainActor.run { UIScreen.main.bounds.size }
        do {
            let pid: Int32 = try await Self.wait("element at point") { finish in
                DaemonAutomation.process(atPoint: probe, point: CGPoint(x: size.width / 2, y: size.height / 2)) { pid, error in
                    if pid > 0 { finish(.success(pid)) } else { finish(.failure(error ?? PhoneControlError.failed("no app at that point"))) }
                }
            }
            note("Automation Mode still on after closing: the daemon answered with pid \(pid)")
        } catch {
            note("Automation Mode after closing: \(error)")
        }
        DaemonAutomation.closeSession(probe)
    }

    private static func wait<T>(_ what: String, seconds: Double = 15, _ body: @escaping (@escaping (Result<T, Error>) -> Void) -> Void) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = SelfTest.OnceFlag()
            body { result in once.run { continuation.resume(with: result) } }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                once.run { continuation.resume(throwing: PhoneControlError.timedOut(what)) }
            }
        }
    }

    private static func done(_ finish: @escaping (Result<Void, Error>) -> Void) -> (Error?) -> Void {
        { error in finish(error.map { .failure($0) } ?? .success(())) }
    }

    /// Runs `body` with the session. When the daemon answers that the app isn't authorized,
    /// which happens after the app has been suspended, Automation Mode is turned on again and
    /// `body` runs once more.
    private func authorized<T>(_ body: (AnyObject) async throws -> T) async throws -> T {
        let session = try await start()
        do {
            return try await body(session)
        } catch let error as NSError where error.domain == "XCTDaemonErrorDomain" && error.code == 41 {
            note("not authorized, turning Automation Mode on again")
            self.session = nil
            DaemonAutomation.closeSession(session)
            let fresh = try await start()
            note("Automation Mode on again")
            return try await body(fresh)
        }
    }

    func tap(_ point: CGPoint) async throws {
        try await authorized { session in
            try await Self.wait("tap") { DaemonAutomation.swipe(session, from: point, to: point, duration: 0.05, completion: Self.done($0)) }
        }
    }

    func longPress(_ point: CGPoint, seconds: Double = 1) async throws {
        try await authorized { session in
            try await Self.wait("long press") { DaemonAutomation.swipe(session, from: point, to: point, duration: seconds, completion: Self.done($0)) }
        }
    }

    func swipe(from: CGPoint, to: CGPoint, duration: Double = 0.3) async throws {
        try await authorized { session in
            try await Self.wait("swipe") { DaemonAutomation.swipe(session, from: from, to: to, duration: duration, completion: Self.done($0)) }
        }
    }

    func type(_ text: String) async throws {
        try await authorized { session in
            try await Self.wait("typing", seconds: 15 + Double(text.count) / 10) { DaemonAutomation.type(session, text: text, completion: Self.done($0)) }
        }
    }

    /// 1 home, 2 volume up, 3 volume down. The daemon presses at once but holds its reply for
    /// 5 s waiting for a confirmation apps never send, so no reply within a second counts as done.
    func press(_ button: Int) async throws {
        try await authorized { session in
            do {
                try await Self.wait("button", seconds: 1) { DaemonAutomation.press(session, button: button, completion: Self.done($0)) }
            } catch PhoneControlError.timedOut {
                return
            }
        }
    }

    func open(_ bundleID: String) async throws {
        try await authorized { session in
            try await Self.wait("opening \(bundleID)") { DaemonAutomation.launch(session, bundleID: bundleID, completion: Self.done($0)) }
        }
    }

    func screenshot() async throws -> Data {
        try await authorized { session in
            try await Self.wait("screenshot") { finish in
                DaemonAutomation.screenshot(session) { png, error in
                    if let png { finish(.success(png)) } else { finish(.failure(error ?? PhoneControlError.failed("no screenshot"))) }
                }
            }
        }
    }

    /// The process in front at a point, and its bundle identifier.
    func app(at point: CGPoint) async throws -> (pid: Int32, bundleID: String) {
        let pid: Int32 = try await authorized { session in
            try await Self.wait("element at point") { finish in
                DaemonAutomation.process(atPoint: session, point: point) { pid, error in
                    if pid > 0 { finish(.success(pid)) } else { finish(.failure(error ?? PhoneControlError.failed("no app at that point"))) }
                }
            }
        }
        if let known = bundleIDs[pid] { return (pid, known) }
        let session = try await start()
        let bundleID: String = (try? await Self.wait("bundle id") { finish in
            DaemonAutomation.bundleID(session, pid: pid) { bundleID, error in
                if let bundleID { finish(.success(bundleID)) } else { finish(.failure(error ?? PhoneControlError.failed("no bundle id"))) }
            }
        }) ?? "pid \(pid)"
        if !bundleID.hasPrefix("pid ") { bundleIDs[pid] = bundleID }
        return (pid, bundleID)
    }

    /// The element at a point, without its children.
    func element(at point: CGPoint) async throws -> ScreenElement {
        try await authorized { session in
            try await Self.wait("element at point") { finish in
                DaemonAutomation.node(atPoint: session, point: point) { node, error in
                    if let node { finish(.success(ScreenElement(node))) } else { finish(.failure(error ?? PhoneControlError.failed("no element at that point"))) }
                }
            }
        }
    }

    /// The accessibility tree of the app with this process identifier. A screen too big to read
    /// in one go, such as the App Library, is read again less deeply.
    func elements(pid: Int32) async throws -> [ScreenElement] {
        try await authorized { session in try await elements(session, pid: pid) }
    }

    private func elements(_ session: AnyObject, pid: Int32) async throws -> [ScreenElement] {
        var lastError: Error = PhoneControlError.failed("no elements")
        for depth in [60, 9] {
            do {
                let nodes: [[String: Any]] = try await Self.wait("reading the screen", seconds: 30) { finish in
                    DaemonAutomation.elements(session, pid: pid, depth: depth) { nodes, error in
                        if let nodes { finish(.success(nodes)) } else { finish(.failure(error ?? PhoneControlError.failed("no elements"))) }
                    }
                }
                if depth != 60 { note("read pid \(pid) at depth \(depth) after: \(lastError)") }
                return nodes.map(ScreenElement.init)
            } catch {
                lastError = error
                guard "\(error)".contains("Timeout") || "\(error)".contains("time limit") else { throw error }
            }
        }
        throw lastError
    }

    /// Reads the app in front. With `only`, an app outside that set isn't read: the screen comes
    /// back with its bundle ID and no elements.
    func readScreen(only: Set<String>? = nil, wants: (@Sendable (String) -> Bool)? = nil) async throws -> Screen {
        let size = await MainActor.run { UIScreen.main.bounds.size }
        let front = try await app(at: CGPoint(x: size.width / 2, y: size.height / 2))
        if Self.systemSheets.contains(front.bundleID) || only.map({ !$0.contains(front.bundleID) }) == true || wants?(front.bundleID) == false {
            return Screen(bundleID: front.bundleID, elements: [], size: size)
        }
        return Screen(bundleID: front.bundleID, elements: try await elements(pid: front.pid), size: size)
    }
}
