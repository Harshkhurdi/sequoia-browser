import Foundation

/// Centralizes Sequoia Browser's non-private persistence assertions, URL/title secret filtering,
/// external handoff validation, and safe download filename/origin/destination handling per
/// Contract B, SECURITY.md, and PRIVACY.md.
public enum PrivacyBoundary: Sendable {
    /// Maximum allowed character length for a sanitized download filename.
    public static let maxFilenameLength = 200

    /// Fallback filename used when a server-suggested name is empty or unsafe.
    public static let fallbackDownloadFilename = "download"

    /// Query or fragment parameter keys that indicate authentication callbacks or session secrets.
    private static let authSecretParameterNames: Set<String> = [
        "code",
        "access_token",
        "id_token",
        "refresh_token",
        "oauth_token",
        "oauth_verifier",
        "session_token",
        "auth_token",
        "client_secret",
        "jwt",
        "samlresponse",
        "samlrequest",
        "session_state",
        "token",
        "sid",
        "sig",
        "auth_code",
    ]

    /// Path segments strongly associated with ephemeral OAuth/SSO callback or consent handoffs.
    private static let authCallbackPathMarkers: [String] = [
        "/oauth/callback",
        "/oauth2/callback",
        "/auth/callback",
        "/oidc/callback",
        "/sso/callback",
        "/signin/oauth/consent",
    ]

    /// Query/fragment keys that mark an auth-callback path as a transient session/auth handoff.
    private static let callbackTransientParameterNames: Set<String> = [
        "state",
        "authuser",
    ]

    /// Lowercased sensitive assignment prefixes that must never be persisted inside page titles.
    private static let sensitiveTitleMarkers: [String] = [
        "access_token=",
        "id_token=",
        "refresh_token=",
        "code=",
        "client_secret=",
        "samlresponse=",
        "samlrequest=",
        "oauth_token=",
        "session_token=",
        "auth_token=",
        "auth_code=",
    ]

    // MARK: - Persistence Eligibility & External Handoff

    /// Returns `true` only for persistent normal Spaces. Private sessions must never persist state.
    public static func isEligibleForPersistence(identity: BrowsingIdentity) -> Bool {
        !identity.isPrivate
    }

    /// Validates whether a URL may be persisted to normal browsing history, bookmarks, favorites,
    /// or saved session tabs.
    ///
    /// Rejects `nil`, non-HTTP(S) schemes, missing hosts, credential-bearing URLs, and URLs carrying
    /// transient OAuth/SSO callback secrets while preserving ordinary public destinations (including
    /// Google Mail, Drive, Docs, Calendar, YouTube, Gemini, and Accounts home).
    public static func isEligibleForPersistence(url: URL?) -> Bool {
        guard let url else { return false }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty else {
            return false
        }
        if url.user != nil
            || url.password != nil
            || components.user != nil
            || components.password != nil
            || components.percentEncodedUser != nil
            || components.percentEncodedPassword != nil
        {
            return false
        }
        if containsAuthSecret(in: url) {
            return false
        }
        return true
    }

    /// Convenience check for raw URL strings prior to SQLite persistence.
    public static func isEligibleForPersistence(urlString: String?) -> Bool {
        guard let urlString, !urlString.isEmpty, let url = URL(string: urlString) else {
            return false
        }
        return isEligibleForPersistence(url: url)
    }

    /// Additional check for cross-Space global pins: ensures clean intended destinations only,
    /// never sign-in callbacks or session handoff links.
    public static func isEligibleForSharedPin(url: URL?) -> Bool {
        guard isEligibleForPersistence(url: url), let url else {
            return false
        }
        let loweredPath = url.path.lowercased()
        for marker in authCallbackPathMarkers where loweredPath.contains(marker) {
            return false
        }
        return true
    }

    /// Validates whether a URL is safe to hand off to the system browser (A48).
    /// Refuses `nil`, non-HTTP(S) schemes (`javascript:`, `file:`, etc.), credentials,
    /// and OAuth/SSO callback URLs carrying auth secrets.
    public static func isSafeForExternalBrowserHandoff(url: URL?) -> Bool {
        isEligibleForPersistence(url: url)
    }

    /// Detects OAuth/SSO callback secrets in URL query parameters, fragments, or transient
    /// auth-callback paths carrying `state=` or `authuser=`.
    public static func containsAuthSecret(in url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }

