import Foundation
import SQLite3
import CryptoKit
import zlib
import CtrlLookupCore

private let SQLITE_TRANSIENT_BUILDER = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DictionaryBuildError: Error, LocalizedError {
    case alreadyExists
    case noUsableEntries
    case invalidData(String)
    case sqliteError(String)
    case ioError(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyExists: return "The dictionary already exists."
        case .noUsableEntries: return "No usable dictionary entries were found."
        case .invalidData(let msg): return msg
        case .sqliteError(let msg): return "SQLite error: \(msg)"
        case .ioError(let msg): return "I/O error: \(msg)"
        }
    }
}

public enum DictionaryBuilder {
    static let entrySchema = "PRAGMA user_version = 1; CREATE TABLE entry (word TEXT PRIMARY KEY, gloss TEXT NOT NULL) WITHOUT ROWID;"

    public static func build(csvPath: String, destination: String, overwrite: Bool = false) throws -> Int {
        try buildStaged(destination: destination, overwrite: overwrite) { staging in
            try importEcdict(csvPath: csvPath, staging: staging)
        }
    }

    static func buildStaged(destination: String, overwrite: Bool, importBlock: (String) throws -> Int) throws -> Int {
        let destURL = URL(fileURLWithPath: destination).standardizedFileURL
        try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !overwrite && FileManager.default.fileExists(atPath: destURL.path) {
            throw DictionaryBuildError.alreadyExists
        }
        let stagingPath = destURL.path + ".\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).tmp"
        defer {
            try? FileManager.default.removeItem(atPath: stagingPath)
        }
        let count = try importBlock(stagingPath)
        if count == 0 {
            throw DictionaryBuildError.noUsableEntries
        }
        let stagingURL = URL(fileURLWithPath: stagingPath)
        if overwrite && FileManager.default.fileExists(atPath: destURL.path) {
            _ = try FileManager.default.replaceItemAt(destURL, withItemAt: stagingURL)
        } else {
            try FileManager.default.moveItem(at: stagingURL, to: destURL)
        }
        return count
    }

    private static func importEcdict(csvPath: String, staging: String) throws -> Int {
        let rawData = try Data(contentsOf: URL(fileURLWithPath: csvPath))
        guard let content = String(data: rawData, encoding: .utf8) else {
            throw DictionaryBuildError.invalidData("ECDICT CSV must be valid UTF-8.")
        }
        let rows = try parseCSV(content)
        guard let header = rows.first else {
            throw DictionaryBuildError.invalidData("Expected ECDICT word and translation columns.")
        }
        guard let wordCol = header.firstIndex(of: "word"),
              let transCol = header.firstIndex(of: "translation") else {
            throw DictionaryBuildError.invalidData("Expected ECDICT word and translation columns.")
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(staging, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw DictionaryBuildError.sqliteError("Failed to open staging SQLite database.")
        }
        defer { sqlite3_close(db) }

        try execSQL(db, "BEGIN TRANSACTION;")
        try execSQL(db, entrySchema)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO entry (word, gloss) VALUES (?1, ?2)", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DictionaryBuildError.sqliteError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var count = 0
        for rowIndex in 1..<rows.count {
            let row = rows[rowIndex]
            if row.count != header.count {
                throw DictionaryBuildError.invalidData("Unexpected CSV column count at line \(rowIndex + 1).")
            }
            guard let key = EnglishHeadword.normalize(row[wordCol].trimmingCharacters(in: .whitespacesAndNewlines)) else {
                continue
            }
            let trans = row[transCol].replacingOccurrences(of: "\\n", with: "\n")
            let lines = trans
                .components(separatedBy: CharacterSet.newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(2)
            if lines.isEmpty { continue }
            let gloss = lines.joined(separator: "\n")

            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT_BUILDER)
            sqlite3_bind_text(stmt, 2, gloss, -1, SQLITE_TRANSIENT_BUILDER)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DictionaryBuildError.sqliteError(String(cString: sqlite3_errmsg(db)))
            }
            count += Int(sqlite3_changes(db))
        }

        try execSQL(db, "COMMIT;")
        try execSQL(db, "VACUUM;")
        return count
    }

    static func execSQL(_ db: OpaquePointer, _ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw DictionaryBuildError.sqliteError(msg)
        }
    }

    /// RFC 4180 CSV parser preserving multiline quoted fields.
    static func parseCSV(_ input: String) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(input)
        var i = 0
        // Skip optional UTF-8 BOM
        if chars.first == "\u{FEFF}" { i = 1 }

        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(c)
                }
            } else {
                if c == "\"" && field.isEmpty {
                    inQuotes = true
                } else if c == "," {
                    row.append(field)
                    field = ""
                } else if c == "\r" || c == "\n" {
                    if c == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                        i += 1
                    }
                    row.append(field)
                    field = ""
                    if !(row.count == 1 && row[0].isEmpty) {
                        rows.append(row)
                    }
                    row = []
                } else {
                    field.append(c)
                }
            }
            i += 1
        }
        if inQuotes {
            throw DictionaryBuildError.invalidData("Unterminated quoted field in CSV.")
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }
}

public enum ChineseDictionaryBuilder {
    public static let sourceURL = "https://www.mdbg.net/chinese/export/cedict/cedict_1_0_ts_utf-8_mdbg.txt.gz"
    private static let licenseURL = "https://creativecommons.org/licenses/by-sa/4.0/"

    private struct GlossPair {
        let first: String
        var second: String?
    }

    public static func build(gzipPath: String, destination: String, overwrite: Bool = false) throws -> Int {
        try DictionaryBuilder.buildStaged(destination: destination, overwrite: overwrite) { staging in
            try importCedict(gzipPath: gzipPath, staging: staging)
        }
    }

