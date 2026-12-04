import Foundation

public struct PixelPoint: Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

public struct PixelSize: Equatable, Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

/// Top-left origin rectangle (matching AXUIElement / Windows screen coordinates).
public struct PixelRect: Equatable, Hashable, Sendable {
    public let left: Int
    public let top: Int
    public let right: Int
    public let bottom: Int

    public init(left: Int, top: Int, right: Int, bottom: Int) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public var width: Int { right - left }
    public var height: Int { bottom - top }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var center: PixelPoint { PixelPoint(x: left + width / 2, y: top + height / 2) }

    public func intersect(_ other: PixelRect) -> PixelRect {
        PixelRect(
            left: max(left, other.left),
            top: max(top, other.top),
            right: min(right, other.right),
            bottom: min(bottom, other.bottom)
        )
    }
}

public enum PopupPlacement {
    public static func fit(anchor: PixelRect, work: PixelRect, desired: PixelSize, gap: Int) -> PixelRect {
        let width = min(max(desired.width, 1), max(work.width, 1))
        let height = min(max(desired.height, 1), max(work.height, 1))
        let maxX = max(work.left, work.right - width)
        let x = min(max(anchor.center.x - width / 2, work.left), maxX)
        let above = anchor.top - gap - work.top
        let below = work.bottom - anchor.bottom - gap
        let rawY: Int
        if height <= above || (height > below && above >= below) {
            rawY = anchor.top - height - gap
        } else {
            rawY = anchor.bottom + gap
        }
        let maxY = max(work.top, work.bottom - height)
        let y = min(max(rawY, work.top), maxY)
        return PixelRect(left: x, top: y, right: x + width, bottom: y + height)
    }

    public static func at(_ point: PixelPoint) -> PixelRect {
        PixelRect(left: point.x, top: point.y, right: point.x + 1, bottom: point.y + 1)
    }
}

public enum SelectionGesture: Equatable, Hashable, Sendable {
    case mouse
    case keyboard
}

public enum SelectionMode: Equatable, Hashable, Sendable {
    case none
    case lookup
    case writing
}

public struct Probe: Equatable, Hashable, Sendable {
    public let generation: Int64
    public let source: Int
    public let gesture: SelectionGesture
    public let start: PixelPoint
    public let end: PixelPoint
    public let deadline: Int64
    public let clickCount: Int
    public let mode: SelectionMode

    public init(
        generation: Int64,
        source: Int,
        gesture: SelectionGesture,
        start: PixelPoint,
        end: PixelPoint,
        deadline: Int64,
        clickCount: Int = 0,
        mode: SelectionMode = .lookup
    ) {
        self.generation = generation
        self.source = source
        self.gesture = gesture
        self.start = start
        self.end = end
        self.deadline = deadline
        self.clickCount = clickCount
        self.mode = mode
    }
}

public struct SelectionSnapshot: Equatable, Sendable {
    public let text: String
    public let bounds: [PixelRect]
    public let fallback: PixelPoint?

    public init(text: String, bounds: [PixelRect], fallback: PixelPoint?) {
        self.text = text
        self.bounds = bounds
        self.fallback = fallback
    }
}

public enum KeyAction: Equatable, Sendable {
    case modifier
    case selection
    case dismiss
}

public enum SelectionModifiers {
    /// macOS Option-only activation: Control never triggers (avoids macOS Control+Click right-click conflict).
    public static func activeMacMode(option: Bool, control: Bool, command: Bool, optionMode: SelectionMode = .writing) -> SelectionMode {
        guard option, !control, !command else { return .none }
        return optionMode
    }

    /// Classifies macOS virtual keyCodes (Carbon kVK_*).
    public static func classifyMacKey(keyCode: UInt16, shift: Bool, control: Bool, option: Bool, command: Bool) -> KeyAction {
        // Modifier keys: Shift(56,60), Control(59,62), Option(58,61), Command(55,54), CapsLock(57), Fn(63)
        switch keyCode {
        case 54, 55, 56, 57, 58, 59, 60, 61, 62, 63:
            return .modifier
        default:
            return .dismiss
        }
    }
}

public final class SelectionCycle {
    private struct MousePress {
        let window: Int
        let position: PixelPoint
        let shift: Bool
        let when: Int64
    }

    private struct ClickSequence {
        let window: Int
        let origin: PixelPoint
        var lastWhen: Int64
        var count: Int
    }

    private let doubleClickMs: Int64
    private let doubleClickRadius: PixelSize
    private let dragRadius: PixelSize