        let loweredPath = url.path.lowercased()
        let isAuthCallbackPath = authCallbackPathMarkers.contains { loweredPath.contains($0) }

        if let queryItems = components.queryItems {
            for item in queryItems {
                let key = item.name.lowercased()
                let hasValue = !(item.value ?? "").isEmpty
                if authSecretParameterNames.contains(key), hasValue {
                    return true
                }
                if isAuthCallbackPath, callbackTransientParameterNames.contains(key), hasValue {
                    return true
                }
            }
        }

        if let fragment = components.fragment, !fragment.isEmpty {
            if fragmentContainsAuthSecret(fragment, isAuthCallbackPath: isAuthCallbackPath) {
                return true
            }
        }

        return false
    }

    /// Convenience check for detecting auth secrets in a URL string.
    public static func containsAuthSecret(inURLString urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        return containsAuthSecret(in: url)
    }

    // MARK: - Title & Origin Sanitization

    /// Detects raw JWTs (`eyJ...`), `Bearer ...` headers, or key-value auth secrets accidentally
    /// placed into web document titles.
    public static func isSensitiveAuthTitle(_ title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let lowered = trimmed.lowercased()
        for marker in sensitiveTitleMarkers where lowered.contains(marker) {
            return true
        }

        // Detect `Bearer <token>` anywhere in the title.
        if let bearerRange = lowered.range(of: "bearer ") {
            let afterBearer = trimmed[bearerRange.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tokenPrefix = afterBearer.prefix(while: { !$0.isWhitespace })
            if tokenPrefix.count >= 8 {
                return true
            }
        }

        // Detect compact JWTs (`eyJ<base64url>.<base64url>[.<base64url>]`).
        if containsCompactJWT(in: trimmed) {
            return true
        }

        return false
    }

    /// Returns a clean non-sensitive title suitable for persistence in SQLite and FTS5.
    /// If `title` is empty or contains auth secrets/JWTs, falls back to the clean host or `"Untitled"`.
    public static func sanitizedTitle(_ title: String, fallbackURL: URL?) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !isSensitiveAuthTitle(trimmed) {
            return trimmed
        }
        if let host = fallbackURL?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !host.isEmpty,
           !isSensitiveAuthTitle(host)
        {
            return host
        }
        return "Untitled"
    }

    /// Extracts a strictly origin-only string (`scheme://host` or `scheme://host:port` for
    /// non-default ports) from an HTTP(S) URL, stripping all paths, queries, and fragments.
    /// Returns `nil` for non-HTTP(S), missing hosts, or credential-bearing URLs.
    public static func sanitizedDownloadOrigin(from url: URL?) -> String? {
        guard let url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else {
            return nil
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              url.user == nil,
              url.password == nil,
              components.user == nil,
              components.password == nil,
              components.percentEncodedUser == nil,
              components.percentEncodedPassword == nil,
              let host = components.host,
              !host.isEmpty
        else {
            return nil
        }

        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host

        if let port = components.port {
            let isDefaultPort = (scheme == "http" && port == 80)
                || (scheme == "https" && port == 443)
            if !isDefaultPort {
                return "\(scheme)://\(formattedHost):\(port)"
            }
        }

        return "\(scheme)://\(formattedHost)"
    }

    private static func fragmentContainsAuthSecret(
        _ fragment: String,
        isAuthCallbackPath: Bool
    ) -> Bool {
        let pairs = fragment.split(whereSeparator: { $0 == "&" || $0 == ";" })
        for pair in pairs {
            guard let eqIndex = pair.firstIndex(of: "=") else { continue }
            let key = pair[..<eqIndex].lowercased()
            let valueStart = pair.index(after: eqIndex)
            let value = pair[valueStart...]
            guard !value.isEmpty else { continue }
            if authSecretParameterNames.contains(key) {
                return true
            }
            if isAuthCallbackPath, callbackTransientParameterNames.contains(key) {
                return true
            }
        }
        return false
    }

    private static func containsCompactJWT(in text: String) -> Bool {
        let base64URLScalars = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
        )
        var searchStart = text.startIndex
        while let range = text.range(of: "eyJ", range: searchStart..<text.endIndex) {
            let candidate = text[range.lowerBound...].prefix(while: { ch in
                ch == "." || ch.unicodeScalars.allSatisfy { base64URLScalars.contains($0) }
            })
            let segments = candidate.split(separator: ".", omittingEmptySubsequences: false)
            if segments.count >= 2,
               segments[0].count >= 6,
               segments[1].count >= 6
            {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    // MARK: - Download Filename & Collision Protection (Authoritative A26 Sanitizer)

    /// Strips directory traversal, path separators (`/`, `\`, `:`), unsafe punctuation (`? * " < > |`),
    /// NUL/control characters, Unicode bidirectional override controls, and leading/trailing dots
    /// from an untrusted server-suggested download filename.
    public static func sanitizeDownloadFilename(_ suggested: String) -> String {
        // 1. Strip NUL, ASCII control chars, and Unicode bidi/format control scalars (e.g. U+202E RLO).
        let strippedScalars = suggested.unicodeScalars.filter { scalar in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return false
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                return false
            }
            // Reject Unicode bidirectional formatting controls (U+202A..U+202E, U+2066..U+2069, U+200E, U+200F, U+061C)
            switch scalar.value {
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x061C:
                return false
            default:
                return true
            }
        }
        let cleaned = String(String.UnicodeScalarView(strippedScalars))

        // 2. Split on path separators (`/`, `\`, `:`) and select the last safe non-traversal component.
        let pathSeparators = CharacterSet(charactersIn: "/\\:")
        let components = cleaned
            .components(separatedBy: pathSeparators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }

        guard var candidate = components.last else {
            return fallbackDownloadFilename
        }

        // 3. Remove unsafe filesystem/shell punctuation (`? * " < > |`).
        let unsafePunctuation = CharacterSet(charactersIn: "?*\"<>|")
        candidate = String(
            candidate.unicodeScalars.filter { !unsafePunctuation.contains($0) }
        )

        // 4. Strip leading dots/spaces (prevents hidden dotfiles and `..foo` tricks) and trailing dots/spaces.
        while candidate.hasPrefix(".") || candidate.hasPrefix(" ") {
            candidate.removeFirst()
        }
        while candidate.hasSuffix(".") || candidate.hasSuffix(" ") {
            candidate.removeLast()
        }

        if candidate.isEmpty || candidate == "." || candidate == ".." {
            return fallbackDownloadFilename
        }

        // 5. Enforce bounded filename length while preserving the file extension when possible.
        if candidate.count > maxFilenameLength {
            candidate = truncatePreservingExtension(candidate, maxLength: maxFilenameLength)
        }

        if candidate.isEmpty || candidate == "." || candidate == ".." {
            return fallbackDownloadFilename
        }
        return candidate
    }

    /// Resolves a destination URL that will never silently overwrite an existing file on disk,
    /// appending `" (1)"`, `" (2)"`, etc. before the file extension when collisions occur.
    public static func resolveCollisionFreeDestination(
        desiredURL: URL,
        fileManager: FileManager = .default
    ) -> URL {
        if !fileManager.fileExists(atPath: desiredURL.path) {
            return desiredURL
        }

        let directory = desiredURL.deletingLastPathComponent()
        let pathExtension = desiredURL.pathExtension
        let stem = desiredURL.deletingPathExtension().lastPathComponent

        for index in 1...10_000 {
            let candidateName: String
            if pathExtension.isEmpty {
                candidateName = "\(stem) (\(index))"
            } else {
                candidateName = "\(stem) (\(index)).\(pathExtension)"
            }
            let candidateURL = directory.appendingPathComponent(candidateName, isDirectory: false)
            if !fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }
        }

        let suffix = UUID().uuidString.prefix(8)
        let fallbackName = pathExtension.isEmpty
            ? "\(stem)-\(suffix)"
            : "\(stem)-\(suffix).\(pathExtension)"
        return directory.appendingPathComponent(fallbackName, isDirectory: false)
    }

    private static func truncatePreservingExtension(_ filename: String, maxLength: Int) -> String {
        guard maxLength > 0 else { return fallbackDownloadFilename }
        let nsName = filename as NSString
        let ext = nsName.pathExtension
        guard !ext.isEmpty, ext.count < maxLength - 2 else {
            return String(filename.prefix(maxLength))
        }
        let stem = nsName.deletingPathExtension
        let allowedStemLength = maxLength - ext.count - 1
        let truncatedStem = String(stem.prefix(allowedStemLength))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if truncatedStem.isEmpty {
            return String(filename.prefix(maxLength))
        }
        return "\(truncatedStem).\(ext)"
    }
}
