import AppKit
import CtrlLookupCore

struct EnrichmentResult {
    let text: String
    let edits: [PolishEdit]?

    init(text: String, edits: [PolishEdit]? = nil) {
        self.text = text
        self.edits = edits
    }
}

/// Non-activating borderless floating HUD card that never steals focus or blocks mouse clicks.
final class PreviewPanel: NSPanel {
    private static let paperColor = NSColor(srgbRed: 0xF9 / 255.0, green: 0xFD / 255.0, blue: 0xFD / 255.0, alpha: 1)
    private static let inkColor = NSColor(srgbRed: 0x12 / 255.0, green: 0x32 / 255.0, blue: 0x43 / 255.0, alpha: 1)
    private static let edgeColor = NSColor(srgbRed: 0x6F / 255.0, green: 0x94 / 255.0, blue: 0x9C / 255.0, alpha: 1)
    private static let editHighlightColor = NSColor(srgbRed: 0xFF / 255.0, green: 0xEB / 255.0, blue: 0xAD / 255.0, alpha: 1)

    private struct CardPlacement {
        let work: PixelRect
        let anchor: PixelRect
    }

    private let containerView = NSView()
    private let textField = NSTextField(wrappingLabelWithString: "")
    private var placement: CardPlacement?
    private var currentOriginalText: String = ""

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        containerView.wantsLayer = true
        containerView.layer?.cornerRadius = 6
        containerView.layer?.borderWidth = 1
        containerView.layer?.masksToBounds = true

        textField.isEditable = false
        textField.isSelectable = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.lineBreakMode = .byWordWrapping
        textField.maximumNumberOfLines = 0
        textField.font = NSFont.systemFont(ofSize: 13)
        textField.translatesAutoresizingMaskIntoConstraints = false

