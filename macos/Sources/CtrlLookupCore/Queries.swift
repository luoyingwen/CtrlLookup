import Foundation

public enum LookupDirection: Equatable, Hashable, Sendable {
    case englishToChinese
    case chineseToEnglish
}

public struct DictionaryQuery: Equatable, Hashable, Sendable {
    public static let passageLimit = LlmSelectionText.maximumLength

    public let direction: LookupDirection
    public let term: String
    public let headword: Bool

    public init(direction: LookupDirection, term: String, headword: Bool = true) {
        self.direction = direction
        self.term = term
        self.headword = headword
    }

    public static func fromSelection(_ text: String) -> DictionaryQuery? {
        if let english = EnglishHeadword.fromSelection(text) {
            return DictionaryQuery(direction: .englishToChinese, term: english, headword: true)
        }
        if let chinese = ChineseHeadword.fromSelection(text) {
            return DictionaryQuery(direction: .chineseToEnglish, term: chinese, headword: true)
        }
        return passage(text)
    }

    private static func passage(_ text: String) -> DictionaryQuery? {
        guard let term = LlmSelectionText.limit(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        var han = 0
        var latin = 0
        for scalar in term.unicodeScalars {
            if ChineseHeadword.isHanScalar(scalar) {
                han += 1
            } else if (scalar.value >= 0x41 && scalar.value <= 0x5A) || (scalar.value >= 0x61 && scalar.value <= 0x7A) {
                latin += 1
            }
        }
        if han == 0 && latin == 0 { return nil }
        let direction: LookupDirection = han >= latin ? .chineseToEnglish : .englishToChinese
        return DictionaryQuery(direction: direction, term: term, headword: false)
    }
}

public enum WritingTask: Equatable, Hashable, Sendable {
    case spelling
    case polish
}

public struct WritingQuery: Equatable, Hashable, Sendable {
    public let task: WritingTask
    public let text: String

    public init(task: WritingTask, text: String) {
        self.task = task
        self.text = text
    }

    public static func fromSelection(_ text: String) -> WritingQuery? {
        let selection = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let input = LlmSelectionText.limit(selection) else { return nil }
        let task: WritingTask = EnglishHeadword.fromSelection(selection) != nil ? .spelling : .polish
        return WritingQuery(task: task, text: input)
    }
}
