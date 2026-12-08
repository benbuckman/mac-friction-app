import Foundation

/// What kind of block an event is, from the emoji or word right after the marker: a kind of
/// exercise, or meditation. Each kind has several emoji and words. See "Kinds" in DESIGN.md.
enum BlockKind: String, CaseIterable, Sendable {
    case run, ride, lift, yoga, meditation

    /// Each kind's emoji, by its base Unicode scalar. Gender, skin tone, and the variation
    /// marker come after the base scalar, so 🧘🏽‍♀️ still means meditation.
    static let byScalar: [Unicode.Scalar: BlockKind] = [
        "\u{1F3C3}": .run,         // 🏃
        "\u{1F6B4}": .ride,        // 🚴
        "\u{1F6B2}": .ride,        // 🚲
        "\u{1F3CB}": .lift,        // 🏋
        "\u{1F4AA}": .lift,        // 💪
        "\u{1F646}": .yoga,        // 🙆
        "\u{1F9D8}": .meditation,  // 🧘
        "\u{1FAB7}": .meditation,  // 🪷
    ]

    /// Each kind's words, lowercased. They match as whole words, regardless of capitals.
    static let byWord: [String: BlockKind] = [
        "run": .run,
        "ride": .ride, "bike": .ride,
        "lift": .lift, "strength": .lift, "gym": .lift,
        "yoga": .yoga, "stretch": .yoga,
        "meditate": .meditation, "meditation": .meditation,
    ]

    /// The kind named at the start of `label`, the part of a title after the marker.
    static func detect(in label: String) -> BlockKind? {
        if let scalar = label.unicodeScalars.first, let kind = byScalar[scalar] { return kind }
        let word = label.prefix(while: { $0.isLetter }).lowercased()
        return byWord[word]
    }
}

/// Decides whether an event title marks a block. Pure, so it's tested without a calendar.
enum BlockMatcher {
    /// The default marker.
    static let defaultMarker = "🛑"

    /// What a matching title says after the marker.
    struct Match: Equatable {
        /// The kind, when an activity emoji follows the marker.
        var kind: BlockKind?
        /// The rest of the title, after the marker.
        var label: String
    }

    /// Returns a match when `title` starts with `marker`, or nil.
    ///
    /// - Leading spaces in the title are ignored.
    /// - The invisible variation markers (U+FE0E, U+FE0F) are ignored on both sides, so 🛑 and
    ///   🛑️ are the same.
    /// - Letters match regardless of capitals and accents.
    /// - A marker that ends in a letter or digit must end at a word boundary, so the keyword
    ///   "block" matches "Block: run" but not "Blockchain call".
    static func match(title: String, marker: String) -> Match? {
        let needle = normalize(marker).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let haystack = normalize(title).drop(while: { $0.isWhitespace })

        guard let range = haystack.range(of: needle, options: [.anchored, .caseInsensitive, .diacriticInsensitive])
        else { return nil }

        let rest = haystack[range.upperBound...]
        if let last = needle.last, last.isLetter || last.isNumber,
           let next = rest.first, next.isLetter || next.isNumber {
            return nil
        }

        let label = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = BlockKind.detect(in: label)
        return Match(kind: kind, label: label)
    }

    private static func normalize(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 != "\u{FE0F}" && $0 != "\u{FE0E}" }))
    }
}
