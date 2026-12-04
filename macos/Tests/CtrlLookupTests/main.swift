import Foundation
import zlib
import CtrlLookupCore
import CtrlLookupDictionary

var passed = 0
var failed = 0

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String, file: StaticString = #file, line: UInt = #line) {
    if actual != expected {
        fputs("FAIL [\(label)] (\(file):\(line)): expected [\(expected)], got [\(actual)]\n", stderr)
        failed += 1
    } else {
        passed += 1
    }
}

func assertTrue(_ cond: Bool, _ label: String, file: StaticString = #file, line: UInt = #line) {
    if !cond {
        fputs("FAIL [\(label)] (\(file):\(line))\n", stderr)
        failed += 1
    } else {
        passed += 1
    }
}

func assertNil<T>(_ value: T?, _ label: String, file: StaticString = #file, line: UInt = #line) {
    if let value {
        fputs("FAIL [\(label)] (\(file):\(line)): expected nil, got [\(value)]\n", stderr)
        failed += 1
    } else {
        passed += 1
    }
}

func writeGzip(_ string: String, to path: String) throws {
    guard let gz = gzopen(path, "wb") else {
        throw NSError(domain: "CtrlLookupTests", code: 1)
    }
    defer { gzclose(gz) }
    let bytes = Array(string.utf8)
    _ = bytes.withUnsafeBytes { raw in
        gzwrite(gz, raw.baseAddress, UInt32(raw.count))
    }
}

func editsSummary(_ original: String, _ revised: String) -> String {
    let ns = revised as NSString
    return PolishDiff.findEdits(original: original, revised: revised)
        .filter { $0.deletedText == nil }
        .map { "\($0.start):\($0.length):\(ns.substring(with: NSRange(location: $0.start, length: $0.length)))" }
        .joined(separator: "|")
}

func describeEdits(_ original: String, _ revised: String) -> String {
    let ns = revised as NSString
    var out = ""
    var cursor = 0
    for edit in PolishDiff.findEdits(original: original, revised: revised) {
        if cursor < edit.start {
            out += ns.substring(with: NSRange(location: cursor, length: edit.start - cursor))
        }
        if let deleted = edit.deletedText {
            let leadTrimmed = deleted.drop(while: { $0.isWhitespace })
            let lead = deleted.utf16.count - leadTrimmed.utf16.count
            let trailTrimmed = deleted.reversed().drop(while: { $0.isWhitespace })
            let end = trailTrimmed.reduce(0) { $0 + $1.utf16.count }
            let nsDel = deleted as NSString
            out += nsDel.substring(with: NSRange(location: 0, length: lead))
            out += "<del>" + nsDel.substring(with: NSRange(location: lead, length: end - lead)) + "</del>"
            out += nsDel.substring(with: NSRange(location: end, length: nsDel.length - end))
        } else {
            out += "<add>" + ns.substring(with: NSRange(location: edit.start, length: edit.length)) + "</add>"
        }
        cursor = edit.start + edit.length
    }
    if cursor < ns.length {
        out += ns.substring(from: cursor)
    }
    return out
}

