import Darwin
import Foundation

/// Native URL resolution and validation using `Foundation.URLComponents`.
///
/// Enforces Contract A and `SECURITY.md`:
/// - Empty/whitespace input maps to the native Start Page.
/// - Only `http` and `https` enter ordinary top-level browsing.
/// - Disallowed schemes (`javascript:`, `data:`, `file:`, `blob:`, `vbscript:`, `ftp:`, etc.),
///   embedded credentials (`user:pass@host`), and malformed explicit HTTP(S) URLs are rejected
///   without ever being forwarded to search.
/// - Bare loopback hosts (`localhost`, `127.0.0.1`, `[::1]`) default to `http://` unless
///   `https://` was explicitly specified.
/// - Bare multilevel domains and non-loopback IP literals default to `https://`.
/// - Ordinary free text becomes a single properly encoded search query without double encoding.
public struct URLResolver: URLResolving, Sendable {
    /// Schemes that must always be rejected even when written without `://`
    /// (for example `javascript:alert(1)` or `data:text/html,...`).
    private static let explicitlyDisallowedSchemes: Set<String> = [
        "javascript",
        "data",
        "file",
        "blob",
        "vbscript",
        "about",
        "mailto",
        "ftp",
        "ftps",
        "sftp",
        "ssh",
        "tel",
        "sms",
        "ws",
        "wss",
        "view-source",
        "chrome",
        "chrome-extension",
        "safari-extension",
        "applewebdata",
        "filesystem",
        "magnet",
        "feed",
        "gopher",
        "jar",
        "facetime",
        "facetime-audio",
        "itms",
        "itms-apps",
        "intent",
        "dict",
        "news",
        "urn",
        "cid",
        "mid",
    ]

    /// Strict RFC 3986 unreserved characters for single-pass query parameter value encoding.
    /// Encoding `+`, `&`, `=`, `#`, `%`, spaces, and UTF-8 bytes prevents servers from
    /// treating literal `+` as space and prevents double-encoding.
    private static let queryValueAllowedCharacters: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    public init() {}

    public func resolve(
        _ rawInput: String,
        searchConfig: SearchProviderConfig = .default
    ) -> NavigationInputResolution {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .startPage
        }

        // 1. Check explicit `<scheme>://...` (or malformed leading `://`).
        if trimmed.hasPrefix("://") {
            return .rejected(.malformedURL)
        }
        if let schemeSeparator = trimmed.range(of: "://") {
            let prefix = String(trimmed[..<schemeSeparator.lowerBound])
            let hasBoundaryBeforeSeparator = prefix.contains(where: {
                $0.isWhitespace || $0 == "/" || $0 == "?" || $0 == "#"
            })
            if !hasBoundaryBeforeSeparator, Self.isValidSchemeSyntax(prefix) {
                let lowerScheme = prefix.lowercased()
                if lowerScheme == "http" || lowerScheme == "https" {
                    return validateExplicitHTTPURL(trimmed, scheme: lowerScheme)
                }
                return .rejected(.disallowedScheme(lowerScheme))
            }
        }

        // 2. Check explicit `<scheme>:` without `//` (e.g. `javascript:alert(1)`, `data:...`, `file:/tmp/x`, `https:`).
        if let colonIndex = trimmed.firstIndex(of: ":") {
            let prefix = String(trimmed[..<colonIndex])
            if Self.isValidSchemeSyntax(prefix) {
                let lowerScheme = prefix.lowercased()
                let afterColon = trimmed[trimmed.index(after: colonIndex)...]

                if lowerScheme == "http" || lowerScheme == "https" {
                    // Explicit `http:` or `https:` without `//` is malformed unless it has a space right after
                    // (e.g. searching "http: status codes"). Wait: per security rules, `http:` / `https:` with
                    // non-whitespace or empty remainder is malformed.
                    if afterColon.isEmpty || !afterColon.first!.isWhitespace {
                        return .rejected(.malformedURL)
                    }
                } else if Self.explicitlyDisallowedSchemes.contains(lowerScheme) {
                    return .rejected(.disallowedScheme(lowerScheme))
                }
            }
        }

        // 3. Inputs containing whitespace (and not caught as an explicit scheme above) are searches.
        if trimmed.contains(where: \.isWhitespace) {
            return buildSearchResolution(query: trimmed, searchConfig: searchConfig)
        }

        // 4. Reject embedded credentials on bare authority-like inputs (`user:pass@host`).
        let authority = extractAuthority(fromBareInput: trimmed)
        if let atIndex = authority.firstIndex(of: "@") {
            let userInfo = authority[..<atIndex]
            if userInfo.contains(":") {
                return .rejected(.credentialsNotAllowed)
            }
            // Plain email-like input (`name@example.com`) falls through to search.
            return buildSearchResolution(query: trimmed, searchConfig: searchConfig)
        }

