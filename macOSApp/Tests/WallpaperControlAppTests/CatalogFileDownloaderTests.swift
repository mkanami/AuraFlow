import Foundation
import Network
import Testing
@testable import WallpaperControlApp

@Test(.timeLimit(.minutes(1)))
func catalogDownloadAsksForTheWholeFileInOneRequest() async throws {
    let body = scriptedBody(count: 700_000)
    let server = try ScriptedMediaServer(body: body, steps: [.serve])
    let progress = CatalogFileProgressRecorder()

    let result = try await scriptedDownload(from: server, progress: progress)
    defer { try? FileManager.default.removeItem(at: result.temporaryURL) }

    #expect(try Data(contentsOf: result.temporaryURL) == body)
    // No one-byte probe or validation range before the body starts.
    #expect(server.requests.map(\.range) == [nil])
    #expect((result.response as? HTTPURLResponse)?.statusCode == 200)
    #expect(progress.values.last?.receivedBytes == Int64(body.count))
    #expect(progress.values.last?.fraction == 1)
}

@Test(.timeLimit(.minutes(1)), arguments: [
    ("ETag", "\"strong-v1\"", "\"strong-v1\""),
    ("Last-Modified", "Wed, 21 Oct 2026 07:28:00 GMT", "Wed, 21 Oct 2026 07:28:00 GMT"),
    ("ETag", "W/\"weak\"", nil),
    ("X-None", "", nil),
] as [(String, String, String?)])
func aDroppedConnectionContinuesFromTheLastByte(header: String, value: String, expectedIfRange: String?) async throws {
    let body = scriptedBody(count: 1_500_000)
    let server = try ScriptedMediaServer(body: body, headers: [header: value], steps: [.dropAfter(600_000), .serve])
    let progress = CatalogFileProgressRecorder()

    let result = try await scriptedDownload(from: server, progress: progress)
    defer { try? FileManager.default.removeItem(at: result.temporaryURL) }

    #expect(try Data(contentsOf: result.temporaryURL) == body)
    // A dropped connection can lose a few buffered bytes, never more than
    // the server sent; the rest is asked for from that byte on.
    let requests = server.requests
    #expect(requests.count == 2 && requests.first?.range == nil)
    let resumedAt = resumeOffset(requests.last?.range)
    #expect(resumedAt > 0 && resumedAt <= 600_000)
    #expect(requests.last?.ifRange == expectedIfRange)
    // The full response describes the file, not the resumed tail.
    #expect((result.response as? HTTPURLResponse)?.statusCode == 200)
    let received = progress.values.map(\.receivedBytes).filter { $0 > 0 }
    #expect(received.last == Int64(body.count))
    #expect(received.allSatisfy { $0 <= Int64(body.count) })
    #expect(zip(received, received.dropFirst()).allSatisfy { $0 <= $1 })
}

@Test(.timeLimit(.minutes(1)))
func aServerThatIgnoresTheResumeRangeStartsTheFileOverCleanly() async throws {
    let body = scriptedBody(count: 300_000)
    let server = try ScriptedMediaServer(body: body, headers: ["ETag": "\"v1\""], steps: [.dropAfter(120_000), .serveIgnoringRange])

    let result = try await scriptedDownload(from: server)
    defer { try? FileManager.default.removeItem(at: result.temporaryURL) }

    #expect(try Data(contentsOf: result.temporaryURL) == body)
    #expect(server.requests.count == 2 && resumeOffset(server.requests.last?.range) > 0)
}

@Test(.timeLimit(.minutes(1)))
func aResumeAtTheWrongPositionStartsOverFromTheFirstByte() async throws {
    let body = scriptedBody(count: 300_000)
    let server = try ScriptedMediaServer(body: body, steps: [.dropAfter(120_000), .serveWrongRange, .serve])

    let result = try await scriptedDownload(from: server)
    defer { try? FileManager.default.removeItem(at: result.temporaryURL) }

    #expect(try Data(contentsOf: result.temporaryURL) == body)
    let requests = server.requests
    #expect(requests.count == 3 && resumeOffset(requests[1].range) > 0)
    #expect(requests.first?.range == nil && requests.last?.range == nil)
}

@Test(.timeLimit(.minutes(1)))
func aBusyServerIsAskedAgainButAMissingFileIsNot() async throws {
    let body = scriptedBody(count: 50_000)
    let busy = try ScriptedMediaServer(body: body, steps: [.status(503), .serve])
    let result = try await scriptedDownload(from: busy)
    defer { try? FileManager.default.removeItem(at: result.temporaryURL) }
    #expect(try Data(contentsOf: result.temporaryURL) == body)
    #expect(busy.requests.count == 2)

    let missing = try ScriptedMediaServer(body: body, steps: [.status(404)])
    let notFound = try await scriptedDownload(from: missing)
    defer { try? FileManager.default.removeItem(at: notFound.temporaryURL) }
    #expect((notFound.response as? HTTPURLResponse)?.statusCode == 404)
    #expect(missing.requests.count == 1)
}

