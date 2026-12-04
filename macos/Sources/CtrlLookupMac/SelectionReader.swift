import AppKit
import ApplicationServices
import CtrlLookupCore
import CtrlLookupDictionary

/// Reads the active text selection via macOS Accessibility API without touching the clipboard or simulating keypresses.
enum SelectionReader {
    private static var initializedAXPids: Set<pid_t> = []

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func currentForegroundPID() -> Int {
        guard let app = NSWorkspace.shared.frontmostApplication else { return 0 }
        return Int(app.processIdentifier)
    }

    static func read(probe: Probe, diagnostics: DiagnosticLog? = nil) -> SelectionSnapshot? {
        guard isAccessibilityTrusted(prompt: false) else {
            diagnostics?.write("读取选区失败：未授予「辅助功能」权限。")
            return nil
        }
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              Int(frontApp.processIdentifier) == probe.source else {
            diagnostics?.write("读取选区跳过：前台窗口已切换。")
            return nil
        }

        let pid = frontApp.processIdentifier
        let appElement = AXUIElementCreateApplication(pid)
        let firstTimeForPid = !initializedAXPids.contains(pid)
        if firstTimeForPid {
            initializedAXPids.insert(pid)
            // Enable accessibility tree for Chromium/Electron apps (Chrome, Edge, VS Code, Cursor, Teams, Slack, Antigravity).
            AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }

        if let snap = readFromApplication(appElement: appElement, probe: probe, diagnostics: diagnostics) {
            return snap
        }

        // Chromium/Electron enables its AX tree asynchronously after AXManualAccessibility is first set.
        if firstTimeForPid {
            Thread.sleep(forTimeInterval: 0.08)
            if let snap = readFromApplication(appElement: appElement, probe: probe, diagnostics: diagnostics) {
                return snap
            }
        }

        diagnostics?.write("读取选区：未读取到有效选中文本（应用可能未选中文字或不支持无障碍选区）。")
        return nil
    }

    private static func readFromApplication(appElement: AXUIElement, probe: Probe, diagnostics: DiagnosticLog?) -> SelectionSnapshot? {
        var focusedRef: CFTypeRef?
        var focusStatus = AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef)
        if focusStatus != .success || focusedRef == nil {
            let systemWide = AXUIElementCreateSystemWide()
            focusStatus = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef)
        }
        guard focusStatus == .success, let focusedRef else {
            diagnostics?.write("读取选区：前台应用未提供焦点控件（AX 状态 \(focusStatus.rawValue)）。")
            return nil
        }
        let focused = focusedRef as! AXUIElement

        if isSecureElement(focused) {
            diagnostics?.write("读取选区：已跳过密码输入框。")
            return nil
        }

        // Check focused element, and walk up to 2 ancestor levels (some webviews/editors place selection on parent container).
        var current: AXUIElement? = focused
        for _ in 0..<3 {
            guard let element = current else { break }
            if isSecureElement(element) { return nil }
            if let (rawText, bounds) = extractSelection(from: element),
               !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let text = PreviewText.limit(rawText)
                let fallback = fallbackPoint(probe: probe, element: element)
                if bounds.isEmpty && fallback == nil { return nil }
                return SelectionSnapshot(text: text, bounds: bounds, fallback: fallback)
            }
            var parentRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentRef) == .success,
               let parentRef,
               CFGetTypeID(parentRef) == AXUIElementGetTypeID() {
                current = (parentRef as! AXUIElement)
            } else {
                break
            }
        }
        return nil
    }

    private static func extractSelection(from element: AXUIElement) -> (String, [PixelRect])? {
        // 1. Standard AXSelectedText + AXBoundsForRange
        var selectedTextRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedTextRef) == .success,
           let text = selectedTextRef as? String,
           !text.isEmpty {
            let bounds = boundsForSelectedRange(element: element)
            return (text, bounds)
        }

        // 2. WebKit / Safari / Chromium AXSelectedTextMarkerRange
        var markerRangeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markerRangeRef) == .success,
           let markerRangeRef {
            var markerTextRef: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                element,
                "AXStringForTextMarkerRange" as CFString,
                markerRangeRef,
                &markerTextRef
            ) == .success,
               let text = markerTextRef as? String,
               !text.isEmpty {
                var bounds: [PixelRect] = []
                var boundsRef: CFTypeRef?
                if AXUIElementCopyParameterizedAttributeValue(
                    element,
                    "AXBoundsForTextMarkerRange" as CFString,
                    markerRangeRef,
                    &boundsRef
                ) == .success,
                   let boundsRef,
                   let rect = pixelRect(fromAXValue: boundsRef) {
                    bounds.append(rect)
                }
                return (text, bounds)
            }
        }

        // 3. Fallback: AXValue + AXSelectedTextRange (still read-only AX, never touches clipboard)
        var rangeRef: CFTypeRef?
        var valueRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
           let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID(),
           let fullValue = valueRef as? String {
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange),
               cfRange.location >= 0, cfRange.length > 0 {
                let ns = fullValue as NSString
                if cfRange.location + cfRange.length <= ns.length {
                    let sub = ns.substring(with: NSRange(location: cfRange.location, length: cfRange.length))
                    let bounds = boundsForSelectedRange(element: element)
                    return (sub, bounds)
                }
            }
        }

        return nil
    }

    private static func boundsForSelectedRange(element: AXUIElement) -> [PixelRect] {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else {
            return []
        }
        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeRef,
            &boundsRef
        ) == .success,
              let boundsRef,
              let rect = pixelRect(fromAXValue: boundsRef) else {
            return []
        }
        return [rect]
    }

    private static func pixelRect(fromAXValue ref: CFTypeRef) -> PixelRect? {
        guard CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var cgRect = CGRect.zero
        guard AXValueGetValue(ref as! AXValue, .cgRect, &cgRect),
              cgRect.width > 0 || cgRect.height > 0 else {
            return nil
        }
        let rect = PixelRect(
            left: Int(floor(cgRect.minX)),
            top: Int(floor(cgRect.minY)),
            right: Int(ceil(max(cgRect.maxX, cgRect.minX + 1))),
            bottom: Int(ceil(max(cgRect.maxY, cgRect.minY + 1)))
        )
        return rect.isEmpty ? nil : rect
    }

    private static func fallbackPoint(probe: Probe, element: AXUIElement) -> PixelPoint? {
        if probe.gesture == .mouse {
            return probe.end
        }
        if let loc = CGEvent(source: nil)?.location {
            return PixelPoint(x: Int(loc.x), y: Int(loc.y))
        }
        return elementFrame(element)?.center
    }

    private static func isSecureElement(_ element: AXUIElement) -> Bool {
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           subrole == kAXSecureTextFieldSubrole as String {
            return true
        }
        return false
    }

    private static func elementFrame(_ element: AXUIElement) -> PixelRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posRef, let sizeRef,
              CFGetTypeID(posRef) == AXValueGetTypeID(),
              CFGetTypeID(sizeRef) == AXValueGetTypeID() else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else {
            return nil
        }
        return PixelRect(
            left: Int(floor(pos.x)),
            top: Int(floor(pos.y)),
            right: Int(ceil(pos.x + size.width)),
            bottom: Int(ceil(pos.y + size.height))
        )
    }
}
