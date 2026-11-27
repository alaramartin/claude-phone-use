import Foundation
import Network

/// Carries a typed question from the chat overlay to the app and the reply
/// back, over a local connection.
enum ChatLink {
    static let port: UInt16 = 47612
    /// The overlay says 1 here when it appears and 0 when it goes away.
    static let stateChannel = "dev.alara.phoneuse.chat.state"

    /// The overlay's side: sends a question and waits for the reply. Tries
    /// again for a few seconds if the app can't be reached at once.
    static func ask(_ question: String, completion: @escaping (String?) -> Void) {
        let deadline = Date().addingTimeInterval(8)
        attempt(question, deadline: deadline) { reply in
            DispatchQueue.main.async { completion(reply) }
        }
    }

    private static func attempt(_ question: String, deadline: Date, completion: @escaping (String?) -> Void) {
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let queue = DispatchQueue(label: "phoneuse.chat.ask")
        var finished = false
        let finish: (String?) -> Void = { reply in
            guard !finished else { return }
            finished = true
            connection.cancel()
            if reply == nil, Date() < deadline {
                queue.asyncAfter(deadline: .now() + 0.4) { attempt(question, deadline: deadline, completion: completion) }
            } else {
                completion(reply)
            }
        }
        connection.stateUpdateHandler = { state in
            if case .failed = state { finish(nil) }
        }
        connection.start(queue: queue)
        connection.send(content: Data(question.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
            if error != nil { finish(nil) }
        })
        var collected = Data()
        func read() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, complete, error in
                if let data { collected.append(data) }
                if complete || error != nil {
                    finish(collected.isEmpty ? nil : String(data: collected, encoding: .utf8))
                } else {
                    read()
                }
            }
        }
        read()
        queue.asyncAfter(deadline: .now() + 3) { finish(nil) }
    }

    /// The app's side: answers each question with the handler's reply.
    final class Server {
        private var listener: NWListener?
        private let queue = DispatchQueue(label: "phoneuse.chat.serve")
        private let handler: (String, @escaping (String) -> Void) -> Void

        init(handler: @escaping (String, @escaping (String) -> Void) -> Void) {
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
                let question = String(data: collected, encoding: .utf8) ?? ""
                self?.handler(question) { reply in
                    connection.send(content: Data(reply.utf8), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                        connection.cancel()
                    })
                }
            }
        }
    }
}
