import Foundation
import XCTest
@testable import SequoiaBrowser

final class URLResolverTests: XCTestCase {
    private let resolver = URLResolver()

    func testEmptyAndWhitespaceInputResolveToStartPage() {
        XCTAssertEqual(resolver.resolve("", searchConfig: .default), .startPage)
        XCTAssertEqual(resolver.resolve("   \t\n  ", searchConfig: .default), .startPage)
    }

    func testExactHTTPAndHTTPSURLsPreservePathQueryFragmentAndEncoding() {
        let github = resolver.resolve("https://github.com/Harshkhurdi/browser-", searchConfig: .default)
        XCTAssertEqual(github, .navigate(URL(string: "https://github.com/Harshkhurdi/browser-")!))

        let withQueryAndFragment = resolver.resolve(
            "https://example.org/issues?video=1#reader",
            searchConfig: .default
        )
        XCTAssertEqual(
            withQueryAndFragment,
            .navigate(URL(string: "https://example.org/issues?video=1#reader")!)
        )

        let percentEncoded = resolver.resolve(
            "https://example.org/a%20b?a=1&b=2",
            searchConfig: .default
        )
        guard case .navigate(let encodedURL) = percentEncoded else {
            return XCTFail("Expected navigate resolution for percent-encoded URL")
        }
        XCTAssertEqual(encodedURL.absoluteString, "https://example.org/a%20b?a=1&b=2")
        XCTAssertFalse(
            encodedURL.absoluteString.contains("%2520"),
            "Existing percent-encoding must never be double-encoded"
        )

        let uppercaseScheme = resolver.resolve("HTTPS://Example.ORG/Path", searchConfig: .default)
        XCTAssertEqual(uppercaseScheme, .navigate(URL(string: "https://Example.ORG/Path")!))
    }

    func testBareMultilevelDomainsUpgradeToHTTPS() {
        XCTAssertEqual(
            resolver.resolve("docs.swift.org", searchConfig: .default),
            .navigate(URL(string: "https://docs.swift.org")!)
        )
        XCTAssertEqual(
            resolver.resolve("webkit.org", searchConfig: .default),
            .navigate(URL(string: "https://webkit.org")!)
        )
        XCTAssertEqual(
            resolver.resolve("example.org/path?q=1#frag", searchConfig: .default),
            .navigate(URL(string: "https://example.org/path?q=1#frag")!)
        )
        XCTAssertEqual(
            resolver.resolve("sub.domain.co.uk:8443/test", searchConfig: .default),
            .navigate(URL(string: "https://sub.domain.co.uk:8443/test")!)
        )
    }

    func testBareLoopbackHostsDefaultToHTTPAndStayLocal() {
        XCTAssertEqual(
            resolver.resolve("localhost", searchConfig: .default),
            .navigate(URL(string: "http://localhost")!)
        )
        XCTAssertEqual(
            resolver.resolve("localhost:3000", searchConfig: .default),
            .navigate(URL(string: "http://localhost:3000")!)
        )
        XCTAssertEqual(
            resolver.resolve("localhost/api?x=1", searchConfig: .default),
            .navigate(URL(string: "http://localhost/api?x=1")!)
        )
        XCTAssertEqual(
            resolver.resolve("127.0.0.1", searchConfig: .default),
            .navigate(URL(string: "http://127.0.0.1")!)
        )
        XCTAssertEqual(
            resolver.resolve("127.0.0.1:8766", searchConfig: .default),
            .navigate(URL(string: "http://127.0.0.1:8766")!)
        )
        XCTAssertEqual(
            resolver.resolve("[::1]", searchConfig: .default),
            .navigate(URL(string: "http://[::1]")!)
        )
        XCTAssertEqual(
            resolver.resolve("[::1]:8080", searchConfig: .default),
            .navigate(URL(string: "http://[::1]:8080")!)
        )
        XCTAssertEqual(
            resolver.resolve("[::1]:8080/health?ok=1", searchConfig: .default),
            .navigate(URL(string: "http://[::1]:8080/health?ok=1")!)
        )

        // Explicit https:// on loopback (including bracketed IPv6) must be preserved.
        XCTAssertEqual(
            resolver.resolve("https://localhost:3000", searchConfig: .default),
            .navigate(URL(string: "https://localhost:3000")!)
        )
        XCTAssertEqual(
            resolver.resolve("https://[::1]:8443", searchConfig: .default),
            .navigate(URL(string: "https://[::1]:8443")!)
        )
        // Bare non-loopback IPv6 upgrades to HTTPS.
        XCTAssertEqual(
            resolver.resolve("[2001:db8::1]:8443/status", searchConfig: .default),
            .navigate(URL(string: "https://[2001:db8::1]:8443/status")!)
        )
    }

