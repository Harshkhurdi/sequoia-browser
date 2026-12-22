import Foundation
import Network
import os

/// Errors thrown by ``LoopbackFixtureServer`` during startup or lifecycle management.
public enum FixtureServerError: Error, Sendable, CustomStringConvertible {
    case alreadyStarted
    case bindFailed(String)
    case missingAssignedPort
    case startupCancelled

    public var description: String {
        switch self {
        case .alreadyStarted:
            return "LoopbackFixtureServer is already running."
        case .bindFailed(let reason):
            return "LoopbackFixtureServer failed to bind on 127.0.0.1: \(reason)"
        case .missingAssignedPort:
            return "LoopbackFixtureServer became ready without an OS-assigned ephemeral port."
        case .startupCancelled:
            return "LoopbackFixtureServer startup was cancelled before binding."
        }
    }
}

/// Snapshot of an incoming HTTP request recorded by ``LoopbackFixtureServer``.
public struct RecordedFixtureRequest: Sendable, Equatable {
    public let method: String
    /// Raw request-target exactly as sent on the HTTP request line (e.g. `/a%20b?a=1&b=2`).
    public let rawTarget: String
    /// Raw path portion before `?` (no percent-decoding performed).
    public let rawPath: String
    /// Raw query portion after `?`, or empty string if absent.
    public let rawQuery: String
    /// Lowercased HTTP header names mapped to their values.
    public let headers: [String: String]
    /// Raw UTF-8 decoded body string, if any.
    public let bodyString: String

    public init(
        method: String,
        rawTarget: String,
        rawPath: String,
        rawQuery: String,
        headers: [String: String],
        bodyString: String
    ) {
        self.method = method
        self.rawTarget = rawTarget
        self.rawPath = rawPath
        self.rawQuery = rawQuery
        self.headers = headers
        self.bodyString = bodyString
    }
}

/// Custom HTTP response model for optional route overrides in tests.
public struct FixtureHTTPResponse: Sendable {
    public let statusCode: Int
    public let reasonPhrase: String
    public let headers: [(String, String)]
    public let body: Data

    public init(
        statusCode: Int = 200,
        reasonPhrase: String? = nil,
        headers: [(String, String)] = [],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase ?? Self.defaultReasonPhrase(for: statusCode)
        self.headers = headers
        self.body = body
    }

    public static func html(
        _ html: String,
        statusCode: Int = 200,
        extraHeaders: [(String, String)] = []
    ) -> FixtureHTTPResponse {
        var headers: [(String, String)] = [
            ("Content-Type", "text/html; charset=utf-8"),
            ("Cache-Control", "no-store"),
        ]
        headers.append(contentsOf: extraHeaders)
        return FixtureHTTPResponse(
            statusCode: statusCode,
            headers: headers,
            body: Data(html.utf8)
        )
    }

    public static func text(
        _ text: String,
        statusCode: Int = 200,
        extraHeaders: [(String, String)] = []
    ) -> FixtureHTTPResponse {
        var headers: [(String, String)] = [
            ("Content-Type", "text/plain; charset=utf-8"),
            ("Cache-Control", "no-store"),
        ]
        headers.append(contentsOf: extraHeaders)
        return FixtureHTTPResponse(
            statusCode: statusCode,
            headers: headers,
            body: Data(text.utf8)
        )
    }

    private static func defaultReasonPhrase(for code: Int) -> String {
        switch code {
        case 200: return "OK"
        case 204: return "No Content"
        case 302: return "Found"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 500: return "Internal Server Error"
        default: return "Status \(code)"
        }
    }
}

/// Lightweight, Swift 6 strict-concurrency HTTP/1.1 test fixture server using Apple's `Network` framework.
///
/// Always binds strictly to `127.0.0.1` on an OS-allocated ephemeral port (`0`).
/// Multiple independent instances can run concurrently on separate ephemeral ports to
/// represent distinct web origins (e.g. Origin A and Origin B) for storage isolation tests.
public final class LoopbackFixtureServer: Sendable {
    /// Human-readable label for diagnostics and multi-origin tests (e.g. `"origin-a"`).
    public let label: String

    private let customHandler: (@Sendable (RecordedFixtureRequest) -> FixtureHTTPResponse?)?
    private let queue: DispatchQueue
    private let state: OSAllocatedUnfairLock<ServerState>
    private let handles: LockedNetworkHandles

    private struct ServerState: Sendable {
        var isRunning: Bool = false
        var port: UInt16 = 0
        var pathCounts: [String: Int] = [:]
        var totalRequests: Int = 0
        var postSubmissions: Int = 0
        var loadSequence: UInt64 = 0
        var recordedRequests: [RecordedFixtureRequest] = []
    }

    private final class LockedNetworkHandles: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<Handles>(initialState: Handles())