func runAllTests() async throws {
    // 1. English headwords
    assertEqual(EnglishHeadword.fromSelection("  (WEEK.)\r\n"), "week", "en headword trim")
    assertEqual(EnglishHeadword.fromSelection("“Don’t”"), "don't", "en apostrophe")
    assertEqual(EnglishHeadword.fromSelection("well-known"), "well-known", "en hyphen")
    assertEqual(EnglishHeadword.fromSelection("I"), "i", "en single letter")
    for value in ["next week", "week\nend", "中文", "http://example.com", "example.com", "foo_bar",
                  "week2", "--word", "well--known", "a-'b", "", String(repeating: "a", count: 49)] {
        assertNil(EnglishHeadword.fromSelection(value), "en reject \(value)")
    }

    // 2. Chinese headwords & DictionaryQuery
    assertEqual(ChineseHeadword.fromSelection("  「电脑。」 "), "电脑", "zh headword trim")
    assertEqual(ChineseHeadword.fromSelection("電腦"), "電腦", "zh traditional")
    assertEqual(ChineseHeadword.fromSelection("画蛇添足"), "画蛇添足", "zh idiom")
    assertNil(ChineseHeadword.fromSelection("电脑 computer"), "zh mixed")
    assertNil(ChineseHeadword.fromSelection(String(repeating: "汉", count: 33)), "zh >32")

    assertEqual(DictionaryQuery.fromSelection("WEEK."), DictionaryQuery(direction: .englishToChinese, term: "week", headword: true), "query en word")
    assertEqual(DictionaryQuery.fromSelection("「星期。」"), DictionaryQuery(direction: .chineseToEnglish, term: "星期", headword: true), "query zh word")
    assertEqual(DictionaryQuery.fromSelection("next week"), DictionaryQuery(direction: .englishToChinese, term: "next week", headword: false), "query en passage")
    assertEqual(DictionaryQuery.fromSelection("请尽快回复，谢谢！"), DictionaryQuery(direction: .chineseToEnglish, term: "请尽快回复，谢谢！", headword: false), "query zh passage")
    assertNil(DictionaryQuery.fromSelection("https://example.com/path"), "query url ignored")

    // 3. WritingQuery
    assertEqual(WritingQuery.fromSelection("  (ReCieve!)\r\n"), WritingQuery(task: .spelling, text: "(ReCieve!)"), "writing spelling")
    assertEqual(WritingQuery.fromSelection("Well-Known"), WritingQuery(task: .spelling, text: "Well-Known"), "writing hyphen spelling")
    assertEqual(WritingQuery.fromSelection("Please\nadvise."), WritingQuery(task: .polish, text: "Please\nadvise."), "writing multiline polish")
    assertEqual(WritingQuery.fromSelection("电脑"), WritingQuery(task: .polish, text: "电脑"), "writing zh polish")
    assertNil(WritingQuery.fromSelection(" https://example.com/path "), "writing url ignored")
    let prefix = String(repeating: "a", count: 1199)
    assertEqual(WritingQuery.fromSelection(prefix + "🙂 word"), WritingQuery(task: .polish, text: prefix), "writing surrogate boundary")

    // 4. PolishDiff
    assertEqual(editsSummary("Please respond very soon.", "Please, reply promptly."), "6:16:, reply promptly", "polish replace")
    assertEqual(editsSummary("Please reply me soon.", "Please reply to me soon."), "13:2:to", "polish insert")
    assertEqual(editsSummary("please send the document now!", "Please send the document this week."), "0:6:Please|25:10:this week.", "polish multi")
    assertEqual(editsSummary("please reply?", "Please reply.!"), "0:6:Please|12:2:.!", "polish punct")
    assertEqual(editsSummary("Please reply very soon.", "Please reply soon."), "", "polish pure delete has no add")
    assertEqual(editsSummary("Please reply.\nThank you!", "Please   reply.\r\n\r\nThank you!"), "", "polish whitespace ignored")
    assertEqual(describeEdits("Please really reply me soon.", "Please reply to me soon."), "Please <del>really</del> reply <add>to</add> me soon.", "polish del+add")
    assertEqual(describeEdits("Please really reply.", "Please\nreply."), "Please <del>really</del>\nreply.", "polish del newline")
    assertEqual(describeEdits("Honestly, we agree completely.", "we agree."), "<del>Honestly,</del> we agree <del>completely</del>.", "polish edge dels")
    assertEqual(describeEdits("It works. Really.", "It works."), "It works. <del>Really.</del>", "polish end del")
    assertEqual(describeEdits("Hello, world!", "Hello world!"), "Hello<del>,</del> world!", "polish punct del")
    assertEqual(describeEdits("🙂 Hello!", "Hello!"), "<del>🙂</del> Hello!", "polish emoji del")
    assertEqual(editsSummary("Hi\n buddy!", "  Hello\r\n  friend!"), "2:5:Hello|11:6:friend", "polish crlf")
    assertEqual(editsSummary("请尽快回复。", "请尽快答复。"), "3:1:答", "polish cjk grapheme")
    assertEqual(editsSummary("大吉。", "𠮷字。"), "0:3:𠮷字", "polish supplementary cjk")
    assertEqual(editsSummary("Hello👋!", "Hello👩🏽‍💻!"), "5:7:👩🏽‍💻", "polish zwj emoji")
    assertEqual(editsSummary("cafe only", "cafe\u{0301} only"), "0:5:cafe\u{0301}", "polish combining acute")
    assertEqual(editsSummary("old", String(repeating: "x", count: PreviewText.maximumLength + 1)), "", "polish max length cap")

    // 5. PopupPlacement & SelectionCycle
    let work = PixelRect(left: 0, top: 25, right: 1440, bottom: 900)
    let placed = PopupPlacement.fit(anchor: PixelRect(left: 600, top: 400, right: 680, bottom: 420), work: work, desired: PixelSize(width: 200, height: 80), gap: 6)
    assertEqual(placed.bottom, 394, "placement above")
    let below = PopupPlacement.fit(anchor: PixelRect(left: 10, top: 30, right: 50, bottom: 50), work: work, desired: PixelSize(width: 200, height: 80), gap: 6)
    assertEqual(below.top, 56, "placement below")
    assertEqual(below.left, 0, "placement clamped left")

    let cycle = SelectionCycle(doubleClickMs: 500, mode: .none)
    cycle.setForeground(101)
    cycle.leftDown(source: 101, position: PixelPoint(x: 100, y: 100), shift: false, now: 1000)
    cycle.setMode(.lookup)
    cycle.leftUp(position: PixelPoint(x: 150, y: 100), now: 1050)
    assertNil(cycle.advance(now: 1060), "cycle debounce")
    let probe = cycle.advance(now: 1090)
    assertTrue(probe != nil && probe?.mode == .lookup, "cycle probe ready")
    assertTrue(cycle.complete(probe: probe!, usable: true, now: 1100), "cycle complete")
    assertTrue(cycle.visible && cycle.canEnrich(probe: probe!), "cycle visible & enrichable")
    cycle.setMode(.none)
    assertTrue(!cycle.visible && !cycle.canEnrich(probe: probe!), "cycle dismiss on modifier release")

    // macOS Option-only trigger: Control never activates
    assertEqual(SelectionModifiers.activeMacMode(option: false, control: true, command: false), .none, "mac control disabled")
    assertEqual(SelectionModifiers.activeMacMode(option: true, control: true, command: false), .none, "mac ctrl+option suppressed")
    assertEqual(SelectionModifiers.activeMacMode(option: true, control: false, command: true), .none, "mac cmd+option suppressed")
    assertEqual(SelectionModifiers.activeMacMode(option: true, control: false, command: false, optionMode: .writing), .writing, "mac option writing")
    assertEqual(SelectionModifiers.activeMacMode(option: true, control: false, command: false, optionMode: .lookup), .lookup, "mac option lookup")

    // Hold-after-selection trigger
    cycle.setMode(.writing)
    cycle.triggerHold(source: 101, position: PixelPoint(x: 200, y: 200), now: 2000)
    let holdProbe = cycle.advance(now: 2000)
    assertTrue(holdProbe != nil && holdProbe?.mode == .writing, "hold probe fires immediately")
    assertTrue(cycle.complete(probe: holdProbe!, usable: true, now: 2010), "hold probe completes")
    cycle.setMode(.none)
    assertTrue(!cycle.visible, "hold probe dismisses on option release")

    // 6. Offline dictionaries (ECDICT & CC-CEDICT) + LookupHistory
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("CtrlLookup-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let csv = tempDir.appendingPathComponent("words.csv").path
    let enDb = tempDir.appendingPathComponent("words.sqlite").path
    try """
    word,translation
    Week,"n. 星期, 周\\nn. 工作周\\nn. 第三行忽略"
    "not valid","忽略"
    """.write(toFile: csv, atomically: true, encoding: .utf8)
    assertEqual(try DictionaryBuilder.build(csvPath: csv, destination: enDb, overwrite: false), 1, "ecdict build count")
    let enDict = OfflineDictionary(path: enDb)
    assertEqual(enDict.lookup("week"), "n. 星期, 周\nn. 工作周", "ecdict lookup")
    var threwExisting = false
    do { _ = try DictionaryBuilder.build(csvPath: csv, destination: enDb, overwrite: false) } catch { threwExisting = true }
    assertTrue(threwExisting, "ecdict preserves existing")

    let gzPath = tempDir.appendingPathComponent("cedict.txt.gz").path
    let zhDb = tempDir.appendingPathComponent("zh.sqlite").path
    try writeGzip("""
    # CC-CEDICT
    # https://creativecommons.org/licenses/by-sa/4.0/
    電腦 电脑 [dian4 nao3] /computer/CL:臺|台[tai2]/electronic brain/extra sense/
    畫蛇添足 画蛇添足 [hua4 she2 tian1 zu2] /to ruin the effect by adding sth superfluous/
    """, to: gzPath)
    assertEqual(try ChineseDictionaryBuilder.build(gzipPath: gzPath, destination: zhDb, overwrite: false), 4, "cedict build count")
    let zhDict = OfflineDictionary(path: zhDb)
    assertEqual(zhDict.lookup("电脑"), "computer\nelectronic brain", "cedict simplified")
    assertEqual(zhDict.lookup("電腦"), "computer\nelectronic brain", "cedict traditional")
    assertEqual(zhDict.lookup("画蛇添足"), "to ruin the effect by adding sth superfluous", "cedict idiom")

    let histPath = tempDir.appendingPathComponent("lookup-history.txt").path
    let history = LookupHistory(path: histPath)
    history.record(query: DictionaryQuery(direction: .englishToChinese, term: "week", headword: true), gloss: "n. 星期")
    history.record(query: DictionaryQuery(direction: .chineseToEnglish, term: "电脑", headword: true), gloss: "computer\nsee also 计算机")
    history.record(query: DictionaryQuery(direction: .englishToChinese, term: "next week", headword: false), gloss: "下周")
    assertEqual(try String(contentsOfFile: histPath, encoding: .utf8), "week\ncomputer\n", "lookup history filter")

    // 7. LLM Client & Diagnostics
    final class StubState: @unchecked Sendable {
        var calls = 0
        var lastBody: [String: Any]?
        var nextStatus = 200
        var nextContent = "接收"
    }
    let state = StubState()
    let transport: LlmTransport = { request in
        state.calls += 1
        if let data = request.httpBody, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            state.lastBody = obj
        }
        let payload: [String: Any] = ["choices": [["message": ["content": state.nextContent]]]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return (data, HTTPURLResponse(url: request.url!, statusCode: state.nextStatus, httpVersion: nil, headerFields: nil)!)
    }
    let diag = DiagnosticLog()
    let client = LlmClient.load(endpoint: "https://api.deepseek.com/chat/completions", model: "deepseek-chat", apiKey: "secret", settingsPath: "", transport: transport, diagnostics: diag)!
    let lookup = DictionaryQuery.fromSelection("recieve")!
    assertEqual(await client.translate(lookup), "接收", "llm translate")
    assertEqual((state.lastBody?["thinking"] as? [String: String])?["type"], "disabled", "deepseek thinking disabled")
    assertEqual(await client.translate(lookup), "接收", "llm translate cached")
    assertEqual(state.calls, 1, "llm cache avoids second call")

    state.nextContent = "1. receive\n- receiver\nreceived\nreceives\nreceiving\nextra"
    let spelling = WritingQuery.fromSelection("recieve")!
    assertEqual(await client.assist(spelling), "receive\nreceiver\nreceived\nreceives\nreceiving", "llm spelling")
    assertEqual(state.calls, 2, "llm spelling separate call")

    state.nextContent = "Please reply as soon as possible.\r\nThank you!"
    let polish = WritingQuery.fromSelection("请尽快回我\n谢谢")!
    assertEqual(await client.assist(polish), "Please reply as soon as possible.\nThank you!", "llm polish")
    assertEqual(state.calls, 3, "llm polish call")

    state.nextStatus = 503
    assertNil(await client.assist(spelling), "llm error returns nil")

    let logText = diag.snapshot().joined(separator: "\n")
    assertTrue(!logText.contains("secret") && !logText.contains("deepseek.com"), "diagnostics redact secrets")
}

let sem = DispatchSemaphore(value: 0)
Task {
    do {
        try await runAllTests()
    } catch {
        fputs("UNCAUGHT ERROR: \(error)\n", stderr)
        failed += 1
    }
    sem.signal()
}
sem.wait()

print("CtrlLookupTests: \(passed) passed, \(failed) failed.")
exit(failed == 0 ? 0 : 1)
