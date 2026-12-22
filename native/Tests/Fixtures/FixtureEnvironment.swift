import Foundation
import XCTest

/// JSON payload returned by `/__stats` on both `fixture_server.py` and `LoopbackFixtureServer`.
public struct FixtureServerStats: Sendable, Equatable, Decodable {
    public let requests: [String: Int]
    public let totalRequests: Int
    public let postSubmissions: Int

    public init(requests: [String: Int], totalRequests: Int, postSubmissions: Int) {
        self.requests = requests
        self.totalRequests = totalRequests
        self.postSubmissions = postSubmissions
    }

    public func requestCount(forPath path: String) -> Int {
        let stripped: String
        if let qIndex = path.firstIndex(of: "?") {
            stripped = String(path[..<qIndex])
        } else {
            stripped = path
        }
        return requests[stripped, default: 0]
    }
}

/// Errors thrown by ``FixtureEndpointClient`` when contacting a loopback fixture server.
public enum FixtureClientError: Error, Sendable, CustomStringConvertible {
    case invalidEndpointURL(String)
    case nonLoopbackEndpoint(String)
    case unexpectedHTTPStatus(Int, URL)

    public var description: String {
        switch self {
        case .invalidEndpointURL(let raw):
            return "Invalid fixture endpoint URL: \(raw)"
        case .nonLoopbackEndpoint(let raw):
            return "Refusing non-loopback fixture endpoint URL: \(raw)"
        case .unexpectedHTTPStatus(let code, let url):
            return "Fixture endpoint \(url.absoluteString) returned unexpected HTTP status \(code)"
        }
    }
}

/// Lightweight HTTP client for a single loopback fixture origin (`Origin A` or `Origin B`).
public final class FixtureEndpointClient: Sendable {
    public let label: String
    public let baseURL: URL

    private let session: URLSession

    public init(label: String, baseURL: URL) throws {
        guard let scheme = baseURL.scheme?.lowercased(), scheme == "http" else {
            throw FixtureClientError.invalidEndpointURL(baseURL.absoluteString)
        }
        guard let host = baseURL.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost"
        else {
            throw FixtureClientError.nonLoopbackEndpoint(baseURL.absoluteString)
        }
        let normalizedString = baseURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let normalizedURL = URL(string: normalizedString) else {
            throw FixtureClientError.invalidEndpointURL(baseURL.absoluteString)
        }

        self.label = label
        self.baseURL = normalizedURL

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        self.session = URLSession(configuration: config)
    }

    /// Host and port string matching `URLResolver.displayDomain(for:)` (e.g. `127.0.0.1:54321`).
    public var hostAndPort: String {
        let host = baseURL.host ?? "127.0.0.1"
        if let port = baseURL.port, port != 80 {
            return "\(host):\(port)"
        }
        return host
    }

    /// Constructs a URL against this origin while preserving exact percent-encoding in `pathAndQuery`.
    public func url(for pathAndQuery: String) -> URL {
        let normalized = pathAndQuery.hasPrefix("/") ? pathAndQuery : "/\(pathAndQuery)"
        guard let constructed = URL(string: "\(baseURL.absoluteString)\(normalized)") else {
            preconditionFailure("Invalid fixture pathAndQuery: \(pathAndQuery)")
        }
        return constructed
    }

    /// Fetches `/__stats` from the fixture server without incrementing page request counts.
    public func fetchStats() async throws -> FixtureServerStats {
        let endpoint = url(for: "/__stats")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw FixtureClientError.unexpectedHTTPStatus(code, endpoint)
        }
        return try JSONDecoder().decode(FixtureServerStats.self, from: data)
    }

    /// Resets per-path counts, total requests, and POST submission counters on this origin.
    public func resetStats() async throws {
        let endpoint = url(for: "/__reset")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw FixtureClientError.unexpectedHTTPStatus(code, endpoint)
        }
    }

    public func invalidate() {
        session.invalidateAndCancel()
    }
}

/// Resolves the two-origin loopback fixture cluster for integration tests.
///
/// Resolution order:
/// 1. External process URLs from `SEQUOIA_FIXTURE_ORIGIN_A` and `SEQUOIA_FIXTURE_ORIGIN_B`
///    (automatically injected by `xcodebuild` from `TEST_RUNNER_SEQUOIA_FIXTURE_ORIGIN_A/_B`).
/// 2. In-process `LoopbackFixtureServer` fallback (when running outside an App Sandbox that
///    disallows `com.apple.security.network.server`).
/// 3. Throws `XCTSkip` with an explicit diagnostic if neither external nor in-process server
///    is available.
public final class FixtureEnvironment: Sendable {
    public enum Mode: String, Sendable {
        case externalProcess
        case inProcess
    }

