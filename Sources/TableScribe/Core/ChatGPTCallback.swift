import Foundation
import Network

// Listener state and active connections are owned by the listener queue.
final class ChatGPTCallback: @unchecked Sendable {
    private static let path = "/auth/callback"
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tablescribe.chatgpt.callback")
    private let expectedState: String
    private let callbacks = AsyncThrowingStream<[String: String], Error>.makeStream()
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var received = false

    private init(expectedState: String) throws {
        self.expectedState = expectedState
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    var url: URL {
        URL(string: "http://127.0.0.1:\(listener.port!.rawValue)" + Self.path)!
    }

    static func start(expectedState: String) async throws -> ChatGPTCallback {
        let callback = try ChatGPTCallback(expectedState: expectedState)
        let readiness = AsyncThrowingStream<Void, Error>.makeStream()
        callback.listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                readiness.continuation.yield(())
                readiness.continuation.finish()
            case .failed, .cancelled:
                readiness.continuation.finish(throwing: ChatGPTError.callback)
                callback.callbacks.continuation.finish(throwing: ChatGPTError.callback)
            default: break
            }
        }
        callback.listener.newConnectionHandler = { [weak callback] in callback?.accept($0) }
        callback.listener.start(queue: callback.queue)
        callback.queue.asyncAfter(deadline: .now() + 8) {
            readiness.continuation.finish(throwing: ChatGPTError.callback)
        }
        do {
            var waiting = readiness.stream.makeAsyncIterator()
            guard try await waiting.next() != nil else { throw ChatGPTError.callback }
            return callback
        } catch {
            callback.close()
            throw error
        }
    }

    func result() async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + 180) { [weak self] in
            self?.callbacks.continuation.finish(throwing: ChatGPTError.callback)
        }
        var values = callbacks.stream.makeAsyncIterator()
        guard let result = try await values.next() else { throw ChatGPTError.callback }
        return result
    }

    func close() {
        queue.async {
            self.listener.stateUpdateHandler = nil
            self.listener.newConnectionHandler = nil
            self.listener.cancel()
            self.connections.values.forEach { $0.cancel() }
            self.connections.removeAll()
            self.callbacks.continuation.finish()
        }
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 8, !received else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.start(queue: queue)
        read(connection, buffer: Data())
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.connections.removeValue(forKey: id)?.cancel()
        }
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self, weak connection] data, _, ended, error in
            guard let self, let connection else { return }
            let request = buffer + (data ?? Data())
            if let end = request.range(of: Data("\r\n\r\n".utf8)), end.lowerBound <= 16_384 {
                respond(connection, to: String(decoding: request[..<end.lowerBound], as: UTF8.self))
            } else if ended || error != nil || request.count > 16_384 {
                connections.removeValue(forKey: ObjectIdentifier(connection))?.cancel()
            } else {
                read(connection, buffer: request)
            }
        }
    }

    private func respond(_ connection: NWConnection, to request: String) {
        let first = request.components(separatedBy: "\r\n").first?.split(separator: " ") ?? []
        let values = first.count == 3 && first[0] == "GET" ? parse(String(first[1])) : nil
        let accepted = values != nil && !received
        if accepted { received = true }
        let text = accepted
            ? "Ответ получен. Вернитесь в TableScribe."
            : "Этот запрос входа недействителен."
        let body = Data(("<!doctype html><meta charset=utf-8><title>TableScribe</title><p>" + text + "</p>").utf8)
        let status = accepted ? "200 OK" : "400 Bad Request"
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { [weak self] _ in
            guard let self else { connection.cancel(); return }
            connections.removeValue(forKey: ObjectIdentifier(connection))?.cancel()
            if accepted, let values {
                if values["error"] != nil {
                    callbacks.continuation.finish(throwing: ChatGPTError.denied)
                } else {
                    callbacks.continuation.yield(values)
                    callbacks.continuation.finish()
                }
            }
        })
    }

    private func parse(_ target: String) -> [String: String]? {
        guard let components = URLComponents(string: target), components.scheme == nil, components.host == nil,
              components.path == Self.path else { return nil }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard values[item.name] == nil else { return nil }
            values[item.name] = item.value ?? ""
        }
        return values["state"] == expectedState ? values : nil
    }
}
