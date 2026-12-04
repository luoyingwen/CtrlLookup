import Foundation
import SQLite3
import CtrlLookupCore

private let SQLITE_TRANSIENT_VALUE = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class OfflineDictionary {
    public static var defaultPath: String { AppPaths.englishDictionaryPath }
    public static var chinesePath: String { AppPaths.chineseDictionaryPath }

    public let path: String

    public init(path: String) {
        self.path = path
    }

    public func lookup(_ normalizedWord: String) -> String? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        var stmt: OpaquePointer?
        let sql = "SELECT gloss FROM entry WHERE word = ?1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, normalizedWord, -1, SQLITE_TRANSIENT_VALUE)
        guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        let gloss = String(cString: cStr)
        return gloss.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : gloss
    }
}

public final class OfflineDictionaries {
    private let english: OfflineDictionary
    private let chinese: OfflineDictionary

    public init(englishPath: String = OfflineDictionary.defaultPath, chinesePath: String = OfflineDictionary.chinesePath) {
        self.english = OfflineDictionary(path: englishPath)
        self.chinese = OfflineDictionary(path: chinesePath)
    }

    public func lookup(_ query: DictionaryQuery) -> String? {
        switch query.direction {
        case .englishToChinese: return english.lookup(query.term)
        case .chineseToEnglish: return chinese.lookup(query.term)
        }
    }
}