        containerView.addSubview(textField)
        NSLayoutConstraint.activate([
            textField.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 10),
            textField.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -10),
            textField.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 8),
            textField.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -8)
        ])

        contentView = containerView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func present(snapshot: SelectionSnapshot, probe: Probe) -> Bool {
        var nearest = probe.gesture == .mouse ? probe.end : (snapshot.fallback ?? snapshot.bounds.first?.center ?? PixelPoint(x: 0, y: 0))
        guard var screen = screenContaining(axPoint: nearest) ?? NSScreen.main ?? NSScreen.screens.first else {
            return false
        }
        var monitor = axRect(fromAppKit: screen.frame)
        var lines = snapshot.bounds.map { $0.intersect(monitor) }.filter { !$0.isEmpty }
        if lines.isEmpty, let firstBound = snapshot.bounds.first {
            nearest = firstBound.center
            if let alt = screenContaining(axPoint: nearest) {
                screen = alt
                monitor = axRect(fromAppKit: screen.frame)
                lines = snapshot.bounds.map { $0.intersect(monitor) }.filter { !$0.isEmpty }
            }
        }

        let work = axRect(fromAppKit: screen.visibleFrame)
        guard !work.isEmpty, (!lines.isEmpty || snapshot.fallback != nil) else { return false }

        let anchor: PixelRect
        if lines.isEmpty {
            anchor = PopupPlacement.at(snapshot.fallback!)
        } else {
            anchor = makeAnchor(lines: lines, nearest: nearest)
        }

        applyTheme()
        currentOriginalText = snapshot.text
        textField.attributedStringValue = NSAttributedString(
            string: snapshot.text,
            attributes: baseTextAttributes()
        )

        let card = CardPlacement(work: work, anchor: anchor)
        let targetAXRect = measure(card: card)
        setFrame(appKitRect(fromAX: targetAXRect), display: true)
        orderFrontRegardless()
        placement = card
        return true
    }

    func showResult(_ result: EnrichmentResult, mode: SelectionMode) {
        guard isVisible, let card = placement else { return }
        let original = currentOriginalText
        let attr: NSAttributedString

        if mode == .writing {
            if let edits = result.edits, !edits.isEmpty {
                attr = buildPolishedAttributedString(text: result.text, edits: edits)
            } else {
                attr = NSAttributedString(string: result.text, attributes: baseTextAttributes())
            }
        } else {
            let combined = NSMutableAttributedString()
            var boldAttrs = baseTextAttributes()
            boldAttrs[.font] = NSFont.systemFont(ofSize: 13, weight: .semibold)
            combined.append(NSAttributedString(string: original, attributes: boldAttrs))
            combined.append(NSAttributedString(string: "\n", attributes: baseTextAttributes()))
            combined.append(NSAttributedString(string: result.text, attributes: baseTextAttributes()))
            attr = combined
        }

        textField.attributedStringValue = attr
        let targetAXRect = measure(card: card)
        setFrame(appKitRect(fromAX: targetAXRect), display: true)
    }

    func clear() {
        placement = nil
        currentOriginalText = ""
        if isVisible { orderOut(nil) }
        textField.stringValue = ""
    }

    private func applyTheme() {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let bg = highContrast ? NSColor.windowBackgroundColor : Self.paperColor
        let border = highContrast ? NSColor.labelColor : Self.edgeColor
        containerView.layer?.backgroundColor = bg.cgColor
        containerView.layer?.borderColor = border.cgColor
    }

    private func baseTextAttributes() -> [NSAttributedString.Key: Any] {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        return [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: highContrast ? NSColor.labelColor : Self.inkColor
        ]
    }

    func buildPolishedAttributedString(text: String, edits: [PolishEdit]) -> NSAttributedString {
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let base = baseTextAttributes()
        let result = NSMutableAttributedString()
        let nsText = text as NSString
        var cursor = 0

        for edit in edits {
            if cursor < edit.start {
                let unchanged = nsText.substring(with: NSRange(location: cursor, length: edit.start - cursor))
                result.append(NSAttributedString(string: unchanged, attributes: base))
            }
            if let deleted = edit.deletedText {
                let nsDel = deleted as NSString
                let leadTrimmed = deleted.drop(while: { $0.isWhitespace })
                let leadCount = deleted.utf16.count - leadTrimmed.utf16.count
                let trailTrimmed = deleted.reversed().drop(while: { $0.isWhitespace })
                let endCount = trailTrimmed.reduce(0) { $0 + $1.utf16.count }
                if leadCount > 0 {
                    result.append(NSAttributedString(string: nsDel.substring(with: NSRange(location: 0, length: leadCount)), attributes: base))
                }
                if endCount > leadCount {
                    var delAttrs = base
                    delAttrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    result.append(NSAttributedString(string: nsDel.substring(with: NSRange(location: leadCount, length: endCount - leadCount)), attributes: delAttrs))
                }
                if endCount < nsDel.length {
                    result.append(NSAttributedString(string: nsDel.substring(with: NSRange(location: endCount, length: nsDel.length - endCount)), attributes: base))
                }
            } else {
                var addAttrs = base
                addAttrs[.font] = NSFont.systemFont(ofSize: 13, weight: .semibold)
                if highContrast {
                    addAttrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                } else {
                    addAttrs[.backgroundColor] = Self.editHighlightColor
                }
                let added = nsText.substring(with: NSRange(location: edit.start, length: edit.length))
                result.append(NSAttributedString(string: added, attributes: addAttrs))
            }
            cursor = edit.start + edit.length
        }

        if cursor < nsText.length {
            result.append(NSAttributedString(string: nsText.substring(from: cursor), attributes: base))
        }
        return result
    }

    private func measure(card: CardPlacement) -> PixelRect {
        let maxWidth = min(420, card.work.width)
        let maxHeight = min(360, card.work.height)
        let maxTextWidth = CGFloat(max(40, maxWidth - 20))
        let attr = textField.attributedStringValue
        let bounding = attr.boundingRect(
            with: NSSize(width: maxTextWidth, height: CGFloat(max(20, maxHeight - 16))),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let desiredW = min(maxWidth, Int(ceil(bounding.width)) + 24)
        let desiredH = min(maxHeight, Int(ceil(bounding.height)) + 18)
        return PopupPlacement.fit(
            anchor: card.anchor,
            work: card.work,
            desired: PixelSize(width: max(desiredW, 32), height: max(desiredH, 24)),
            gap: 6
        )
    }

    private func makeAnchor(lines: [PixelRect], nearest: PixelPoint) -> PixelRect {
        let column = lines.min(by: { abs($0.center.y - nearest.y) < abs($1.center.y - nearest.y) })!
        let minTop = lines.map(\.top).min() ?? column.top
        let maxBottom = lines.map(\.bottom).max() ?? column.bottom
        return PixelRect(left: column.left, top: minTop, right: column.right, bottom: maxBottom)
    }

    // MARK: - Coordinate conversion (AX top-left <-> AppKit bottom-left using primary display height)

    private var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 900
    }

    private func axRect(fromAppKit rect: NSRect) -> PixelRect {
        let h = primaryScreenHeight
        let top = h - (rect.origin.y + rect.size.height)
        let bottom = h - rect.origin.y
        return PixelRect(
            left: Int(floor(rect.origin.x)),
            top: Int(floor(top)),
            right: Int(ceil(rect.origin.x + rect.size.width)),
            bottom: Int(ceil(bottom))
        )
    }

    private func appKitRect(fromAX rect: PixelRect) -> NSRect {
        let h = primaryScreenHeight
        let y = h - CGFloat(rect.bottom)
        return NSRect(x: CGFloat(rect.left), y: y, width: CGFloat(rect.width), height: CGFloat(rect.height))
    }

    private func screenContaining(axPoint: PixelPoint) -> NSScreen? {
        for screen in NSScreen.screens {
            let r = axRect(fromAppKit: screen.frame)
            if axPoint.x >= r.left && axPoint.x < r.right && axPoint.y >= r.top && axPoint.y < r.bottom {
                return screen
            }
        }
        return nil
    }
}
