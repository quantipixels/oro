import Foundation

/// The user's words from words.txt. A line `wrong -> right` fixes the text
/// after transcription; a line with one word or name asks the model to listen
/// for it. A fix's right-hand side is listened for too, with the wrong side as
/// one way it can sound.
public struct Words: Sendable {
    private struct CompiledFixes: Sendable {
        let ordered: [(from: String, to: String)]
        let replacements: [[UInt8]: String]  // by `key` of the phrase
        let pattern: NSRegularExpression
    }

    public var fixes: [(from: String, to: String)] = [] {
        didSet { compiled = Self.compile(fixes) }
    }
    public var terms: [String: [String]] = [:]  // word -> what it can sound like
    private var compiled: CompiledFixes?

    public static let template = """
        # Your words, one per line. Lines starting with # are ignored.
        # A word or name on its own line: Oro listens for it.
        #   Kubernetes
        # What Oro hears -> what you want: Oro fixes it, and listens for the right side.
        #   teh -> the
        # Leave the right side empty to delete a word:
        #   um ->
        # To have Oro listen as you speak, turn on Listen for my words in
        # Settings → Model & Engine (off by default, Parakeet models only).

        """

    public init() {}

    public init(_ text: String) {
        for line in text.split(separator: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.components(separatedBy: "->").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty {
                // An empty right side deletes the word, so there is nothing to listen for.
                fixes.append((parts[0], parts[1]))
                if !parts[1].isEmpty { terms[parts[1], default: []].append(parts[0]) }
            } else if parts.count == 1 {
                terms[parts[0], default: []] += []
            }
        }
        compiled = Self.compile(fixes)
    }

    private static func compile(_ fixes: [(from: String, to: String)]) -> CompiledFixes? {
        guard !fixes.isEmpty else { return nil }
        // Longest first, with no capture groups: they make a long list many times slower.
        var seen = Set<String>()
        let ordered = fixes.filter { seen.insert($0.from.lowercased()).inserted }.sorted { $0.from.count > $1.from.count }
        let phrases = ordered.map { NSRegularExpression.escapedPattern(for: $0.from) }
        guard let pattern = try? NSRegularExpression(pattern: "\\b(?:" + phrases.joined(separator: "|") + ")\\b",
                                                     options: .caseInsensitive) else { return nil }
        let replacements = Dictionary(ordered.map { (key($0.from), $0.to) }, uniquingKeysWith: { first, _ in first })
        return CompiledFixes(ordered: ordered, replacements: replacements, pattern: pattern)
    }

    /// What two spellings the pattern treats as one have in common. Case is folded as the
    /// pattern folds it ("ß" is "SS"), which `lowercased()` doesn't. The bytes keep composed
    /// and decomposed letters apart, as the pattern does.
    private static func key(_ phrase: some StringProtocol) -> [UInt8] {
        Array(String(phrase).folding(options: .caseInsensitive, locale: nil).utf8)
    }

    /// The fix for text the pattern matched. A few old Cyrillic letter forms fold in the
    /// pattern but not in `key`, so those are asked of each phrase in turn.
    private static func replacement(for matched: Substring, in compiled: CompiledFixes) -> String? {
        if let replacement = compiled.replacements[key(matched)] { return replacement }
        // `String.range(of:options:)` doesn't fold them either; the regex object does.
        let whole = String(matched)
        return compiled.ordered.first {
            let pattern = "\\A(?:" + NSRegularExpression.escapedPattern(for: $0.from) + ")\\z"
            let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            return regex?.firstMatch(in: whole, range: NSRange(whole.startIndex..., in: whole)) != nil
        }?.to
    }

    /// Fixes match whole words and ignore case, in one pass: the longest match
    /// wins ("turn off -> turn off" protects it from "off -> auth"), and a fix's
    /// output is never fixed again.
    public func apply(_ text: String) -> String {
        guard let compiled else { return text }
        let pattern = compiled.pattern
        var stitched = Stitcher()
        var cursor = text.startIndex
        let matches = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for (index, match) in matches.enumerated() {
            guard let range = Range(match.range, in: text),
                  let replacement = Self.replacement(for: text[range], in: compiled) else { continue }
            if cursor < range.lowerBound { stitched.append(text[cursor..<range.lowerBound]) }
            guard replacement.isEmpty else {
                stitched.append(replacement[...])
                cursor = range.upperBound
                continue
            }
            let limit = matches.indices.contains(index + 1) ? Range(matches[index + 1].range, in: text)?.lowerBound : nil
            cursor = stitched.delete(text[range], followedBy: text[range.upperBound...], upTo: limit ?? text.endIndex)
        }
        if cursor < text.endIndex { stitched.append(text[cursor...]) }
        return stitched.output
    }

    /// Builds the fixed text and tidies what a deletion leaves behind, as Hex's
    /// text replacements do: no stray comma or double space, and the next word
    /// takes a capital when the deleted one opened a sentence with one.
    private struct Stitcher {
        var output = ""
        private var capitalizeNext = false

        private static let clause: Set<Character> = [".", "!", "?", ",", ";", ":"]
        private static let sentenceEnd: Set<Character> = [".", "!", "?", "\n"]

        private static func isBlank(_ c: Character) -> Bool { c == " " || c == "\t" }

        private var atSentenceStart: Bool {
            output.reversed().first { !Self.isBlank($0) }.map(Self.sentenceEnd.contains) ?? true
        }

        private mutating func trimBlanks() {
            while let last = output.last, Self.isBlank(last) { output.removeLast() }
        }

        mutating func append(_ segment: Substring) {
            guard capitalizeNext, let first = segment.firstIndex(where: { !$0.isWhitespace }) else {
                output += segment
                if segment.contains(where: { !$0.isWhitespace }) { capitalizeNext = false }
                return
            }
            output += segment[..<first]
            output += segment[first].isLowercase && atSentenceStart
                ? segment[first].uppercased() : String(segment[first])
            output += segment[segment.index(after: first)...]
            capitalizeNext = false
        }

        /// Drops `deleted` and the punctuation or space it orphans, and returns where
        /// the text carries on. `rest` is everything after the deletion, and `limit`
        /// the start of the next match.
        mutating func delete(_ deleted: Substring, followedBy rest: Substring, upTo limit: String.Index) -> String.Index {
            let between = rest[..<limit]
            let afterBlanks = between.drop(while: Self.isBlank).startIndex
            if atSentenceStart {
                // "Um, so" opens with the clause that follows: lose its comma and space.
                if deleted.first(where: \.isLetter)?.isUppercase == true { capitalizeNext = true }
                let afterPunctuation = between.drop { Self.clause.contains($0) }
                let next = afterPunctuation.drop(while: Self.isBlank)
                if (next.isEmpty && limit == rest.endIndex) || next.first?.isNewline == true { trimBlanks() }
                return next.startIndex
            }
            let remaining = rest.drop(while: Self.isBlank)
            let atEnd = remaining.isEmpty || remaining.first?.isNewline == true
            if between[afterBlanks...].first.map(Self.clause.contains) == true || atEnd {
                // "so, um." and "so um" end cleanly; "so, um, yes" keeps one comma.
                trimBlanks()
                if output.last == "," { output.removeLast() }
                return afterBlanks
            }
            return output.last.map(Self.isBlank) == true ? afterBlanks : between.startIndex
        }
    }
}