        struct Handles {
            var listener: NWListener?
            var connections: [UUID: NWConnection] = [:]
            var streamingTasks: [UUID: Task<Void, Never>] = [:]
        }

        func setListener(_ listener: NWListener?) {
            lock.withLock { $0.listener = listener }
        }

        func addConnection(_ connection: NWConnection, id: UUID) {
            lock.withLock { $0.connections[id] = connection }
        }

        func removeConnection(id: UUID) {
            lock.withLock {
                _ = $0.connections.removeValue(forKey: id)
                if let task = $0.streamingTasks.removeValue(forKey: id) {
                    task.cancel()
                }
            }
        }

        func setStreamingTask(_ task: Task<Void, Never>, forConnectionID id: UUID) {
            lock.withLock { $0.streamingTasks[id] = task }
        }

        func cancelAll() {
            let snapshot: (NWListener?, [NWConnection], [Task<Void, Never>]) = lock.withLock { handles in
                let listener = handles.listener
                let connections = Array(handles.connections.values)
                let tasks = Array(handles.streamingTasks.values)
                handles.listener = nil
                handles.connections.removeAll()
                handles.streamingTasks.removeAll()
                return (listener, connections, tasks)
            }

            for task in snapshot.2 {
                task.cancel()
            }
            if let listener = snapshot.0 {
                listener.stateUpdateHandler = nil
                listener.newConnectionHandler = nil
                listener.cancel()
            }
            for connection in snapshot.1 {
                connection.stateUpdateHandler = nil
                connection.cancel()
            }
        }
    }

    private final class StartupGate: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<Bool>(initialState: false)
        private let continuation: CheckedContinuation<URL, Error>

        init(_ continuation: CheckedContinuation<URL, Error>) {
            self.continuation = continuation
        }

        func resume(returning url: URL) {
            let shouldResume = lock.withLock { resumed -> Bool in
                if resumed { return false }
                resumed = true
                return true
            }
            if shouldResume {
                continuation.resume(returning: url)
            }
        }

        func resume(throwing error: Error) {
            let shouldResume = lock.withLock { resumed -> Bool in
                if resumed { return false }
                resumed = true
                return true
            }
            if shouldResume {
                continuation.resume(throwing: error)
            }
        }
    }

    public init(
        label: String = "default",
        customHandler: (@Sendable (RecordedFixtureRequest) -> FixtureHTTPResponse?)? = nil
    ) {
        self.label = label
        self.customHandler = customHandler
        self.queue = DispatchQueue(
            label: "local.sequoia.browser.tests.fixture.\(label).\(UUID().uuidString)",
            qos: .userInitiated
        )
        self.state = OSAllocatedUnfairLock(initialState: ServerState())
        self.handles = LockedNetworkHandles()
    }

    deinit {
        stop()
    }

    // MARK: - Public Properties & Counters

    /// The OS-assigned ephemeral TCP port on `127.0.0.1`, or `0` when not running.
    public var port: UInt16 {
        state.withLock { $0.port }
    }

    /// Whether the listener is currently active.
    public var isRunning: Bool {
        state.withLock { $0.isRunning }
    }

    /// Base loopback URL (e.g. `http://127.0.0.1:<port>`).
    public var baseURL: URL {
        let currentPort = port
        guard let url = URL(string: "http://127.0.0.1:\(currentPort)") else {
            preconditionFailure("Failed to construct loopback URL for port \(currentPort)")
        }
        return url
    }

    /// Builds a URL against this server while preserving percent-encoding in `pathAndQuery`.
    public func url(for pathAndQuery: String) -> URL {
        let normalized = pathAndQuery.hasPrefix("/") ? pathAndQuery : "/\(pathAndQuery)"
        guard let url = URL(string: "\(baseURL.absoluteString)\(normalized)") else {
            preconditionFailure("Invalid fixture URL pathAndQuery: \(pathAndQuery)")
        }
        return url
    }

    /// Number of HTTP requests observed for `path` (path without query string, e.g. `"/page-a"`).
    public func requestCount(forPath path: String) -> Int {
        let normalizedPath = Self.stripQuery(from: path)
        return state.withLock { $0.pathCounts[normalizedPath, default: 0] }
    }

    /// Total number of HTTP requests observed across all paths since start or last reset.
    public var totalRequestCount: Int {
        state.withLock { $0.totalRequests }
    }

    /// Total number of `POST /form-submit` submissions observed since start or last reset.
    public var postSubmissionCount: Int {
        state.withLock { $0.postSubmissions }
    }

    /// Snapshot of all requests recorded since start or last reset.
    public func recordedRequests() -> [RecordedFixtureRequest] {
        state.withLock { $0.recordedRequests }
    }

    /// Resets per-path request counts, total request count, POST submission count, and recorded history.
    public func resetCounts() {
        state.withLock { s in
            s.pathCounts.removeAll()
            s.totalRequests = 0
            s.postSubmissions = 0
            s.recordedRequests.removeAll()
        }
    }

    // MARK: - Lifecycle

    /// Starts listening strictly on `127.0.0.1` using an OS-assigned ephemeral port (`0`).
    ///
    /// Prints the bound loopback URL for test diagnostics and returns `baseURL`.
    @discardableResult
    public func start() async throws -> URL {
        let alreadyRunning = state.withLock { $0.isRunning }
        if alreadyRunning {
            throw FixtureServerError.alreadyStarted
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: .ipv4(.loopback),
            port: .any
        )

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw FixtureServerError.bindFailed(error.localizedDescription)
        }

        handles.setListener(listener)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let gate = StartupGate(continuation)

                listener.newConnectionHandler = { [weak self] connection in
                    self?.handleNewConnection(connection)
                }

                listener.stateUpdateHandler = { [weak self] newState in
                    guard let self else {
                        listener.cancel()
                        gate.resume(throwing: FixtureServerError.startupCancelled)
                        return
                    }

                    switch newState {
                    case .ready:
                        guard let assignedPort = listener.port?.rawValue, assignedPort > 0 else {
                            self.stop()
                            gate.resume(throwing: FixtureServerError.missingAssignedPort)
                            return
                        }
                        self.state.withLock { s in
                            s.isRunning = true
                            s.port = assignedPort
                        }
                        let boundURL = self.baseURL
                        print("[LoopbackFixtureServer:\(self.label)] listening on \(boundURL.absoluteString)")
                        gate.resume(returning: boundURL)

                    case .waiting(let error):
                        // Under sandbox restrictions or unavailable bind interfaces, NWListener may enter
                        // `.waiting` instead of `.failed`. Fail fast rather than hanging tests.
                        let isAlreadyRunning = self.state.withLock { $0.isRunning }
                        if !isAlreadyRunning {
                            self.stop()
                            gate.resume(throwing: FixtureServerError.bindFailed(error.localizedDescription))
                        }

                    case .failed(let error):
                        self.stop()
                        gate.resume(throwing: FixtureServerError.bindFailed(error.localizedDescription))

                    case .cancelled:
                        let wasRunning = self.state.withLock { s -> Bool in
                            let previous = s.isRunning
                            s.isRunning = false
                            s.port = 0
                            return previous
                        }
                        if !wasRunning {
                            gate.resume(throwing: FixtureServerError.startupCancelled)
                        }

                    case .setup:
                        break

                    @unknown default:
                        break
                    }
                }

                listener.start(queue: self.queue)
            }
        } onCancel: { [weak self] in
            self?.stop()
        }
    }

    /// Stops the listener, cancels all active connections and streaming tasks, and releases the port.
    ///
    /// Safe to invoke multiple times and from `tearDown`.
    public func stop() {
        state.withLock { s in
            s.isRunning = false
            s.port = 0
        }
        handles.cancelAll()
    }

    // MARK: - Connection Handling

    private func handleNewConnection(_ connection: NWConnection) {
        let connectionID = UUID()
        handles.addConnection(connection, id: connectionID)

        connection.stateUpdateHandler = { [weak self] connState in
            guard let self else { return }
            switch connState {
            case .failed, .cancelled:
                self.handles.removeConnection(id: connectionID)
            default:
                break
            }
        }

        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, id: connectionID, accumulated: Data())
    }

    private static let maxRequestBytes = 2 * 1024 * 1024
    private static let headerDelimiter = Data("\r\n\r\n".utf8)

    private func receiveHTTPRequest(
        on connection: NWConnection,
        id connectionID: UUID,
        accumulated: Data
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }

            if error != nil {
                self.finishConnection(connection, id: connectionID)
                return
            }

            var buffer = accumulated
            if let data, !data.isEmpty {
                buffer.append(data)
            }

            if buffer.count > Self.maxRequestBytes {
                let response = FixtureHTTPResponse.text("Request too large", statusCode: 400)
                self.sendResponse(response, on: connection, id: connectionID)
                return
            }

            switch Self.parseRequestIfComplete(buffer) {
            case .incomplete:
                if isComplete {
                    if buffer.isEmpty {
                        self.finishConnection(connection, id: connectionID)
                    } else {
                        let response = FixtureHTTPResponse.text("Incomplete HTTP request", statusCode: 400)
                        self.sendResponse(response, on: connection, id: connectionID)
                    }
                } else {
                    self.receiveHTTPRequest(on: connection, id: connectionID, accumulated: buffer)
                }

            case .malformed:
                let response = FixtureHTTPResponse.text("Malformed HTTP request", statusCode: 400)
                self.sendResponse(response, on: connection, id: connectionID)

            case .complete(let request):
                self.dispatchRequest(request, on: connection, id: connectionID)
            }
        }
    }

    private enum ParseResult {
        case incomplete
        case malformed
        case complete(RecordedFixtureRequest)
    }

    private static func parseRequestIfComplete(_ buffer: Data) -> ParseResult {
        guard let headerEndRange = buffer.range(of: headerDelimiter) else {
            return .incomplete
        }

        let headerData = buffer[..<headerEndRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return .malformed
        }

        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .malformed
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count >= 2 else {
            return .malformed
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let name = line[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        guard contentLength >= 0 else {
            return .malformed
        }

        let bodyStart = headerEndRange.upperBound
        let availableBodyBytes = buffer.count - bodyStart
        if availableBodyBytes < contentLength {
            return .incomplete
        }

        let bodySlice = buffer[bodyStart..<(bodyStart + contentLength)]
        let bodyString = String(data: bodySlice, encoding: .utf8) ?? ""

        let (rawPath, rawQuery) = splitRawTarget(rawTarget)
        let request = RecordedFixtureRequest(
            method: method,
            rawTarget: rawTarget,
            rawPath: rawPath,
            rawQuery: rawQuery,
            headers: headers,
            bodyString: bodyString
        )
        return .complete(request)
    }

    private func dispatchRequest(
        _ request: RecordedFixtureRequest,
        on connection: NWConnection,
        id connectionID: UUID
    ) {
        // Control endpoints do not pollute page request counters.
        if request.rawPath == "/__stats" {
            struct StatsPayload: Encodable, Sendable {
                let requests: [String: Int]
                let totalRequests: Int
                let postSubmissions: Int
            }
            let stats = state.withLock { s in
                StatsPayload(
                    requests: s.pathCounts,
                    totalRequests: s.totalRequests,
                    postSubmissions: s.postSubmissions
                )
            }
            let payload = (try? JSONEncoder().encode(stats)) ?? Data("{}".utf8)
            let response = FixtureHTTPResponse(
                statusCode: 200,
                headers: [
                    ("Content-Type", "application/json; charset=utf-8"),
                    ("Cache-Control", "no-store"),
                ],
                body: payload
            )
            sendResponse(response, on: connection, id: connectionID)
            return
        }

        if request.rawPath == "/__reset" {
            resetCounts()
            let response = FixtureHTTPResponse(
                statusCode: 200,
                headers: [
                    ("Content-Type", "application/json; charset=utf-8"),
                    ("Cache-Control", "no-store"),
                ],
                body: Data("{\"ok\":true}".utf8)
            )
            sendResponse(response, on: connection, id: connectionID)
            return
        }

        let counters: (pathCount: Int, totalCount: Int, loadID: String, postCount: Int) = state.withLock { s in
            s.totalRequests += 1
            s.pathCounts[request.rawPath, default: 0] += 1
            s.loadSequence += 1
            if request.method == "POST" && request.rawPath == "/form-submit" {
                s.postSubmissions += 1
            }
            s.recordedRequests.append(request)

            let pathSlug = request.rawPath
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .replacingOccurrences(of: "/", with: "-")
            let slug = pathSlug.isEmpty ? "home" : pathSlug
            let loadID = "\(slug)-\(s.loadSequence)-\(UUID().uuidString.prefix(8))"
            return (
                s.pathCounts[request.rawPath, default: 1],
                s.totalRequests,
                loadID,
                s.postSubmissions
            )
        }

        if let customHandler, let customResponse = customHandler(request) {
            sendResponse(customResponse, on: connection, id: connectionID)
            return
        }

        if request.rawPath == "/download/slow.txt" {
            sendSlowDownload(on: connection, id: connectionID)
            return
        }

        let response = routeRequest(
            request,
            pathCount: counters.pathCount,
            totalCount: counters.totalCount,
            loadID: counters.loadID,
            postCount: counters.postCount
        )
        sendResponse(response, on: connection, id: connectionID)
    }

    // MARK: - Built-in Routes

    private func routeRequest(
        _ request: RecordedFixtureRequest,
        pathCount: Int,
        totalCount: Int,
        loadID: String,
        postCount: Int
    ) -> FixtureHTTPResponse {
        let path = request.rawPath

        switch path {
        case "/":
            return renderHomePage(pathCount: pathCount, totalCount: totalCount, loadID: loadID)

        case "/page-a":
            return renderScrollablePage(
                title: "Fixture Page A",
                heading: "Page A",
                pathCount: pathCount,
                loadID: loadID
            )

        case "/page-b":
            return renderScrollablePage(
                title: "Fixture Page B",
                heading: "Page B",
                pathCount: pathCount,
                loadID: loadID
            )

        case "/redirect":
            let location = "/redirect-target?from=redirect#done"
            let html = """
            <!doctype html>
            <html lang="en">
            <head><meta charset="utf-8"><title>Redirecting</title></head>
            <body><p>Redirecting to <a href="\(location)">\(location)</a></p></body>
            </html>
            """
            return FixtureHTTPResponse(
                statusCode: 302,
                reasonPhrase: "Found",
                headers: [
                    ("Location", location),
                    ("Content-Type", "text/html; charset=utf-8"),
                    ("Cache-Control", "no-store"),
                ],
                body: Data(html.utf8)
            )

        case "/redirect-target":
            return renderRedirectTarget(request: request, pathCount: pathCount, loadID: loadID)

        case "/storage":
            return renderStoragePage(loadID: loadID)

        case "/popup-opener":
            return renderPopupOpenerPage(loadID: loadID)

        case "/popup-target":
            return renderPopupTargetPage(loadID: loadID)

        case "/form-post":
            return renderFormPostPage(postCount: postCount, loadID: loadID)

        case "/form-submit":
            return renderFormSubmitPage(request: request, postCount: postCount, loadID: loadID)

        case "/download/sample.txt":
            let payload = "Sequoia Browser benign sample download payload.\nOrigin: \(label)\nDeterministic fixture content.\n"
            return FixtureHTTPResponse.text(
                payload,
                extraHeaders: [
                    ("Content-Disposition", "attachment; filename=\"sample.txt\""),
                ]
            )

        case "/download/unsafe-name":
            let payload = "Sequoia Browser benign unsafe-filename sanitization fixture.\nOrigin: \(label)\n"
            return FixtureHTTPResponse.text(
                payload,
                extraHeaders: [
                    ("Content-Disposition", "attachment; filename=\"../../evil.txt\""),
                ]
            )

        case "/find-page":
            return renderFindPage(loadID: loadID)

        case "/favicon.ico":
            return FixtureHTTPResponse(statusCode: 204, headers: [("Cache-Control", "no-store")])

        default:
            if path == "/a%20b" || path.hasPrefix("/a%20b/")
                || path == "/echo-path" || path.hasPrefix("/echo-path/")
            {
                return renderEchoPathPage(request: request, pathCount: pathCount, loadID: loadID)
            }

            if path.hasPrefix("/private-canary/") {
                let rawToken = String(path.dropFirst("/private-canary/".count))
                let decodedToken = rawToken.removingPercentEncoding ?? rawToken
                return renderPrivateCanaryPage(token: decodedToken, loadID: loadID)
            }

            let html = """
            <!doctype html>
            <html lang="en">
            <head><meta charset="utf-8"><title>404 Not Found</title></head>
            <body>
              <h1>404 Not Found</h1>
              <p id="missing-path">\(Self.escapeHTML(request.rawTarget))</p>
            </body>
            </html>
            """
            return FixtureHTTPResponse.html(html, statusCode: 404)
        }
    }

    // MARK: - Synthetic HTML Renderers

    private func renderHomePage(pathCount: Int, totalCount: Int, loadID: String) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Fixture Home</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Fixture Home</h1>
          <p>Server: <span id="server-label">\(Self.escapeHTML(label))</span></p>
          <p>Home requests: <span id="request-count">\(pathCount)</span></p>
          <p>Total requests: <span id="total-request-count">\(totalCount)</span></p>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <nav>
            <ul>
              <li><a href="/page-a">Page A</a></li>
              <li><a href="/page-b">Page B</a></li>
              <li><a href="/redirect">Redirect</a></li>
              <li><a href="/a%20b?a=1&amp;b=2">Percent-Encoded Path</a></li>
              <li><a href="/echo-path/sample%20segment?k=v">Echo Path</a></li>
              <li><a href="/storage">Storage</a></li>
              <li><a href="/popup-opener">Popup Opener</a></li>
              <li><a href="/form-post">Form POST</a></li>
              <li><a href="/download/sample.txt">Download Sample</a></li>
              <li><a href="/download/unsafe-name">Download Unsafe Name</a></li>
              <li><a href="/find-page">Find Page</a></li>
            </ul>
          </nav>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderScrollablePage(
        title: String,
        heading: String,
        pathCount: Int,
        loadID: String
    ) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>\(Self.escapeHTML(title))</title>
          <style>
            body { font-family: -apple-system, sans-serif; margin: 24px; }
            #tall-spacer { height: 3000px; background: linear-gradient(#f5f5f5, #dcdcdc); }
          </style>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>\(Self.escapeHTML(heading))</h1>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <p>Request count: <span id="request-count">\(pathCount)</span></p>
          <label for="draft-field">Draft:</label>
          <input id="draft-field" name="draft" type="text" value="" autocomplete="off" />
          <div id="tall-spacer"></div>
          <p id="bottom-marker">End of \(Self.escapeHTML(heading))</p>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderRedirectTarget(
        request: RecordedFixtureRequest,
        pathCount: Int,
        loadID: String
    ) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Redirect Target</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Redirect Target</h1>
          <p>Raw target: <span id="raw-target">\(Self.escapeHTML(request.rawTarget))</span></p>
          <p>Raw query: <span id="raw-query">\(Self.escapeHTML(request.rawQuery))</span></p>
          <p>Request count: <span id="request-count">\(pathCount)</span></p>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <p>Window href: <span id="location-href"></span></p>
          <p>Window hash: <span id="location-hash"></span></p>
          <script>
            document.getElementById('location-href').textContent = window.location.href;
            document.getElementById('location-hash').textContent = window.location.hash;
          </script>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderEchoPathPage(
        request: RecordedFixtureRequest,
        pathCount: Int,
        loadID: String
    ) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Echo Path</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Echo Path</h1>
          <p>Raw target: <span id="raw-target">\(Self.escapeHTML(request.rawTarget))</span></p>
          <p>Raw path: <span id="raw-path">\(Self.escapeHTML(request.rawPath))</span></p>
          <p>Raw query: <span id="raw-query">\(Self.escapeHTML(request.rawQuery))</span></p>
          <p>Request count: <span id="request-count">\(pathCount)</span></p>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <p>JS href: <span id="js-href"></span></p>
          <p>JS pathname: <span id="js-pathname"></span></p>
          <p>JS search: <span id="js-search"></span></p>
          <script>
            document.getElementById('js-href').textContent = window.location.href;
            document.getElementById('js-pathname').textContent = window.location.pathname;
            document.getElementById('js-search').textContent = window.location.search;
          </script>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderStoragePage(loadID: String) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Storage Fixture</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Storage Fixture</h1>
          <p>Server: <span id="server-label">\(Self.escapeHTML(label))</span></p>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <p>Origin: <span id="storage-origin"></span></p>
          <script>
            document.getElementById('storage-origin').textContent = window.location.origin;

            (function () {
              const DB_NAME = 'sequoia_fixture_db';
              const STORE_NAME = 'kv';

              function openDB() {
                return new Promise((resolve, reject) => {
                  const req = indexedDB.open(DB_NAME, 1);
                  req.onupgradeneeded = () => {
                    const db = req.result;
                    if (!db.objectStoreNames.contains(STORE_NAME)) {
                      db.createObjectStore(STORE_NAME);
                    }
                  };
                  req.onsuccess = () => resolve(req.result);
                  req.onerror = () => reject(req.error || new Error('IndexedDB open failed'));
                });
              }

              function setCookie(name, value) {
                document.cookie = encodeURIComponent(name) + '=' + encodeURIComponent(value) + '; path=/; SameSite=Lax';
                return getCookie(name);
              }

              function getCookie(name) {
                const target = encodeURIComponent(name) + '=';
                const pairs = document.cookie ? document.cookie.split('; ') : [];
                for (const pair of pairs) {
                  if (pair.startsWith(target)) {
                    return decodeURIComponent(pair.slice(target.length));
                  }
                }
                return null;
              }

              function setLocal(key, value) {
                window.localStorage.setItem(key, value);
                return window.localStorage.getItem(key);
              }

              function getLocal(key) {
                return window.localStorage.getItem(key);
              }

              async function setIDB(key, value) {
                const db = await openDB();
                return new Promise((resolve, reject) => {
                  const tx = db.transaction(STORE_NAME, 'readwrite');
                  tx.objectStore(STORE_NAME).put(value, key);
                  tx.oncomplete = () => { db.close(); resolve(value); };
                  tx.onerror = () => { db.close(); reject(tx.error || new Error('IndexedDB write failed')); };
                  tx.onabort = () => { db.close(); reject(tx.error || new Error('IndexedDB write aborted')); };
                });
              }

              async function getIDB(key) {
                const db = await openDB();
                return new Promise((resolve, reject) => {
                  const tx = db.transaction(STORE_NAME, 'readonly');
                  const req = tx.objectStore(STORE_NAME).get(key);
                  let result = null;
                  req.onsuccess = () => { result = req.result === undefined ? null : req.result; };
                  tx.oncomplete = () => { db.close(); resolve(result); };
                  tx.onerror = () => { db.close(); reject(tx.error || new Error('IndexedDB read failed')); };
                  tx.onabort = () => { db.close(); reject(tx.error || new Error('IndexedDB read aborted')); };
                });
              }

              async function writeAll(token) {
                const cookie = setCookie('sequoia_cookie', token);
                const localStorageValue = setLocal('sequoia_ls', token);
                const indexedDBValue = await setIDB('sequoia_idb', token);
                return {
                  origin: window.location.origin,
                  cookie: cookie,
                  localStorage: localStorageValue,
                  indexedDB: indexedDBValue
                };
              }

              async function readAll() {
                const cookie = getCookie('sequoia_cookie');
                const localStorageValue = getLocal('sequoia_ls');
                const indexedDBValue = await getIDB('sequoia_idb');
                return {
                  origin: window.location.origin,
                  cookie: cookie,
                  localStorage: localStorageValue,
                  indexedDB: indexedDBValue
                };
              }

              window.sequoiaStorage = {
                setCookie,
                getCookie,
                allCookies: () => document.cookie,
                setLocal,
                getLocal,
                setIDB,
                getIDB,
                writeAll,
                readAll
              };
            })();
          </script>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderPopupOpenerPage(loadID: String) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Popup Opener</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Popup Opener</h1>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <button id="open-popup-btn" type="button">Open Popup via window.open</button>
          <a id="open-popup-link" target="_blank" rel="opener" href="/popup-target">Open Popup via Link</a>
          <script>
            window.lastOpenedPopup = null;
            window.openFixturePopup = function (path) {
              window.lastOpenedPopup = window.open(path || '/popup-target', '_blank', 'width=640,height=480');
              return window.lastOpenedPopup !== null;
            };
            document.getElementById('open-popup-btn').addEventListener('click', function () {
              window.openFixturePopup('/popup-target');
            });
          </script>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderPopupTargetPage(loadID: String) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Popup Target</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Popup Target</h1>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <p>Has opener: <span id="has-opener"></span></p>
          <p>Opener origin: <span id="opener-origin"></span></p>
          <p>Popup origin: <span id="popup-origin"></span></p>
          <p>Cookies: <span id="popup-cookies"></span></p>
          <p>LocalStorage token: <span id="popup-local-token"></span></p>
          <script>
            window.getPopupState = function () {
              const hasOpener = window.opener !== null;
              let openerOrigin = '';
              if (hasOpener) {
                try {
                  openerOrigin = window.opener.location.origin;
                } catch (err) {
                  openerOrigin = 'cross-origin';
                }
              }
              return {
                hasOpener: hasOpener,
                openerOrigin: openerOrigin,
                origin: window.location.origin,
                cookies: document.cookie,
                localStorageToken: window.localStorage.getItem('sequoia_ls') || ''
              };
            };
            (function () {
              const state = window.getPopupState();
              document.getElementById('has-opener').textContent = String(state.hasOpener);
              document.getElementById('opener-origin').textContent = state.openerOrigin;
              document.getElementById('popup-origin').textContent = state.origin;
              document.getElementById('popup-cookies').textContent = state.cookies;
              document.getElementById('popup-local-token').textContent = state.localStorageToken;
            })();
          </script>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderFormPostPage(postCount: Int, loadID: String) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Form POST Fixture</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Form POST Fixture</h1>
          <p>POST submissions so far: <span id="post-count">\(postCount)</span></p>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <form id="post-form" method="POST" action="/form-submit">
            <input id="payload-input" name="payload" type="text" value="sequoia-post-payload" />
            <button id="submit-btn" type="submit">Submit POST</button>
          </form>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderFormSubmitPage(
        request: RecordedFixtureRequest,
        postCount: Int,
        loadID: String
    ) -> FixtureHTTPResponse {
        let title = request.method == "POST" ? "Form Submitted" : "Form Submit GET"
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>\(title)</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>\(title)</h1>
          <p>Method: <span id="http-method">\(Self.escapeHTML(request.method))</span></p>
          <p>POST submissions: <span id="post-count">\(postCount)</span></p>
          <p>Submitted body: <span id="submitted-body">\(Self.escapeHTML(request.bodyString))</span></p>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderFindPage(loadID: String) -> FixtureHTTPResponse {
        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Find Fixture</title>
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Find-in-Page Deterministic Fixture</h1>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <p id="p1">First occurrence of Sequoia needle alpha in this document.</p>
          <p id="p2">First occurrence of Sequoia needle beta for verification.</p>
          <p id="p3">Second occurrence of Sequoia needle alpha appears here.</p>
          <p id="p4">This paragraph holds the Unique phrase for exact single-match checks.</p>
          <p id="p5">Second occurrence of Sequoia needle beta is right here.</p>
          <p id="p6">Third and final Sequoia needle alpha concludes the fixture.</p>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(html)
    }

    private func renderPrivateCanaryPage(token: String, loadID: String) -> FixtureHTTPResponse {
        let safeCookieToken = Self.sanitizeCookieValue(token)
        let escapedHTMLToken = Self.escapeHTML(token)
        let escapedJSToken = Self.escapeJSString(token)

        let html = """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <title>Private Canary \(escapedHTMLToken)</title>
          <meta name="description" content="Private Canary \(escapedHTMLToken)">
        </head>
        <body data-server-label="\(Self.escapeHTML(label))">
          <h1>Private Canary</h1>
          <p>Canary token: <span id="canary-token">\(escapedHTMLToken)</span></p>
          <p>Load ID: <span id="load-id">\(Self.escapeHTML(loadID))</span></p>
          <script>
            (function () {
              const token = "\(escapedJSToken)";
              document.cookie = 'sequoia_canary=' + encodeURIComponent(token) + '; path=/; SameSite=Lax';
              window.localStorage.setItem('sequoia_canary', token);
            })();
          </script>
        </body>
        </html>
        """
        return FixtureHTTPResponse.html(
            html,
            extraHeaders: [
                ("Set-Cookie", "sequoia_canary=\(safeCookieToken); Path=/; SameSite=Lax"),
            ]
        )
    }

    // MARK: - HTTP Response Sending

    private func sendResponse(
        _ response: FixtureHTTPResponse,
        on connection: NWConnection,
        id connectionID: UUID
    ) {
        var headerLines: [String] = [
            "HTTP/1.1 \(response.statusCode) \(response.reasonPhrase)",
            "Content-Length: \(response.body.count)",
            "Connection: close",
        ]
        for (name, value) in response.headers {
            headerLines.append("\(name): \(value)")
        }

        let headerBlock = headerLines.joined(separator: "\r\n") + "\r\n\r\n"
        var wireData = Data(headerBlock.utf8)
        wireData.append(response.body)

        connection.send(
            content: wireData,
            contentContext: .finalMessage,
            isComplete: true,
            completion: .contentProcessed { [weak self] _ in
                self?.finishConnection(connection, id: connectionID)
            }
        )
    }

    /// Streams a benign download slowly in chunks so download-cancellation tests can cancel mid-flight.
    private func sendSlowDownload(on connection: NWConnection, id connectionID: UUID) {
        let chunkCount = 40
        let chunkPayload = Data(repeating: 0x41, count: 1024) // 1 KB of 'A'
        let totalLength = chunkCount * chunkPayload.count

        let headerBlock = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Disposition: attachment; filename=\"slow-sample.txt\"",
            "Cache-Control: no-store",
            "Content-Length: \(totalLength)",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")

        let headerData = Data(headerBlock.utf8)
        let task = Task { [weak self] in
            guard let self else { return }

            let headerSent = await self.sendChunk(headerData, isFinal: false, on: connection)
            guard headerSent else {
                self.finishConnection(connection, id: connectionID)
                return
            }

            for index in 0..<chunkCount {
                if Task.isCancelled {
                    self.finishConnection(connection, id: connectionID)
                    return
                }
                let isFinal = (index == chunkCount - 1)
                let ok = await self.sendChunk(chunkPayload, isFinal: isFinal, on: connection)
                if !ok {
                    self.finishConnection(connection, id: connectionID)
                    return
                }
                if !isFinal {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            self.finishConnection(connection, id: connectionID)
        }
        handles.setStreamingTask(task, forConnectionID: connectionID)
    }

    private func sendChunk(_ data: Data, isFinal: Bool, on connection: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.send(
                content: data,
                contentContext: isFinal ? .finalMessage : .defaultMessage,
                isComplete: isFinal,
                completion: .contentProcessed { error in
                    continuation.resume(returning: error == nil)
                }
            )
        }
    }

    private func finishConnection(_ connection: NWConnection, id connectionID: UUID) {
        handles.removeConnection(id: connectionID)
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    // MARK: - String & Path Helpers

    private static func splitRawTarget(_ rawTarget: String) -> (path: String, query: String) {
        guard let qIndex = rawTarget.firstIndex(of: "?") else {
            return (rawTarget, "")
        }
        let path = String(rawTarget[..<qIndex])
        let query = String(rawTarget[rawTarget.index(after: qIndex)...])
        return (path, query)
    }

    private static func stripQuery(from path: String) -> String {
        if let qIndex = path.firstIndex(of: "?") {
            return String(path[..<qIndex])
        }
        return path
    }

    private static func escapeHTML(_ input: String) -> String {
        var output = ""
        output.reserveCapacity(input.count)
        for ch in input {
            switch ch {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\"": output += "&quot;"
            case "'": output += "&#39;"
            default: output.append(ch)
            }
        }
        return output
    }

    private static func escapeJSString(_ input: String) -> String {
        var output = ""
        output.reserveCapacity(input.count)
        for ch in input {
            switch ch {
            case "\\": output += "\\\\"
            case "\"": output += "\\\""
            case "'": output += "\\'"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "<": output += "\\u003C"
            case ">": output += "\\u003E"
            case "\u{2028}": output += "\\u2028"
            case "\u{2029}": output += "\\u2029"
            default: output.append(ch)
            }
        }
        return output
    }

    private static func sanitizeCookieValue(_ input: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return input.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
