import AppKit
import CtrlLookupCore
import CtrlLookupDictionary

let args = Set(CommandLine.arguments.dropFirst())

MainActor.assumeIsolated {
    if args.contains("--self-test") {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let panel = PreviewPanel()
        let probe = Probe(
            generation: 1,
            source: Int(ProcessInfo.processInfo.processIdentifier),
            gesture: .mouse,
            start: PixelPoint(x: 200, y: 200),
            end: PixelPoint(x: 260, y: 200),
            deadline: 1000,
            mode: .lookup
        )
        let snapshot = SelectionSnapshot(
            text: "week",
            bounds: [PixelRect(left: 200, top: 200, right: 260, bottom: 220)],
            fallback: PixelPoint(x: 230, y: 210)
        )
        let presented = panel.present(snapshot: snapshot, probe: probe)
        precondition(presented, "PreviewPanel failed to present")
        panel.showResult(EnrichmentResult(text: "n. 星期, 周"), mode: .lookup)
        let edits = PolishDiff.findEdits(original: "Please really reply me soon.", revised: "Please reply to me soon.")
        precondition(!edits.isEmpty, "PolishDiff produced no edits")
        let attr = panel.buildPolishedAttributedString(text: "Please reply to me soon.", edits: edits)
        precondition(attr.string.contains("really") && attr.string.contains("to"), "Polished attributed string mismatch")
        panel.showResult(EnrichmentResult(text: "Please reply to me soon.", edits: edits), mode: .writing)
        panel.clear()

        let log = DiagnosticLog()
        log.write("Self-test diagnostic entry")
        let diag = DiagnosticWindowController(diagnostics: log)
        diag.refresh()

        print("CTRL_LOOKUP_MAC_SELF_TEST_OK")
        exit(0)
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = AppController()
    app.delegate = controller
    app.run()
}