    func testBareIPv4IsRecognizedAsURLNeverSearch() {
        let resolution = resolver.resolve("192.168.1.1", searchConfig: .default)
        XCTAssertEqual(resolution, .navigate(URL(string: "https://192.168.1.1")!))
    }

    func testFreeTextAndSingleWordsRouteToSearchWithoutMockRedirects() {
        let specialQuery = resolver.resolve("a+b & cafés", searchConfig: .default)
        guard case .search(let query, let url) = specialQuery else {
            return XCTFail("Expected search resolution for 'a+b & cafés'")
        }
        XCTAssertEqual(query, "a+b & cafés")
        XCTAssertEqual(url.host, "duckduckgo.com")
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        XCTAssertEqual(components?.queryItems?.count, 1)
        XCTAssertEqual(components?.queryItems?.first?.name, "q")
        XCTAssertEqual(components?.queryItems?.first?.value, "a+b & cafés")
        XCTAssertTrue(
            components?.percentEncodedQuery?.contains("a%2Bb") == true,
            "Plus signs should be percent-encoded so search engines decode literal '+'"
        )

        // Single words that had mock mappings in the React prototype must route to real search.
        for keyword in ["github", "swift", "linear", "essays", "vimeo", "swiftui vibrancy material"] {
            let res = resolver.resolve(keyword, searchConfig: .default)
            guard case .search(let q, let searchURL) = res else {
                return XCTFail("Expected '\(keyword)' to resolve as search, got \(res)")
            }
            XCTAssertEqual(q, keyword)
            XCTAssertEqual(searchURL.host, "duckduckgo.com")
            let decoded = URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value
            XCTAssertEqual(decoded, keyword)
        }
    }

    func testDisallowedSchemesAreRejectedWithoutSearching() {
        let cases: [(String, String)] = [
            ("javascript:alert(1)", "javascript"),
            ("JAVASCRIPT:alert(1)", "javascript"),
            ("data:text/html,<script>alert(1)</script>", "data"),
            ("file:///tmp/test", "file"),
            ("file:/tmp/test", "file"),
            ("blob:https://example.com/uuid", "blob"),
            ("vbscript:msgbox(1)", "vbscript"),
            ("ftp://example.com/archive.zip", "ftp"),
            ("mailto:user@example.com", "mailto"),
        ]

        for (input, expectedScheme) in cases {
            XCTAssertEqual(
                resolver.resolve(input, searchConfig: .default),
                .rejected(.disallowedScheme(expectedScheme)),
                "Input '\(input)' must be rejected as disallowed scheme '\(expectedScheme)'"
            )
        }
    }

    func testCredentialBearingURLsAreRejectedWithoutSearching() {
        let inputs = [
            "https://user:pass@example.com",
            "http://user@example.com/path",
            "https://user:@example.com",
            "https://@example.com",
            "user:pass@example.com",
        ]
        for input in inputs {
            XCTAssertEqual(
                resolver.resolve(input, searchConfig: .default),
                .rejected(.credentialsNotAllowed),
                "Input '\(input)' must be rejected for embedded credentials"
            )
        }
    }

    func testMalformedExplicitURLsAreRejectedWithoutSearching() {
        let malformedInputs = [
            "https://",
            "http://",
            "https://:80",
            "https://example.com:99999",
            "https://example.com:0",
            "https://example.com:abc",
            "https://example.com:",
            "https://[::1",
            "https://exa mple.com",
            "https://example..com",
            "://example.com",
            "https:",
            "http:",
            "[::1",
        ]
        for input in malformedInputs {
            XCTAssertEqual(
                resolver.resolve(input, searchConfig: .default),
                .rejected(.malformedURL),
                "Malformed explicit URL '\(input)' must be rejected without forwarding to search"
            )
        }
    }

