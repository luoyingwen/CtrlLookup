import AppKit
import CtrlLookupDictionary

final class DiagnosticWindowController: NSWindowController {
    private let diagnostics: DiagnosticLog
    private let textView = NSTextView()

    init(diagnostics: DiagnosticLog) {
        self.diagnostics = diagnostics
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CtrlLookup 诊断日志"
        window.center()
        super.init(window: window)
        setupUI()
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    private func setupUI() {
        guard let content = window?.contentView else { return }

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        textView.isEditable = false
        textView.isSelectable = true
        textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.autoresizingMask = [.width]
        scroll.documentView = textView

        let refreshBtn = NSButton(title: "刷新", target: self, action: #selector(refreshAction))
        let copyBtn = NSButton(title: "复制全部", target: self, action: #selector(copyAllAction))
        let closeBtn = NSButton(title: "关闭", target: self, action: #selector(closeAction))
        let stack = NSStackView(views: [refreshBtn, copyBtn, NSView(), closeBtn])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(scroll)
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scroll.bottomAnchor.constraint(equalTo: stack.topAnchor, constant: -10),

            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
    }

    func refresh() {
        let lines = diagnostics.snapshot()
        textView.string = lines.isEmpty ? "暂无诊断日志。" : lines.joined(separator: "\n")
        textView.scrollToEndOfDocument(nil)
    }

    @objc private func refreshAction() {
        refresh()
    }

    @objc private func copyAllAction() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(textView.string, forType: .string)
    }

    @objc private func closeAction() {
        window?.orderOut(nil)
    }
}
