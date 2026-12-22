import Foundation

/// Safe literal-prefix SQLite FTS5 `MATCH` query builder per Storage Contract B.
///
/// Guarantees:
/// - Never forwards raw address-bar text directly to SQLite FTS5 `MATCH`.
/// - Escapes embedded double quotes by doubling them (`"` -> `""`).
/// - Wraps each bounded token in double quotes and places the prefix star `*` outside the quotes.
/// - Bounds maximum query length and token count to prevent pathological queries.
/// - Returns `nil` for empty or punctuation-only input so callers skip FTS5 completely.
public enum FTSQueryBuilder: Sendable {
    public static let maxQueryLength = 256
    public static let maxTokenCount = 12
    public static let maxTokenLength = 128

    /// Builds a single safe parameterized FTS5 `MATCH` expression (e.g. `"foo"* "bar"*`),
    /// or returns `nil` if the input contains no searchable alphanumeric tokens.
    public static func buildMatchExpression(for rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let boundedQuery = String(trimmed.prefix(maxQueryLength))

        // Replace control characters (including NUL bytes) with whitespace before tokenizing.
        let sanitized = String(
            boundedQuery.unicodeScalars.map { scalar -> Character in
                if scalar.value < 0x20 || scalar.value == 0x7F || CharacterSet.controlCharacters.contains(scalar) {
                    return " "
                }
                return Character(scalar)
            }
        )

        let rawChunks = sanitized.split(whereSeparator: { $0.isWhitespace })
        var formattedTokens: [String] = []
        formattedTokens.reserveCapacity(min(rawChunks.count, maxTokenCount))

        for chunk in rawChunks {
            guard formattedTokens.count < maxTokenCount else { break }

            let token = String(chunk.prefix(maxTokenLength))
            guard containsSearchableScalar(token) else {
                continue
            }

            // Escape embedded double quotes by doubling them, wrap in quotes, place `*` outside.
            let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
            formattedTokens.append("\"\(escaped)\"*")
        }

        guard !formattedTokens.isEmpty else {
            return nil
        }

        return formattedTokens.joined(separator: " ")
    }

    /// Returns `true` if `token` contains at least one Unicode letter or number so punctuation-only
    /// inputs (e.g. `"???..."`, `"&"`, `"---"`, `"\"\""`) never reach SQLite FTS5 `MATCH`.
    private static func containsSearchableScalar(_ token: String) -> Bool {
        for scalar in token.unicodeScalars {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                return true
            }
        }
        return false
    }
}