    func testOptionalSearchProvidersAndCustomTemplateValidation() {
        let providerExpectations: [(SearchEngineOption, String, String)] = [
            (.duckDuckGo, "duckduckgo.com", "q"),
            (.startpage, "www.startpage.com", "query"),
            (.brave, "search.brave.com", "q"),
            (.ecosia, "www.ecosia.org", "q"),
            (.google, "www.google.com", "q"),
        ]

        for (engine, expectedHost, expectedParam) in providerExpectations {
            let config = SearchProviderConfig(engine: engine)
            let result = resolver.resolve("sequoia browser", searchConfig: config)
            guard case .search(let query, let url) = result else {
                return XCTFail("Expected search for provider \(engine)")
            }
            XCTAssertEqual(query, "sequoia browser")
            XCTAssertEqual(url.host, expectedHost)
            let paramValue = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == expectedParam })?.value
            XCTAssertEqual(paramValue, "sequoia browser")
        }

        // Valid custom HTTPS search template
        let validTemplate = "https://search.example.org/?term={query}&lang=en"
        XCTAssertTrue(resolver.validateCustomSearchTemplate(validTemplate))
        let validConfig = SearchProviderConfig(engine: .custom, customTemplate: validTemplate)
        guard case .search(let customQuery, let customURL) = resolver.resolve("a+b & cafés", searchConfig: validConfig) else {
            return XCTFail("Expected valid custom search URL")
        }
        XCTAssertEqual(customQuery, "a+b & cafés")
        XCTAssertEqual(customURL.host, "search.example.org")
        let decodedTerm = URLComponents(url: customURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "term" })?.value
        XCTAssertEqual(decodedTerm, "a+b & cafés")

        // Invalid custom search templates must be rejected locally
        let invalidTemplates = [
            "",
            "http://insecure.example.org/?q={query}",
            "https://missing-placeholder.example.org/?q=test",
            "https://user:pass@example.org/?q={query}",
            "https:///?q={query}",
            "https://has space.example.org/?q={query}",
            "javascript:alert('{query}')",
        ]
        for invalid in invalidTemplates {
            XCTAssertFalse(
                resolver.validateCustomSearchTemplate(invalid),
                "Template '\(invalid)' must fail validation"
            )
            let res = resolver.resolve("hello", searchConfig: SearchProviderConfig(engine: .custom, customTemplate: invalid))
            XCTAssertEqual(res, .rejected(.invalidCustomSearchTemplate))
        }
    }

    func testDisplayDomainAndDisplayURLHelpers() {
        XCTAssertEqual(resolver.displayDomain(for: nil), "Start Page")
        XCTAssertEqual(resolver.displayURLString(for: nil), "")

        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "https://www.example.org/docs")!),
            "example.org"
        )
        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "https://example.org:443/docs")!),
            "example.org"
        )
        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "http://localhost:3000/api")!),
            "localhost:3000"
        )
        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "http://127.0.0.1:8766/test")!),
            "127.0.0.1:8766"
        )
        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "http://[::1]:8080/health")!),
            "[::1]:8080"
        )
        XCTAssertEqual(
            resolver.displayURLString(for: URL(string: "https://github.com/Harshkhurdi/browser-")!),
            "https://github.com/Harshkhurdi/browser-"
        )
        // A22: Deceptive / unexpected non-default port changes remain explicitly visible.
        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "http://example.org:443/login")!),
            "example.org:443"
        )
        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "https://example.org:80/login")!),
            "example.org:80"
        )
        XCTAssertEqual(
            resolver.displayDomain(for: URL(string: "https://example.org:8443/app")!),
            "example.org:8443"
        )
    }

    func testMalformedLocalPortsAndUnicodeIDNDomains() {
        // A44: Invalid ports on local/explicit hosts reject cleanly instead of forwarding to search.
        let badPortInputs = [
            "localhost:99999",
            "localhost:0",
            "localhost:",
            "127.0.0.1:abc",
            "127.0.0.1:99999",
            "127.0.0.999:8080",
            "http://localhost:99999",
            "[::1]:99999",
        ]
        for input in badPortInputs {
            XCTAssertEqual(
                resolver.resolve(input, searchConfig: .default),
                .rejected(.malformedURL),
                "Malformed local host:port '\(input)' must reject instead of searching"
            )
        }

        // Unicode IDN domain resolves to valid HTTPS URL cleanly.
        let idnResolution = resolver.resolve("münchen.de", searchConfig: .default)
        guard case .navigate(let idnURL) = idnResolution else {
            return XCTFail("Expected navigate resolution for Unicode IDN domain 'münchen.de', got \(idnResolution)")
        }
        XCTAssertEqual(idnURL.scheme, "https")
        XCTAssertFalse(idnURL.host?.isEmpty ?? true)
    }
}
