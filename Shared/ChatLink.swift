import Foundation
import Network

/// Tells the app what was asked in the chat overlay and what the answer
/// was, over a local connection, so the app can keep its log and react.
enum ChatLink {
    static let port: UInt16 = 47612
    /// The overlay says 1 here when it appears and 0 when it goes away.
    static let stateChannel = "dev.alara.phoneuse.chat.state"
    /// Separates the question from the answer in a message.
    static let separator: Character = "\u{1F}"

    /// The overlay's side: one try, and nothing happens if the app isn't
    /// running.
    static func tell(question: String, answer: String) {
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "phoneuse.chat.tell")
        connection.stateUpdateHandler = { state in
            if case .failed = state { connection.cancel() }
        }
        connection.start(queue: queue)
        let message = question + String(separator) + answer
        connection.send(content: Data(message.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
        queue.asyncAfter(deadline: .now() + 2) { connection.cancel() }
    }

    /// The app's side: hands each question and answer to the handler.
    final class Server {
        private var listener: NWListener?
        private let queue = DispatchQueue(label: "phoneuse.chat.serve")
        private let handler: (String, String) -> Void

        init(handler: @escaping (String, String) -> Void) {
            self.handler = handler
        }

        func start() throws {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .loopback
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: ChatLink.port)!)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connection.start(queue: self.queue)
                self.read(connection, collected: Data())
            }
            listener.start(queue: queue)
            self.listener = listener
        }

        private func read(_ connection: NWConnection, collected: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
                var collected = collected
                if let data { collected.append(data) }
                guard complete || error != nil else {
                    self?.read(connection, collected: collected)
                    return
                }
                connection.cancel()
                let message = String(data: collected, encoding: .utf8) ?? ""
                let parts = message.split(separator: ChatLink.separator, maxSplits: 1, omittingEmptySubsequences: false)
                self?.handler(String(parts.first ?? ""), parts.count > 1 ? String(parts[1]) : "")
            }
        }
    }
}