@Test(.timeLimit(.minutes(1)))
func cancellingAStalledDownloadStopsAtOnce() async throws {
    let server = try ScriptedMediaServer(body: scriptedBody(count: 200_000), steps: [.stallAfter(1_000)])
    let download = Task { try await scriptedDownload(from: server) }
    for _ in 0..<500 where server.requests.isEmpty {
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    try await Task.sleep(nanoseconds: 200_000_000)
    let cancelledAt = Date()
    download.cancel()
    await #expect(throws: CancellationError.self) { _ = try await download.value }
    #expect(Date().timeIntervalSince(cancelledAt) < 1)
    #expect(server.requests.count == 1)
}

private func scriptedDownload(
    from server: ScriptedMediaServer,
    progress: CatalogFileProgressRecorder? = nil
) async throws -> (temporaryURL: URL, response: URLResponse) {
    let url = try await server.start()
    defer { server.stop() }
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(url: url)
    request.timeoutInterval = 10
    return try await CatalogFileDownloader.download(
        request: request,
        session: session,
        progress: progress.map { recorder -> CatalogDownloadProgress.Handler in { recorder.append($0) } }
    )
}

private func resumeOffset(_ range: String?) -> Int {
    range.flatMap { Int($0.replacingOccurrences(of: "bytes=", with: "").dropLast()) } ?? 0
}

private func scriptedBody(count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 9)) })
}

private final class CatalogFileProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [CatalogDownloadProgress] = []
    func append(_ value: CatalogDownloadProgress) { lock.lock(); defer { lock.unlock() }; snapshots.append(value) }
    var values: [CatalogDownloadProgress] { lock.lock(); defer { lock.unlock() }; return snapshots }
}

/// A real HTTP/1.1 server on the loopback interface. Each request follows
/// the next step of its script, so a dropped connection is a real one.
private final class ScriptedMediaServer: @unchecked Sendable {
    enum Step {
        case serve
        case serveIgnoringRange
        case serveWrongRange
        case dropAfter(Int)
        case stallAfter(Int)
        case status(Int)
    }

    struct Request { let range: String?; let ifRange: String? }

    let body: Data
    private let headers: [String: String]
    private let steps: [Step]
    private let queue = DispatchQueue(label: "AuraScriptedMediaServer")
    private let listener: NWListener
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var connections: [NWConnection] = []

    init(body: Data, headers: [String: String] = [:], steps: [Step]) throws {
        self.body = body
        self.headers = headers.filter { !$0.value.isEmpty }
        self.steps = steps
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return recorded }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [self] connection in
            connections.append(connection)
            connection.start(queue: queue)
            receiveHead(connection, buffer: Data())
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [self] state in
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(listener.port!.rawValue)/wallpaper.mp4")!)
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.newConnectionHandler = nil
        listener.cancel()
        queue.async { [self] in connections.forEach { $0.cancel() }; connections = [] }
    }

    private func receiveHead(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [self] data, _, _, error in
            guard error == nil, let data else { connection.cancel(); return }
            let head = buffer + data
            guard let text = String(data: head, encoding: .utf8), text.contains("\r\n\r\n") else {
                receiveHead(connection, buffer: head)
                return
            }
            respond(to: text, on: connection)
        }
    }

    private func respond(to head: String, on connection: NWConnection) {
        func header(_ name: String) -> String? {
            head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix(name.lowercased() + ":") }
                .map { String($0.dropFirst(name.count + 1)).trimmingCharacters(in: .whitespaces) }
        }
        let range = header("Range")
        let step: Step = lock.withLock {
            recorded.append(.init(range: range, ifRange: header("If-Range")))
            return steps[min(recorded.count - 1, steps.count - 1)]
        }
        var offset = range.flatMap { Int($0.replacingOccurrences(of: "bytes=", with: "").dropLast()) } ?? 0
        var fields = headers
        fields["Content-Type"] = "video/mp4"
        fields["Accept-Ranges"] = "bytes"
        var status = "200 OK"
        var payload: Data
        switch step {
        case let .status(code):
            send("HTTP/1.1 \(code) Busy\r\nContent-Type: text/html\r\nContent-Length: 4\r\nConnection: close\r\n\r\nbusy", on: connection, then: .close)
            return
        case .serveIgnoringRange:
            offset = 0
        case .serveWrongRange where offset > 0:
            offset = 0
            status = "206 Partial Content"
            fields["Content-Range"] = "bytes 0-\(body.count - 1)/\(body.count)"
        default:
            break
        }
        if offset > 0 {
            status = "206 Partial Content"
            fields["Content-Range"] = "bytes \(offset)-\(body.count - 1)/\(body.count)"
        }
        payload = body.subdata(in: offset..<body.count)
        fields["Content-Length"] = String(payload.count)
        fields["Connection"] = "close"
        let lines = fields.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n")
        let head = Data("HTTP/1.1 \(status)\r\n\(lines)\r\n\r\n".utf8)
        switch step {
        case let .dropAfter(count):
            // Like a real network: the bytes arrive, then the line goes dead.
            send(head + payload.prefix(count), on: connection, then: .closeLater)
        case let .stallAfter(count):
            send(head + payload.prefix(count), on: connection, then: .stay)
        default:
            send(head + payload, on: connection, then: .close)
        }
    }

    private enum After { case close, closeLater, stay }

    private func send(_ text: String, on connection: NWConnection, then after: After) {
        send(Data(text.utf8), on: connection, then: after)
    }

    private func send(_ data: Data, on connection: NWConnection, then after: After) {
        connection.send(content: data, completion: .contentProcessed { _ in
            switch after {
            case .close: connection.cancel()
            case .closeLater: self.queue.asyncAfter(deadline: .now() + 0.3) { connection.cancel() }
            case .stay: break
            }
        })
    }
}