        // 5. Bare bracketed IPv6 (`[::1]`, `[::1]:8080`, `[2001:db8::1]/path`).
        if trimmed.hasPrefix("[") {
            return resolveBareIPv6(trimmed, authority: authority)
        }

        // 6. Bare `localhost` (with optional `:port` and path/query/fragment).
        if let loopbackResolution = resolveBareLocalhost(trimmed, authority: authority) {
            return loopbackResolution
        }

        // 7. Bare IPv4 (`127.0.0.1`, `127.0.0.1:8766`, `192.168.1.1`).
        if let ipv4Resolution = resolveBareIPv4(trimmed, authority: authority) {
            return ipv4Resolution
        }

        // 8. Bare multilevel domain (`docs.swift.org`, `example.org/path?q=1#frag`, `sub.domain.co.uk:8443/test`).
        if let domainResolution = resolveBareDomain(trimmed, authority: authority) {
            return domainResolution
        }

        // 9. Ordinary free text (including single words like `github` or `swift`) -> search on submit.
        return buildSearchResolution(query: trimmed, searchConfig: searchConfig)
    }

    public func validateCustomSearchTemplate(_ template: String) -> Bool {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace),
              trimmed.contains("{query}")
        else {
            return false
        }

        let probe = trimmed.replacingOccurrences(of: "{query}", with: "sequoia")
        guard let components = URLComponents(string: probe),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil,
              let host = components.host,
              !host.isEmpty,
              isValidExplicitHost(host),
              components.url != nil
        else {
            return false
        }

        if let port = components.port, !(1...65535).contains(port) {
            return false
        }

        return true
    }

    public func displayDomain(for url: URL?) -> String {
        guard let url else {
            return "Start Page"
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var host = components.host,
              !host.isEmpty
        else {
            return url.absoluteString
        }

        let lowerScheme = components.scheme?.lowercased() ?? ""
        if host.contains(":"), !host.hasPrefix("[") {
            host = "[\(host)]"
        } else if host.lowercased().hasPrefix("www.") {
            let stripped = String(host.dropFirst(4))
            if stripped.contains(".") {
                host = stripped
            }
        }

        if let port = components.port {
            let isDefaultPort = (lowerScheme == "http" && port == 80)
                || (lowerScheme == "https" && port == 443)
            if !isDefaultPort {
                return "\(host):\(port)"
            }
        }

        return host
    }

    public func displayURLString(for url: URL?) -> String {
        guard let url else {
            return ""
        }
        return url.absoluteString
    }

    // MARK: - Explicit HTTP(S) Validation

    private func validateExplicitHTTPURL(_ input: String, scheme: String) -> NavigationInputResolution {
        guard let schemeEnd = input.range(of: "://")?.upperBound else {
            return .rejected(.malformedURL)
        }

        let afterScheme = input[schemeEnd...]
        guard !afterScheme.isEmpty else {
            return .rejected(.malformedURL)
        }

        let authorityEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
            ?? afterScheme.endIndex
        let rawAuthority = String(afterScheme[..<authorityEnd])

        // Reject empty authority or spaces/control characters in authority.
        guard !rawAuthority.isEmpty,
              !rawAuthority.contains(where: { $0.isWhitespace || $0.isNewline })
        else {
            return .rejected(.malformedURL)
        }

        // Check for embedded credentials before full parsing so malformed user:pass@ still rejects cleanly.
        if rawAuthority.contains("@") {
            return .rejected(.credentialsNotAllowed)
        }

        // Validate bracket balance and trailing colon inside raw authority.
        if !validateRawAuthorityStructure(rawAuthority) {
            return .rejected(.malformedURL)
        }

        guard var components = URLComponents(string: input) else {
            return .rejected(.malformedURL)
        }

        if components.user != nil
            || components.password != nil
            || components.percentEncodedUser != nil
            || components.percentEncodedPassword != nil
        {
            return .rejected(.credentialsNotAllowed)
        }

        guard let host = components.host, !host.isEmpty else {
            return .rejected(.malformedURL)
        }

        if let port = components.port, !(1...65535).contains(port) {
            return .rejected(.malformedURL)
        }

        guard isValidExplicitHost(host) else {
            return .rejected(.malformedURL)
        }

        // Normalize scheme to lowercase while preserving percent-encoded path/query/fragment verbatim.
        components.scheme = scheme
        guard let url = components.url else {
            return .rejected(.malformedURL)
        }

        return .navigate(url)
    }

    private func validateRawAuthorityStructure(_ authority: String) -> Bool {
        if authority.hasPrefix("[") {
            guard let closeBracket = authority.firstIndex(of: "]") else {
                return false
            }
            let ipv6Literal = String(authority[authority.index(after: authority.startIndex)..<closeBracket])
            guard Self.isValidIPv6Address(ipv6Literal) else {
                return false
            }
            let remainder = authority[authority.index(after: closeBracket)...]
            if remainder.isEmpty {
                return true
            }
            guard remainder.hasPrefix(":") else {
                return false
            }
            let portString = String(remainder.dropFirst())
            return Self.parseValidPort(portString) != nil
        }

        // Reject stray brackets outside bracketed IPv6.
        if authority.contains("[") || authority.contains("]") {
            return false
        }

        // Split host and optional single `:port`.
        let colonIndices = authority.indices.filter { authority[$0] == ":" }
        if colonIndices.count > 1 {
            return false
        }
        if let colon = colonIndices.first {
            let hostPart = authority[..<colon]
            let portPart = String(authority[authority.index(after: colon)...])
            guard !hostPart.isEmpty, Self.parseValidPort(portPart) != nil else {
                return false
            }
        }

        return true
    }

    // MARK: - Bare URL Classification

    private func extractAuthority(fromBareInput input: String) -> String {
        if let boundary = input.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            return String(input[..<boundary])
        }
        return input
    }

    private func resolveBareIPv6(_ input: String, authority: String) -> NavigationInputResolution {
        guard let closeBracket = authority.firstIndex(of: "]") else {
            return .rejected(.malformedURL)
        }
        let ipv6Literal = String(authority[authority.index(after: authority.startIndex)..<closeBracket])
        guard Self.isValidIPv6Address(ipv6Literal) else {
            return .rejected(.malformedURL)
        }

        let afterBracket = authority[authority.index(after: closeBracket)...]
        if !afterBracket.isEmpty {
            guard afterBracket.hasPrefix(":"),
                  Self.parseValidPort(String(afterBracket.dropFirst())) != nil
            else {
                return .rejected(.malformedURL)
            }
        }

        let scheme = Self.isIPv6Loopback(ipv6Literal) ? "http" : "https"
        return validateExplicitHTTPURL("\(scheme)://\(input)", scheme: scheme)
    }

    private func resolveBareLocalhost(_ input: String, authority: String) -> NavigationInputResolution? {
        let (host, portString) = splitHostAndOptionalPort(authority)
        guard host.lowercased() == "localhost" else {
            return nil
        }

        if let portString {
            guard Self.parseValidPort(portString) != nil else {
                return .rejected(.malformedURL)
            }
        }

        return validateExplicitHTTPURL("http://\(input)", scheme: "http")
    }

    private func resolveBareIPv4(_ input: String, authority: String) -> NavigationInputResolution? {
        let (host, portString) = splitHostAndOptionalPort(authority)
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
        else {
            return nil
        }

        guard Self.isValidIPv4Address(host) else {
            if portString != nil {
                return .rejected(.malformedURL)
            }
            return nil
        }

        if let portString {
            guard Self.parseValidPort(portString) != nil else {
                return .rejected(.malformedURL)
            }
        }

        let isLoopback = parts[0] == "127"
        let scheme = isLoopback ? "http" : "https"
        return validateExplicitHTTPURL("\(scheme)://\(input)", scheme: scheme)
    }

    private func resolveBareDomain(_ input: String, authority: String) -> NavigationInputResolution? {
        guard !authority.contains("[") && !authority.contains("]") else {
            return nil
        }

        let (host, portString) = splitHostAndOptionalPort(authority)
        guard host.contains(".") else {
            return nil
        }

        guard Self.isValidBareDomainHost(host) else {
            return nil
        }

        if let portString {
            guard Self.parseValidPort(portString) != nil else {
                return .rejected(.malformedURL)
            }
        }

        return validateExplicitHTTPURL("https://\(input)", scheme: "https")
    }

    private func splitHostAndOptionalPort(_ authority: String) -> (host: String, port: String?) {
        guard let colon = authority.firstIndex(of: ":") else {
            return (authority, nil)
        }
        let host = String(authority[..<colon])
        let port = String(authority[authority.index(after: colon)...])
        return (host, port)
    }

    // MARK: - Search URL Builder

    private func buildSearchResolution(
        query: String,
        searchConfig: SearchProviderConfig
    ) -> NavigationInputResolution {
        guard let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowedCharacters) else {
            return .rejected(.malformedURL)
        }

        switch searchConfig.engine {
        case .duckDuckGo:
            return buildStandardSearch(
                query: query,
                baseURLString: "https://duckduckgo.com/",
                parameterName: "q",
                encodedQuery: encodedQuery
            )
        case .startpage:
            return buildStandardSearch(
                query: query,
                baseURLString: "https://www.startpage.com/sp/search",
                parameterName: "query",
                encodedQuery: encodedQuery
            )
        case .brave:
            return buildStandardSearch(
                query: query,
                baseURLString: "https://search.brave.com/search",
                parameterName: "q",
                encodedQuery: encodedQuery
            )
        case .ecosia:
            return buildStandardSearch(
                query: query,
                baseURLString: "https://www.ecosia.org/search",
                parameterName: "q",
                encodedQuery: encodedQuery
            )
        case .google:
            return buildStandardSearch(
                query: query,
                baseURLString: "https://www.google.com/search",
                parameterName: "q",
                encodedQuery: encodedQuery
            )
        case .custom:
            guard let template = searchConfig.customTemplate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  validateCustomSearchTemplate(template)
            else {
                return .rejected(.invalidCustomSearchTemplate)
            }
            let filled = template.replacingOccurrences(of: "{query}", with: encodedQuery)
            guard let components = URLComponents(string: filled),
                  components.scheme?.lowercased() == "https",
                  components.user == nil,
                  components.password == nil,
                  let url = components.url
            else {
                return .rejected(.invalidCustomSearchTemplate)
            }
            return .search(query: query, url: url)
        }
    }

    private func buildStandardSearch(
        query: String,
        baseURLString: String,
        parameterName: String,
        encodedQuery: String
    ) -> NavigationInputResolution {
        guard var components = URLComponents(string: baseURLString) else {
            return .rejected(.malformedURL)
        }
        components.percentEncodedQuery = "\(parameterName)=\(encodedQuery)"
        guard let url = components.url else {
            return .rejected(.malformedURL)
        }
        return .search(query: query, url: url)
    }

    // MARK: - Host & Syntax Validators

    private static func isValidSchemeSyntax(_ candidate: String) -> Bool {
        guard let first = candidate.first, first.isASCII && first.isLetter else {
            return false
        }
        return candidate.allSatisfy { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "+" || ch == "-" || ch == ".")
        }
    }

    private static func parseValidPort(_ portString: String) -> Int? {
        guard !portString.isEmpty,
              portString.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(portString),
              (1...65535).contains(port)
        else {
            return nil
        }
        return port
    }

    private static func isValidIPv4Address(_ host: String) -> Bool {
        var addr = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &addr) } == 1
    }

    private static func isValidIPv6Address(_ host: String) -> Bool {
        var addr = in6_addr()
        return host.withCString { inet_pton(AF_INET6, $0, &addr) } == 1
    }

    private static func isIPv6Loopback(_ host: String) -> Bool {
        var addr = in6_addr()
        guard host.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else {
            return false
        }
        let bytes = withUnsafeBytes(of: &addr) { Array($0) }
        guard bytes.count == 16 else { return false }
        for index in 0..<15 where bytes[index] != 0 {
            return false
        }
        return bytes[15] == 1
    }

    private func isValidExplicitHost(_ host: String) -> Bool {
        if host.contains(":") {
            let unwrapped: String
            if host.hasPrefix("[") && host.hasSuffix("]") {
                unwrapped = String(host.dropFirst().dropLast())
            } else {
                unwrapped = host
            }
            return Self.isValidIPv6Address(unwrapped)
        }
        if Self.isValidIPv4Address(host) {
            return true
        }
        if host.lowercased() == "localhost" {
            return true
        }
        // Allow valid DNS labels (single-label intranet or multi-label domain) when scheme is explicit.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        return labels.allSatisfy { Self.isValidHostLabel($0) }
    }

    private static func isValidBareDomainHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        guard labels.allSatisfy({ isValidHostLabel($0) }) else { return false }

        // Require a realistic TLD (at least 2 ASCII letters or punycode `xn--...`) so decimals like `3.14`
        // or version strings like `v1.2` remain search queries.
        guard let tld = labels.last else { return false }
        if tld.lowercased().hasPrefix("xn--") {
            return tld.count >= 6
        }
        return tld.count >= 2 && tld.allSatisfy { $0.isASCII && $0.isLetter }
    }

    private static func isValidHostLabel(_ label: Substring) -> Bool {
        guard !label.isEmpty, label.count <= 63 else { return false }
        guard !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
        return label.allSatisfy { ch in
            if ch.isASCII {
                return ch.isLetter || ch.isNumber || ch == "-"
            }
            return ch.isLetter || ch.isNumber
        }
    }
}