    private static func importCedict(gzipPath: String, staging: String) throws -> Int {
        let gzData = try Data(contentsOf: URL(fileURLWithPath: gzipPath))
        let digest = SHA256.hash(data: gzData)
        let hash = digest.map { String(format: "%02x", $0) }.joined()

        let textData = try gunzipFile(path: gzipPath)
        guard let text = String(data: textData, encoding: .utf8) else {
            throw DictionaryBuildError.invalidData("CC-CEDICT text must be valid UTF-8.")
        }

        var entries: [String: GlossPair] = [:]
        var hasTitle = false
        var hasLicense = false
        var lineNumber = 0

        for rawLine in text.components(separatedBy: CharacterSet.newlines) {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line == "# CC-CEDICT" { hasTitle = true }
                if line == "# " + licenseURL { hasLicense = true }
                continue
            }

            guard let pinyinRange = line.range(of: " ["),
                  let defsRange = line.range(of: "] /", range: pinyinRange.lowerBound..<line.endIndex),
                  line.hasSuffix("/"),
                  defsRange.upperBound < line.index(before: line.endIndex) else {
                throw DictionaryBuildError.invalidData("Invalid CC-CEDICT entry at line \(lineNumber).")
            }
            let headPart = String(line[..<pinyinRange.lowerBound])
            let forms = headPart.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard forms.count == 2 else {
                throw DictionaryBuildError.invalidData("Invalid CC-CEDICT headwords at line \(lineNumber).")
            }
            let traditional = forms[0]
            let simplified = forms[1]
            let useTraditional = ChineseHeadword.isHeadword(traditional)
            let useSimplified = simplified != traditional && ChineseHeadword.isHeadword(simplified)
            if !useTraditional && !useSimplified { continue }

            let defsSlice = line[defsRange.upperBound..<line.index(before: line.endIndex)]
            for rawSense in defsSlice.split(separator: "/") {
                let sense = String(rawSense).trimmingCharacters(in: .whitespacesAndNewlines)
                if sense.isEmpty || sense.lowercased().hasPrefix("cl:") { continue }
                if useTraditional { addSense(&entries, headword: traditional, sense: sense) }
                if useSimplified { addSense(&entries, headword: simplified, sense: sense) }
            }
        }

        if !hasTitle || !hasLicense {
            throw DictionaryBuildError.invalidData("Expected the CC-CEDICT title and CC BY-SA 4.0 notice.")
        }
        if entries.isEmpty { return 0 }

        try writeDatabase(staging: staging, entries: entries, hash: hash)
        return entries.count
    }

    private static func addSense(_ entries: inout [String: GlossPair], headword: String, sense: String) {
        if var existing = entries[headword] {
            if existing.second == nil && existing.first != sense {
                existing.second = sense
                entries[headword] = existing
            }
        } else {
            entries[headword] = GlossPair(first: sense, second: nil)
        }
    }

    private static func writeDatabase(staging: String, entries: [String: GlossPair], hash: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(staging, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            throw DictionaryBuildError.sqliteError("Failed to open staging SQLite database.")
        }
        defer { sqlite3_close(db) }

        try DictionaryBuilder.execSQL(db, "BEGIN TRANSACTION;")
        try DictionaryBuilder.execSQL(db, DictionaryBuilder.entrySchema + " CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;")

        var metaStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO metadata (key, value) VALUES (?1, ?2)", -1, &metaStmt, nil) == SQLITE_OK, let metaStmt else {
            throw DictionaryBuildError.sqliteError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(metaStmt) }

        let metaRows: [(String, String)] = [
            ("source_url", sourceURL),
            ("source_sha256", hash),
            ("license_url", licenseURL),
            ("attribution", "CC-CEDICT contributors, published by MDBG; based on CEDICT by Paul Andrew Denisowski.")
        ]
        for (k, v) in metaRows {
            sqlite3_reset(metaStmt)
            sqlite3_bind_text(metaStmt, 1, k, -1, SQLITE_TRANSIENT_BUILDER)
            sqlite3_bind_text(metaStmt, 2, v, -1, SQLITE_TRANSIENT_BUILDER)
            guard sqlite3_step(metaStmt) == SQLITE_DONE else {
                throw DictionaryBuildError.sqliteError(String(cString: sqlite3_errmsg(db)))
            }
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO entry (word, gloss) VALUES (?1, ?2)", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DictionaryBuildError.sqliteError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        for (headword, pair) in entries {
            let gloss = pair.second.map { pair.first + "\n" + $0 } ?? pair.first
            sqlite3_reset(stmt)
            sqlite3_bind_text(stmt, 1, headword, -1, SQLITE_TRANSIENT_BUILDER)
            sqlite3_bind_text(stmt, 2, gloss, -1, SQLITE_TRANSIENT_BUILDER)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DictionaryBuildError.sqliteError(String(cString: sqlite3_errmsg(db)))
            }
        }

        try DictionaryBuilder.execSQL(db, "COMMIT;")
        try DictionaryBuilder.execSQL(db, "VACUUM;")
    }

    private static func gunzipFile(path: String) throws -> Data {
        guard let gz = gzopen(path, "rb") else {
            throw DictionaryBuildError.ioError("Failed to open gzip file at \(path).")
        }
        defer { gzclose(gz) }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let readBytes = gzread(gz, &buffer, UInt32(buffer.count))
            if readBytes > 0 {
                output.append(contentsOf: buffer[0..<Int(readBytes)])
            } else if readBytes == 0 {
                break
            } else {
                throw DictionaryBuildError.invalidData("Failed to decompress gzip file.")
            }
        }
        return output
    }
}
