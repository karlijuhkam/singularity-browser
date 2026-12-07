import Darwin
import Foundation
import Testing

// MCP sessions for the door's tests (PluginDoorTests, TopicDoorTests): the protocol a test speaks
// over any line transport, and a connection straight from the test process.

/// One MCP session: lines out, lines in. `send` and `take` are the transport; the rest is MCP.
@MainActor
protocol MCPSession: AnyObject {
    func send(_ line: String) async throws
    /// The lines that arrived since the last call.
    func take() async throws -> [String]
    var received: [[String: Any]] { get set }
    var nextID: Int { get set }
}

struct SessionError: Error, CustomStringConvertible { let description: String }

extension MCPSession {
    func send(_ message: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: message)
        try await send(String(decoding: data, as: UTF8.self))
    }

    /// Reads until a message matching `match` arrives (kept messages are searched first).
    func wait(_ what: String, limit: Duration = .seconds(20), for match: ([String: Any]) -> Bool) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + limit
        while true {
            if let index = received.firstIndex(where: match) { return received.remove(at: index) }
            guard ContinuousClock.now < deadline else { throw SessionError(description: "waited \(limit) for \(what); got \(received)") }
            for line in try await take() {
                if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] { received.append(object) }
            }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        nextID += 1
        let id = nextID
        try await send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let reply = try await wait("the answer to \(method)") { ($0["id"] as? Int) == id }
        guard let result = reply["result"] as? [String: Any] else { throw SessionError(description: "\(method) failed: \(reply)") }
        return result
    }

    func initialize(as name: String) async throws {
        _ = try await request("initialize", ["protocolVersion": "2025-03-26", "capabilities": [String: Any](),
                                             "clientInfo": ["name": name, "version": "1.0"]])
        try await send(["jsonrpc": "2.0", "method": "notifications/initialized"])
    }

    func toolNames() async throws -> [String] {
        let result = try await request("tools/list", [:])
        return (result["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    }

    /// The call's text and whether it was an error.
    func call(_ name: String, _ arguments: [String: Any] = [:]) async throws -> (text: String, isError: Bool) {
        let result = try await request("tools/call", ["name": name, "arguments": arguments])
        let text = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        return (text, result["isError"] as? Bool ?? false)
    }

    func waitForListChanged() async throws {
        _ = try await wait("tools/list_changed") { ($0["method"] as? String) == "notifications/tools/list_changed" }
    }
}


/// A connection straight from the test process: not descended from any plugin's program.
@MainActor
final class DirectSession: MCPSession {
    private let fd: Int32
    private let inbox = LockedLines()
    var received: [[String: Any]] = []
    var nextID = 0

    final class LockedLines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        func takeAll() -> [String] { lock.withLock { defer { lines = [] }; return lines } }
    }

    init(socket path: String) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
            buffer[path.utf8.count] = 0
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { Darwin.close(fd); throw SessionError(description: "could not connect to \(path)") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let fd = fd, inbox = inbox
        Thread.detachNewThread {
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(fd, &buffer, buffer.count)
                if count <= 0 { return }
                pending.append(contentsOf: buffer[0..<count])
                while let newline = pending.firstIndex(of: 0x0A) {
                    inbox.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                    pending.removeSubrange(pending.startIndex...newline)
                }
            }
        }
    }

    func close() { Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd) }

    func send(_ line: String) async throws {
        let bytes = Array((line + "\n").utf8)
        let written = bytes.withUnsafeBytes { write(fd, $0.baseAddress, bytes.count) }
        guard written == bytes.count else { throw SessionError(description: "short write") }
    }

    func take() async throws -> [String] { inbox.takeAll() }
}

