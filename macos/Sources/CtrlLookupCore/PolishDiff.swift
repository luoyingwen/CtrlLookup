import Foundation

/// Offsets are UTF-16 code unit offsets in the revised text, matching NSAttributedString / NSRange directly.
public struct PolishEdit: Equatable, Hashable, Sendable {
    public let start: Int
    public let length: Int
    public let deletedText: String?

    public init(start: Int, length: Int, deletedText: String? = nil) {
        self.start = start
        self.length = length
        self.deletedText = deletedText
    }
}

public enum PolishDiff {
    private struct Token {
        let text: String
        let start: Int // UTF-16 offset
        let length: Int // UTF-16 length
        var end: Int { start + length }
    }

    public static func findEdits(original: String, revised: String) -> [PolishEdit] {
        if original == revised || original.utf16.count > PreviewText.maximumLength || revised.utf16.count > PreviewText.maximumLength {
            return []
        }

        let before = tokenize(original)
        let after = tokenize(revised)
        let width = after.count + 1
        var lengths = [UInt16](repeating: 0, count: (before.count + 1) * width)

        if !before.isEmpty && !after.isEmpty {
            for i in stride(from: before.count - 1, through: 0, by: -1) {
                for j in stride(from: after.count - 1, through: 0, by: -1) {
                    let cell = i * width + j
                    if before[i].text == after[j].text {
                        lengths[cell] = lengths[cell + width + 1] &+ 1
                    } else {
                        lengths[cell] = max(lengths[cell + width], lengths[cell + 1])
                    }
                }
            }
        }

        let originalNS = original as NSString
        let revisedNS = revised as NSString
        var edits: [PolishEdit] = []
        var oldIndex = 0
        var newIndex = 0
        var oldStart = 0
        var newStart = 0

        func addEdits() {
            if newStart < newIndex {
                var start = after[newStart].start
                var end = after[newStart].end
                if newStart + 1 < newIndex {
                    for i in (newStart + 1)..<newIndex {
                        let token = after[i]
                        let gap = revisedNS.substring(with: NSRange(location: end, length: token.start - end))
                        if gap.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) {
                            edits.append(PolishEdit(start: start, length: end - start))
                            start = token.start
                        }
                        end = token.end
                    }
                }
                edits.append(PolishEdit(start: start, length: end - start))
            } else if oldStart < oldIndex {
                let start = newStart == 0 ? 0 : after[newStart - 1].end
                let end = newIndex == after.count ? revisedNS.length : after[newIndex].start
                let originalStart = oldStart == 0 ? 0 : before[oldStart - 1].end
                let originalEnd = oldIndex == before.count ? originalNS.length : before[oldIndex].start
                let deleted = originalNS.substring(with: NSRange(location: originalStart, length: originalEnd - originalStart))
                let gap = revisedNS.substring(with: NSRange(location: start, length: end - start))
                if gap.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }) {
                    let trimmedEnd = deleted.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                    edits.append(PolishEdit(start: start, length: 0, deletedText: trimmedEnd))
                } else {
                    edits.append(PolishEdit(start: start, length: end - start, deletedText: deleted))
                }
            }
        }

        while oldIndex < before.count || newIndex < after.count {
            if oldIndex < before.count && newIndex < after.count && before[oldIndex].text == after[newIndex].text {
                addEdits()
                oldIndex += 1
                newIndex += 1
                oldStart = oldIndex
                newStart = newIndex
            } else if newIndex == after.count || (oldIndex < before.count &&
                lengths[(oldIndex + 1) * width + newIndex] >= lengths[oldIndex * width + newIndex + 1]) {
                oldIndex += 1
            } else {
                newIndex += 1
            }
        }
        addEdits()
        return edits
    }

    private static func tokenize(_ text: String) -> [Token] {
        let ns = text as NSString
        let totalLen = ns.length
        var tokens: [Token] = []
        var index = 0

        while index < totalLen {
            let range = ns.rangeOfComposedCharacterSequence(at: index)
            var end = range.location + range.length
            let firstUnit = ns.character(at: index)
            if let scalar = UnicodeScalar(firstUnit), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                index = end
                continue
            }
            if isWordLetter(ns, at: index) {
                while end < totalLen {
                    let ch = ns.character(at: end)
                    if (ch == 0x27 || ch == 0x2019 || ch == 0x2D) && end + 1 < totalLen && isWordLetter(ns, at: end + 1) {
                        end += 1
                    }
                    if !isWordLetter(ns, at: end) { break }
                    let nextRange = ns.rangeOfComposedCharacterSequence(at: end)
                    end = nextRange.location + nextRange.length
                }
            }
            let slice = ns.substring(with: NSRange(location: index, length: end - index))
            tokens.append(Token(text: slice, start: index, length: end - index))
            index = end
        }
        return tokens
    }

    private static func isWordLetter(_ ns: NSString, at index: Int) -> Bool {
        let range = ns.rangeOfComposedCharacterSequence(at: index)
        let str = ns.substring(with: range)
        guard let scalar = str.unicodeScalars.first else { return false }
        let v = scalar.value
        let isLetterOrDigit = CharacterSet.alphanumerics.contains(scalar)
        guard isLetterOrDigit else { return false }
        if ChineseHeadword.isHanScalar(scalar) { return false }
        if (v >= 0x3040 && v <= 0x30FF) || (v >= 0x0E00 && v <= 0x0EFF) || (v >= 0x1780 && v <= 0x17FF) {
            return false
        }
        return true
    }
}
