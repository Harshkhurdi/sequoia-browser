import Foundation

/// Centralizes Sequoia Browser's non-private persistence assertions, URL secret filtering,
/// and safe download filename/destination handling per Contract B, SECURITY.md, and PRIVACY.md.
public enum PrivacyBoundary: Sendable {
    /// Maximum allowed byte/character length for a sanitized download filename.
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
    ]

    /// Path segments strongly associated with ephemeral OAuth/SSO callback handoffs.
    private static let authCallbackPathMarkers: [String] = [
        "/oauth/callback",
        "/oauth2/callback",
        "/auth/callback",
        "/oidc/callback",
        "/sso/callback",
    ]

    // MARK: - Persistence Eligibility

    /// Returns `true` only for persistent normal Spaces. Private sessions must never persist state.
    public static func isEligibleForPersistence(identity: BrowsingIdentity) -> Bool {
        !identity.isPrivate
    }

    /// Validates whether a URL may be persisted to normal browsing history, bookmarks, or shared pins.
    ///
    /// Rejects `nil`, non-HTTP(S) schemes, missing hosts, credential-bearing URLs, and URLs carrying
    /// authentication callback secrets (`code=`, `access_token=`, `id_token=`, etc.).
    public static func isEligibleForPersistence(url: URL?) -> Bool {
        guard let url else { return false }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        guard let host = url.host, !host.isEmpty else {
            return false
        }
        if url.user != nil || url.password != nil {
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

    /// Detects obvious OAuth/SSO callback secrets in URL query parameters or fragments.
    public static func containsAuthSecret(in url: URL) -> Bool {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            if let queryItems = components.queryItems {
                for item in queryItems {
                    let key = item.name.lowercased()
                    if authSecretParameterNames.contains(key), let value = item.value, !value.isEmpty {
                        return true
                    }
                }
            }
            if let fragment = components.fragment, !fragment.isEmpty {
                if fragmentContainsAuthSecret(fragment) {
                    return true
                }
            }
        }
        return false
    }

    /// Convenience check for detecting auth secrets in a URL string.
    public static func containsAuthSecret(inURLString urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        return containsAuthSecret(in: url)
    }

    private static func fragmentContainsAuthSecret(_ fragment: String) -> Bool {
        let pairs = fragment.split(whereSeparator: { $0 == "&" || $0 == ";" })
        for pair in pairs {
            guard let eqIndex = pair.firstIndex(of: "=") else { continue }
            let key = pair[..<eqIndex].lowercased()
            let valueStart = pair.index(after: eqIndex)
            let value = pair[valueStart...]
            if authSecretParameterNames.contains(key), !value.isEmpty {
                return true
            }
        }
        return false
    }

    // MARK: - Download Filename & Collision Protection

    /// Strips directory traversal, path separators, NUL/control characters, bidirectional override
    /// characters, and leading dots from an untrusted server-suggested download filename.
    public static func sanitizeDownloadFilename(_ suggested: String) -> String {
        // 1. Strip NUL, ASCII control chars, and Unicode bidi/format control scalars (e.g. U+202E RLO).
        let strippedScalars = suggested.unicodeScalars.filter { scalar in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return false
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                return false
            }
            // Reject Unicode bidirectional formatting controls (U+202A..U+202E, U+2066..U+2069, U+200E, U+200F)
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

        // 3. Strip leading dots (prevents hidden dotfiles and `..foo` tricks) and trailing dots/spaces.
        while candidate.hasPrefix(".") || candidate.hasPrefix(" ") {
            candidate.removeFirst()
        }
        while candidate.hasSuffix(".") || candidate.hasSuffix(" ") {
            candidate.removeLast()
        }

        if candidate.isEmpty || candidate == "." || candidate == ".." {
            return fallbackDownloadFilename
        }

        // 4. Enforce bounded filename length while preserving the file extension when possible.
        if candidate.count > maxFilenameLength {
            candidate = truncatePreservingExtension(candidate, maxLength: maxFilenameLength)
        }

        return candidate.isEmpty ? fallbackDownloadFilename : candidate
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
