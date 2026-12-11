import Foundation
import OSLog

/// Downloads a catalog wallpaper as one HTTP body that starts at the first
/// byte. Every catalog host serves media over HTTP/2, where URLSession puts
/// range requests for one host on the same connection, so splitting a file
/// only added round trips (a probe, a validation range and the chunks) and a
/// second copy of the file on disk. Measured on the real catalog hosts, one
/// stream was as fast or faster everywhere. A dropped connection continues
/// from the last byte written instead of starting over.
enum CatalogFileDownloader {
    private static let maximumAttemptsWithoutProgress = 3
    private static let maximumResumes = 12
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "AuraFlow",
        category: "CatalogTransfer"
    )

    static func download(
        request: URLRequest,
        session: URLSession,
        progress: CatalogDownloadProgress.Handler? = nil
    ) async throws -> (temporaryURL: URL, response: URLResponse) {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuraFlowTransfer-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: fileURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: fileURL.path])
        }
        var keepFile = false
        defer { if !keepFile { try? FileManager.default.removeItem(at: fileURL) } }

        let relay = CatalogDownloadProgressRelay(handler: progress)
        var body: CatalogBodyStart?
        var failuresWithoutProgress = 0
        var resumes = 0
        let startedAt = Date()
        while true {
            try Task.checkCancellation()
            var attemptRequest = request
            let offset = body?.canResume == true ? fileSize(at: fileURL) : 0
            if let body, offset > 0 {
                attemptRequest.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
                if let validator = body.validator {
                    attemptRequest.setValue(validator, forHTTPHeaderField: "If-Range")
                }
                logger.info("stage=resume offset=\(offset)")
            }
            progress?(.init(phase: .downloading))

            let writer = CatalogBodyWriter(fileURL: fileURL, offset: offset, expectedTotal: body?.totalBytes) { received, total in
                relay.report(received: received, total: total)
            }
            do {
                let outcome = try await writer.run(request: attemptRequest, session: session)
                switch outcome {
                case let .rejected(response):
                    if isRetryableStatus(response.statusCode),
                       failuresWithoutProgress + 1 < maximumAttemptsWithoutProgress {
                        failuresWithoutProgress += 1
                        try await retryDelay(after: failuresWithoutProgress)
                        continue
                    }
                    keepFile = true
                    return (fileURL, response)
                case let .finished(start, received):
                    if start.offset == 0 || body == nil { body = start }
                    if let total = body?.totalBytes, received > total {
                        throw CatalogBodyWriter.ResumeMismatch()
                    }
                    guard let total = body?.totalBytes, received < total else {
                        relay.report(received: received, total: body?.totalBytes, force: true)
                        logger.info("stage=transfer-complete bytes=\(received) elapsed_ms=\(Int(Date().timeIntervalSince(startedAt) * 1_000)) resumes=\(resumes)")
                        keepFile = true
                        return (fileURL, body?.response ?? start.response)
                    }
                    // The server closed the stream early without an error.
                    throw URLError(.networkConnectionLost)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if let start = writer.bodyStart, start.offset == 0 || body == nil { body = start }
                // A different file or position cannot be stitched together;
                // the next attempt starts from the first byte.
                if error is CatalogBodyWriter.ResumeMismatch { body = nil }
                let madeProgress = writer.receivedThisAttempt > 0
                failuresWithoutProgress = madeProgress ? 0 : failuresWithoutProgress + 1
                resumes += 1
                guard isRetryableDownloadError(error),
                      failuresWithoutProgress < maximumAttemptsWithoutProgress,
                      resumes <= maximumResumes else {
                    throw error
                }
                try await retryDelay(after: failuresWithoutProgress)
            }
        }
    }

    private static func retryDelay(after failures: Int) async throws {
        let milliseconds = UInt64(250 * max(failures, 1))
        try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    static func isRetryableDownloadError(_ error: Error) -> Bool {
        if error is CatalogBodyWriter.ResumeMismatch { return true }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut,
             .networkConnectionLost,
             .notConnectedToInternet,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .resourceUnavailable:
            return true
        default:
            return false
        }
    }

    static func isRetryableStatus(_ statusCode: Int) -> Bool {
        statusCode == 408
            || statusCode == 425
            || statusCode == 429
            || (500...599).contains(statusCode)
    }

    private static func fileSize(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// What the response that began (or restarted) the body said about it.
struct CatalogBodyStart: @unchecked Sendable {
    let response: HTTPURLResponse
    /// Where this response's bytes begin in the file.
    let offset: Int64
    let totalBytes: Int64?
    /// A strong ETag or Last-Modified date the server can check on resume.
    let validator: String?
    /// Only an unencoded body maps byte for byte onto a Range request.
    let canResume: Bool

    init(response: HTTPURLResponse, offset: Int64, totalBytes: Int64?) {
        self.response = response
        self.offset = offset
        self.totalBytes = totalBytes
        let etag = response.value(forHTTPHeaderField: "ETag")
        if let etag, !etag.hasPrefix("W/") {
            validator = etag
        } else {
            validator = response.value(forHTTPHeaderField: "Last-Modified")
        }
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity"
        canResume = encoding == "identity"
            && response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() != "none"
    }
}

/// Streams one response body into a file the caller owns. Unlike a download
/// task, the bytes already written survive a dropped connection, so the next
/// attempt can ask for the rest with a Range request.
final class CatalogBodyWriter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Outcome {
        /// The body ended. `received` counts every byte now in the file.
        case finished(CatalogBodyStart, received: Int64)
        /// A status the caller must handle; its body was not written.
        case rejected(HTTPURLResponse)
    }

    /// The server answered a resume with a different file or position.
    struct ResumeMismatch: Error {}

    typealias Update = @Sendable (Int64, Int64?) -> Void

    private static let flushBytes = 512 * 1024
    private let fileURL: URL
    private let requestedOffset: Int64
    private let expectedTotal: Int64?
    private let update: Update
    private let lock = NSLock()
    private var handle: FileHandle?
    private var pending = Data()
    private var written: Int64 = 0
    private var start: CatalogBodyStart?
    private var rejectedResponse: HTTPURLResponse?
    private var failure: Error?
    private var attemptBytes: Int64 = 0
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Outcome, Error>?
    private var cancelled = false

    init(fileURL: URL, offset: Int64, expectedTotal: Int64?, update: @escaping Update) {
        self.fileURL = fileURL
        self.requestedOffset = offset
        self.expectedTotal = expectedTotal
        self.update = update
    }

    var bodyStart: CatalogBodyStart? { lock.withLock { start } }
    var receivedThisAttempt: Int64 { lock.withLock { attemptBytes } }

    func run(request: URLRequest, session: URLSession) async throws -> Outcome {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !cancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                let task = session.dataTask(with: request)
                task.delegate = self
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            let task = lock.withLock {
                cancelled = true
                return self.task
            }
            task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse else {
            lock.withLock { failure = URLError(.badServerResponse) }
            completionHandler(.cancel)
            return
        }
        do {
            let start = try bodyStart(for: http)
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.truncate(atOffset: UInt64(start.offset))
            try handle.seek(toOffset: UInt64(start.offset))
            lock.withLock {
                self.start = start
                self.handle = handle
                written = start.offset
            }
            update(start.offset, start.totalBytes)
            completionHandler(.allow)
        } catch let error as Rejection {
            lock.withLock { rejectedResponse = error.response }
            completionHandler(.cancel)
        } catch {
            lock.withLock { failure = error }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        pending.append(data)
        attemptBytes += Int64(data.count)
        written += Int64(data.count)
        let received = written
        let total = start?.totalBytes
        var writeError: Error?
        if pending.count >= Self.flushBytes {
            writeError = flushLocked()
        }
        if let writeError, failure == nil { failure = writeError }
        lock.unlock()
        if writeError != nil {
            dataTask.cancel()
            return
        }
        update(received, total)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let flushError = flushLocked()
        try? handle?.close()
        handle = nil
        self.task = nil
        let continuation = self.continuation
        self.continuation = nil
        let outcome: Result<Outcome, Error>
        if cancelled {
            outcome = .failure(CancellationError())
        } else if let rejectedResponse {
            outcome = .success(.rejected(rejectedResponse))
        } else if let failure = failure ?? flushError ?? error {
            outcome = .failure(failure)
        } else if let start {
            outcome = .success(.finished(start, received: written))
        } else {
            outcome = .failure(URLError(.badServerResponse))
        }
        lock.unlock()
        continuation?.resume(with: outcome)
    }

    private struct Rejection: Error { let response: HTTPURLResponse }

    private func bodyStart(for response: HTTPURLResponse) throws -> CatalogBodyStart {
        guard (200...299).contains(response.statusCode) else { throw Rejection(response: response) }
        guard response.statusCode == 206 else {
            // A full body: the server ignored or refused the Range, so the
            // file starts over from the first byte.
            let length = response.expectedContentLength
            return CatalogBodyStart(response: response, offset: 0, totalBytes: length > 0 ? length : nil)
        }
        guard let contentRange = Self.contentRange(response) else { throw ResumeMismatch() }
        guard contentRange.lowerBound == requestedOffset,
              expectedTotal == nil || contentRange.totalBytes == nil || contentRange.totalBytes == expectedTotal
        else { throw ResumeMismatch() }
        return CatalogBodyStart(response: response, offset: contentRange.lowerBound, totalBytes: contentRange.totalBytes ?? expectedTotal)
    }

    private func flushLocked() -> Error? {
        guard !pending.isEmpty, let handle else { return nil }
        do {
            try handle.write(contentsOf: pending)
            pending.removeAll(keepingCapacity: true)
            return nil
        } catch {
            return error
        }
    }

    static func contentRange(_ response: HTTPURLResponse) -> (lowerBound: Int64, upperBound: Int64, totalBytes: Int64?)? {
        guard let value = response.value(forHTTPHeaderField: "Content-Range") else { return nil }
        let parts = value.replacingOccurrences(of: "bytes ", with: "").split(separator: "/")
        guard parts.count == 2 else { return nil }
        let bounds = parts[0].split(separator: "-")
        guard bounds.count == 2, let lower = Int64(bounds[0]), let upper = Int64(bounds[1]) else { return nil }
        return (lower, upper, Int64(parts[1]))
    }
}