    public let originA: FixtureEndpointClient
    public let originB: FixtureEndpointClient
    public let mode: Mode

    private let inProcessServerA: LoopbackFixtureServer?
    private let inProcessServerB: LoopbackFixtureServer?

    private init(
        originA: FixtureEndpointClient,
        originB: FixtureEndpointClient,
        mode: Mode,
        inProcessServerA: LoopbackFixtureServer?,
        inProcessServerB: LoopbackFixtureServer?
    ) {
        self.originA = originA
        self.originB = originB
        self.mode = mode
        self.inProcessServerA = inProcessServerA
        self.inProcessServerB = inProcessServerB
    }

    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> FixtureEnvironment {
        let rawOriginA = environment["SEQUOIA_FIXTURE_ORIGIN_A"]
            ?? environment["TEST_RUNNER_SEQUOIA_FIXTURE_ORIGIN_A"]
        let rawOriginB = environment["SEQUOIA_FIXTURE_ORIGIN_B"]
            ?? environment["TEST_RUNNER_SEQUOIA_FIXTURE_ORIGIN_B"]

        if let rawOriginA, !rawOriginA.isEmpty,
           let rawOriginB, !rawOriginB.isEmpty
        {
            guard let urlA = URL(string: rawOriginA),
                  let urlB = URL(string: rawOriginB)
            else {
                throw XCTSkip(
                    "Invalid fixture environment URLs: SEQUOIA_FIXTURE_ORIGIN_A='\(rawOriginA)', "
                        + "SEQUOIA_FIXTURE_ORIGIN_B='\(rawOriginB)'."
                )
            }

            let clientA = try FixtureEndpointClient(label: "origin-a", baseURL: urlA)
            let clientB = try FixtureEndpointClient(label: "origin-b", baseURL: urlB)

            do {
                _ = try await clientA.fetchStats()
                _ = try await clientB.fetchStats()
            } catch {
                clientA.invalidate()
                clientB.invalidate()
                throw XCTSkip(
                    "External fixture server was configured (\(rawOriginA), \(rawOriginB)) "
                        + "but is unreachable: \(error.localizedDescription)"
                )
            }

            print("[FixtureEnvironment] using external process origins: A=\(clientA.baseURL.absoluteString), B=\(clientB.baseURL.absoluteString)")
            return FixtureEnvironment(
                originA: clientA,
                originB: clientB,
                mode: .externalProcess,
                inProcessServerA: nil,
                inProcessServerB: nil
            )
        }

        // Fallback: try starting two in-process LoopbackFixtureServer instances.
        let serverA = LoopbackFixtureServer(label: "origin-a")
        let serverB = LoopbackFixtureServer(label: "origin-b")
        do {
            let urlA = try await serverA.start()
            let urlB = try await serverB.start()
            let clientA = try FixtureEndpointClient(label: "origin-a", baseURL: urlA)
            let clientB = try FixtureEndpointClient(label: "origin-b", baseURL: urlB)
            print("[FixtureEnvironment] using in-process origins: A=\(clientA.baseURL.absoluteString), B=\(clientB.baseURL.absoluteString)")
            return FixtureEnvironment(
                originA: clientA,
                originB: clientB,
                mode: .inProcess,
                inProcessServerA: serverA,
                inProcessServerB: serverB
            )
        } catch {
            serverA.stop()
            serverB.stop()
            throw XCTSkip(
                "Loopback fixture server unavailable. External env vars SEQUOIA_FIXTURE_ORIGIN_A/_B "
                    + "were not set, and in-process NWListener bind failed (\(error)). "
                    + "Start native/Tests/Fixtures/fixture_server.py and pass "
                    + "TEST_RUNNER_SEQUOIA_FIXTURE_ORIGIN_A and TEST_RUNNER_SEQUOIA_FIXTURE_ORIGIN_B to xcodebuild test."
            )
        }
    }

    public func resetAll() async throws {
        try await originA.resetStats()
        try await originB.resetStats()
    }

    public func tearDown() {
        originA.invalidate()
        originB.invalidate()
        inProcessServerA?.stop()
        inProcessServerB?.stop()
    }
}
