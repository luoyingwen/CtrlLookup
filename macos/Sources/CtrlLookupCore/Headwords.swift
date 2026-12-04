import Foundation

public enum LlmSelectionText {
    public static let maximumLength = 1200

    public static func limit(_ text: String) -> String? {
        if text.isEmpty || isAddress(text) { return nil }
        let utf16 = text.utf16
        if utf16.count <= maximumLength { return text }
        var endOffset = maximumLength
        let endIdx = utf16.index(utf16.startIndex, offsetBy: endOffset)
        let prevIdx = utf16.index(before: endIdx)
        let codeUnit = utf16[prevIdx]
        if codeUnit >= 0xD800 && codeUnit <= 0xDBFF {
            endOffset -= 1
        }
        let safeIdx = utf16.index(utf16.startIndex, offsetBy: endOffset)
        return String(utf16[utf16.startIndex..<safeIdx])
    }

    private static func isAddress(_ text: String) -> Bool {
        let lower = text.lowercased()
        let hasPrefix = lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.")
        guard hasPrefix else { return false }
        return !text.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}

public enum PreviewText {
    public static let maximumLength = 2048

    public static func limit(_ text: String) -> String {
        let utf16 = text.utf16
        if utf16.count <= maximumLength { return text }
        var endOffset = maximumLength
        let endIdx = utf16.index(utf16.startIndex, offsetBy: endOffset)
        let prevIdx = utf16.index(before: endIdx)
        let codeUnit = utf16[prevIdx]
        if codeUnit >= 0xD800 && codeUnit <= 0xDBFF {
            endOffset -= 1
        }
        let safeIdx = utf16.index(utf16.startIndex, offsetBy: endOffset)
        return (String(utf16[utf16.startIndex..<safeIdx]) ?? "") + "…"
    }
}

public enum EnglishHeadword {
    private static let maximumLength = 48
    private static let surroundingPunctuation = Set(".,!?;:()[]{}\"'‘’“”，。！？；：".unicodeScalars)

    public static func fromSelection(_ text: String) -> String? {
        let trimmed = trimWhitespace(text)
        let stripped = trimPunctuation(trimmed)
        return normalize(trimWhitespace(stripped))
    }

    public static func normalize(_ token: String) -> String? {
        guard !token.isEmpty, token.utf16.count <= maximumLength else { return nil }
        var previousWasLetter = false
        for scalar in token.unicodeScalars {
            let v = scalar.value
            let isLetter = (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
            if !isLetter {
                let isInternal = v == 0x27 || v == 0x2019 || v == 0x2D // ' ’ -
                if !previousWasLetter || !isInternal { return nil }
            }
            previousWasLetter = isLetter
        }
        guard previousWasLetter else { return nil }
        return token.replacingOccurrences(of: "’", with: "'").lowercased()
    }

    private static func trimWhitespace(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimPunctuation(_ s: String) -> String {
        var scalars = s.unicodeScalars[...]
        while let first = scalars.first, surroundingPunctuation.contains(first) {
            scalars = scalars.dropFirst()
        }
        while let last = scalars.last, surroundingPunctuation.contains(last) {
            scalars = scalars.dropLast()
        }
        return String(scalars)
    }
}

public enum ChineseHeadword {
    private static let maximumLength = 32
    private static let surroundingPunctuation = Set(".,!?;:()[]{}\"'‘’“”，。！？；：、（）［］【】「」『』《》〈〉…".unicodeScalars)

    public static func fromSelection(_ text: String) -> String? {
        var scalars = text.unicodeScalars[...]
        while let first = scalars.first, isBoundary(first) {
            scalars = scalars.dropFirst()
        }
        while let last = scalars.last, isBoundary(last) {
            scalars = scalars.dropLast()
        }
        let term = String(scalars)
        return isHeadword(term) ? term : nil
    }

    private static func isBoundary(_ scalar: UnicodeScalar) -> Bool {
        CharacterSet.whitespacesAndNewlines.contains(scalar) || surroundingPunctuation.contains(scalar)
    }

    public static func isHeadword(_ term: String) -> Bool {
        var count = 0
        for scalar in term.unicodeScalars {
            count += 1
            if count > maximumLength || !isHanScalar(scalar) { return false }
        }
        return count != 0
    }

    public static func isHanScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return v == 0x3007
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x20000 && v <= 0x2EE5F)
            || (v >= 0x2F800 && v <= 0x2FA1F)
            || (v >= 0x30000 && v <= 0x3347F)
    }
}