    public private(set) var generation: Int64 = 0
    private var due: Int64 = 0
    private var pending: Probe?
    private var inFlight: Probe?
    private var press: MousePress?
    private var clickSequence: ClickSequence?
    private var foreground: Int = 0
    private var mode: SelectionMode

    public private(set) var visible: Bool = false
    public var needsPolling: Bool { visible || pending != nil || inFlight != nil }

    public init(doubleClickMs: Int64 = 500, doubleClickRadius: PixelSize = PixelSize(width: 4, height: 4),
                dragRadius: PixelSize = PixelSize(width: 4, height: 4), mode: SelectionMode = .lookup) {
        self.doubleClickMs = doubleClickMs
        self.doubleClickRadius = doubleClickRadius
        self.dragRadius = dragRadius
        self.mode = mode
    }

    public func setMode(_ newMode: SelectionMode) {
        if mode == newMode { return }
        if mode != .none { dismiss() }
        mode = newMode
    }

    public func setForeground(_ newForeground: Int) {
        if newForeground == foreground { return }
        foreground = newForeground
        invalidate()
        if press?.window != newForeground { press = nil }
        clickSequence = nil
    }

    public func leftDown(source: Int, position: PixelPoint, shift: Bool, now: Int64) {
        if mode != .none {
            invalidate()
            if clickSequence?.window != source { clickSequence = nil }
        }
        press = source == 0 ? nil : MousePress(window: source, position: position, shift: shift, when: now)
    }

    public func leftUp(position: PixelPoint, now: Int64) {
        let down = press
        press = nil
        guard mode != .none, let down, down.window == foreground else { return }

        let dragged = !near(down.position, position, radius: dragRadius)
        if dragged || down.shift {
            clickSequence = nil
            schedule(gesture: .mouse, start: down.position, end: position, now: now, delay: 32)
            return
        }

        if var seq = clickSequence,
           down.when - seq.lastWhen <= doubleClickMs,
           near(seq.origin, down.position, radius: doubleClickRadius) {
            seq.lastWhen = down.when
            seq.count += 1
            clickSequence = seq
            schedule(gesture: .mouse, start: down.position, end: position, now: now, delay: 32, clickCount: seq.count)
        } else {
            clickSequence = ClickSequence(window: down.window, origin: down.position, lastWhen: down.when, count: 1)
        }
    }

    public func keyDown(action: KeyAction, now: Int64) {
        guard mode != .none else { return }
        switch action {
        case .selection where mode == .lookup:
            clickSequence = nil
            press = nil
            schedule(gesture: .keyboard, start: PixelPoint(x: 0, y: 0), end: PixelPoint(x: 0, y: 0), now: now, delay: 52)
        case .dismiss:
            dismiss()
        default:
            break
        }
    }

    public func triggerHold(source: Int, position: PixelPoint, now: Int64) {
        guard mode != .none, source != 0, source == foreground else { return }
        clickSequence = nil
        press = nil
        schedule(gesture: .mouse, start: position, end: position, now: now, delay: 0)
    }

    public func dismiss() {
        clickSequence = nil
        press = nil
        invalidate()
    }

    public func advance(now: Int64) -> Probe? {
        if let running = inFlight, now >= running.deadline {
            inFlight = nil
        }
        guard let p = pending, now >= due else { return nil }
        pending = nil
        if now >= p.deadline { return nil }
        inFlight = p
        return p
    }

    public func complete(probe: Probe, usable: Bool, now: Int64) -> Bool {
        guard inFlight == probe, probe.generation == generation, probe.source == foreground else { return false }
        inFlight = nil
        guard usable, now < probe.deadline else { return false }
        visible = true
        return true
    }

    public func canEnrich(probe: Probe) -> Bool {
        visible && probe.mode == mode && probe.generation == generation && probe.source == foreground
    }

    private func schedule(gesture: SelectionGesture, start: PixelPoint, end: PixelPoint, now: Int64, delay: Int64, clickCount: Int = 0) {
        invalidate()
        guard foreground != 0 else { return }
        due = now + delay
        pending = Probe(
            generation: generation,
            source: foreground,
            gesture: gesture,
            start: start,
            end: end,
            deadline: now + 450,
            clickCount: clickCount,
            mode: mode
        )
    }

    private func invalidate() {
        generation += 1
        pending = nil
        inFlight = nil
        visible = false
    }

    private func near(_ a: PixelPoint, _ b: PixelPoint, radius: PixelSize) -> Bool {
        abs(a.x - b.x) <= radius.width && abs(a.y - b.y) <= radius.height
    }
}
