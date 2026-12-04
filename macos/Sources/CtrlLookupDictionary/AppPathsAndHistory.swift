import Foundation

public enum AppPaths {
    public static var applicationSupportRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// Match the legacy SelectionPreview folder name so dictionary layout mirrors Windows.
    public static var dictionaryDirectory: URL {
        applicationSupportRoot.appendingPathComponent("SelectionPreview", isDirectory: true)
    }

    public static var configDirectory: URL {
        applicationSupportRoot.appendingPathComponent("CtrlLookup", isDirectory: true)
    }

    public static var englishDictionaryPath: String {
        dictionaryDirectory.appendingPathComponent("dictionary-v1.sqlite").path
    }

    public static var chineseDictionaryPath: String {
        dictionaryDirectory.appendingPathComponent("dictionary-zh-v1.sqlite").path
    }

    public static var llmSettingsPath: String {
        configDirectory.appendingPathComponent("llm.json").path
    }

    public static var lookupHistoryPath: String {
        configDirectory.appendingPathComponent("lookup-history.txt").path
    }
}

public final class DiagnosticLog: @unchecked Sendable {
    public static let capacity = 200
    private let lock = NSLock()
    private var entries: [String] = []
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    public init() {}

    /// Pass only fixed messages and safe metadata (never API keys, URLs, model names, selected text, or server bodies).
    public func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        if entries.count == Self.capacity {
            entries.removeFirst()
        }
        entries.append("\(formatter.string(from: Date()))  \(message)")
    }

    public func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

import CtrlLookupCore

public final class LookupHistory {
    public static var defaultPath: String { AppPaths.lookupHistoryPath }

    private let path: String

    public init(path: String = LookupHistory.defaultPath) {
        self.path = path
    }

    public func record(query: DictionaryQuery, gloss: String?) {
        guard query.headword, let gloss, !gloss.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let entry: String?
        switch query.direction {
        case .englishToChinese:
            entry = EnglishHeadword.normalize(query.term)
        case .chineseToEnglish:
            let lines = gloss
                .replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { Self.isEnglishGloss($0) }
            entry = lines.isEmpty ? nil : lines.joined(separator: "\n")
        }

        guard let entry, !entry.isEmpty else { return }

        do {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let line = entry + "\n"
            if FileManager.default.fileExists(atPath: path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                if let data = line.data(using: .utf8) {
                    try handle.write(contentsOf: data)
                }
            } else {
                try line.write(to: url, atomically: true, encoding: .utf8)
            }
        } catch {
            // History is best-effort and must not prevent lookup results.
        }
    }

    private static func isEnglishGloss(_ line: String) -> Bool {
        var hasLatin = false
        for scalar in line.unicodeScalars {
            if isLatinLetter(scalar) {
                hasLatin = true
                continue
            }
            let v = scalar.value
            let allowed = (v >= 0x20 && v <= 0x7E)
                || v == 0x2018 || v == 0x2019 // ‘ ’
                || v == 0x201C || v == 0x201D // “ ”
                || v == 0x2013 || v == 0x2014 // – —
                || v == 0x2026 // …
            if !allowed { return false }
        }
        return hasLatin
    }

    private static func isLatinLetter(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) { return true }
        if (v >= 0x00C0 && v <= 0x024F) || (v >= 0x1E00 && v <= 0x1EFF) {
            return CharacterSet.letters.contains(scalar)
        }
        return false
    }
}
