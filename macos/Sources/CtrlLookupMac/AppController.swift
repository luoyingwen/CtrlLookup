import AppKit
import ApplicationServices
import CtrlLookupCore
import CtrlLookupDictionary

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let diagnostics = DiagnosticLog()
    private let panel = PreviewPanel()
    private lazy var cycle = SelectionCycle(
        doubleClickMs: Int64(NSEvent.doubleClickInterval * 1000),
        doubleClickRadius: PixelSize(width: 5, height: 5),
        dragRadius: PixelSize(width: 4, height: 4),
        mode: .none
    )
    private var enrichment: SelectionEnrichment?
    private var statusItem: NSStatusItem?
    private var pauseMenuItem: NSMenuItem?
    private var modeWritingItem: NSMenuItem?
    private var modeLookupItem: NSMenuItem?
    private var axStatusItem: NSMenuItem?
    private var dictStatusItem: NSMenuItem?
    private var llmStatusItem: NSMenuItem?
    private var diagnosticWindow: DiagnosticWindowController?

    private var eventMonitors: [Any] = []
    private var pollTimer: Timer?
    private var workspaceObserver: NSObjectProtocol?
    private var paused = false
    private var optionMode: SelectionMode = .writing
    private var lastMode: SelectionMode = .none

    // Supports macOS-friendly "select text first, then press & hold Option" as well as holding Option while selecting.
    private var holdProbeDueMs: Int64?
    private var holdProbeMode: SelectionMode = .none
    private var holdProbeSource: Int = 0
    private var lastKnownTrusted: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        diagnostics.write("CtrlLookup (macOS) 已启动（仅启用 Option 键触发）。")
        reloadEnrichment()

        setupMenuBar()
        installMonitors()

        lastKnownTrusted = SelectionReader.isAccessibilityTrusted(prompt: false)
        updateStatusIcon()

        if !lastKnownTrusted {
            diagnostics.write("辅助功能权限未授予：已通过系统入口申请「辅助功能」权限。")
            // Trigger macOS's native system Accessibility permission dialog after the run loop starts,
            // without blocking applicationDidFinishLaunching with a competing modal NSAlert.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self else { return }
                let trusted = SelectionReader.isAccessibilityTrusted(prompt: true)
                self.lastKnownTrusted = trusted
                self.updateStatusIcon()
            }
        }

        checkMissingDictionaries()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopMonitors()
        enrichment?.clear()
        panel.clear()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let trusted = SelectionReader.isAccessibilityTrusted(prompt: true)
        lastKnownTrusted = trusted
        updateStatusIcon()
        return false
    }

    private func reloadEnrichment() {
        enrichment?.clear()
        enrichment = SelectionEnrichment(diagnostics: diagnostics) { [weak self] probe, result in
            guard let self, self.cycle.canEnrich(probe: probe) else {
                self?.diagnostics.write("未显示结果：原浮窗已收起或选区已变化。")
                return
            }
            self.panel.showResult(result, mode: probe.mode)
        }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "CL"
        item.button?.toolTip = "CtrlLookup - 选中文字后按住 Option 键触发"

        let menu = NSMenu()
        menu.delegate = self

        let tipItem = NSMenuItem(title: "用法：选中文字后按住 Option 键（松开即收起）", action: nil, keyEquivalent: "")
        tipItem.isEnabled = false
        menu.addItem(tipItem)

        let writingItem = NSMenuItem(title: "Option 功能：英语矫正与润色", action: #selector(selectWritingMode), keyEquivalent: "")
        writingItem.target = self
        menu.addItem(writingItem)
        modeWritingItem = writingItem

        let lookupItem = NSMenuItem(title: "Option 功能：查词与翻译", action: #selector(selectLookupMode), keyEquivalent: "")
        lookupItem.target = self
        menu.addItem(lookupItem)
        modeLookupItem = lookupItem

        menu.addItem(.separator())

        let axStatus = NSMenuItem(title: "辅助功能权限：检查中…", action: #selector(requestAccessibility), keyEquivalent: "")
        axStatus.target = self
        menu.addItem(axStatus)
        axStatusItem = axStatus

        let dictStatus = NSMenuItem(title: "离线词典：检查中…", action: #selector(openDictionarySetup), keyEquivalent: "")
        dictStatus.target = self
        menu.addItem(dictStatus)
        dictStatusItem = dictStatus

        let llmStatus = NSMenuItem(title: "LLM 配置：检查中…", action: #selector(openOrCreateLlmConfig), keyEquivalent: "")
        llmStatus.target = self
        menu.addItem(llmStatus)
        llmStatusItem = llmStatus

        menu.addItem(.separator())

        let pause = NSMenuItem(title: "暂停监听", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        pauseMenuItem = pause

        let reloadItem = NSMenuItem(title: "重新载入 LLM 配置", action: #selector(reloadLlmConfig), keyEquivalent: "")
        reloadItem.target = self
        menu.addItem(reloadItem)

        let diagItem = NSMenuItem(title: "诊断日志…", action: #selector(openDiagnostics), keyEquivalent: "")
        diagItem.target = self
        menu.addItem(diagItem)

        let configItem = NSMenuItem(title: "打开配置目录", action: #selector(openConfigDirectory), keyEquivalent: "")
        configItem.target = self
        menu.addItem(configItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 CtrlLookup", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
        refreshMenuStatus()
    }

    func menuWillOpen(_ menu: NSMenu) {
        refreshMenuStatus()
    }

    private func refreshMenuStatus() {
        modeWritingItem?.state = (optionMode == .writing) ? .on : .off
        modeLookupItem?.state = (optionMode == .lookup) ? .on : .off

        let trusted = SelectionReader.isAccessibilityTrusted(prompt: false)
        lastKnownTrusted = trusted
        axStatusItem?.title = trusted ? "辅助功能权限：已授权 ✓" : "辅助功能权限：未授权（点击前往设置）"

        let hasEn = FileManager.default.fileExists(atPath: OfflineDictionary.defaultPath)
        let hasZh = FileManager.default.fileExists(atPath: OfflineDictionary.chinesePath)
        if hasEn && hasZh {
            dictStatusItem?.title = "离线词典：英汉 + 汉英已安装 ✓"
        } else if hasEn || hasZh {
            dictStatusItem?.title = "离线词典：部分已安装（点击查看安装方法）"
        } else {
            dictStatusItem?.title = "离线词典：未安装（点击查看安装方法）"
        }

        let env = ProcessInfo.processInfo.environment
        let hasEnv = !(env["CTRLLOOKUP_LLM_ENDPOINT"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && !(env["CTRLLOOKUP_LLM_MODEL"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasFile = FileManager.default.fileExists(atPath: LlmClient.settingsPath)
        if hasEnv {
            llmStatusItem?.title = "LLM 配置：已通过环境变量启用 ✓"
        } else if hasFile {
            llmStatusItem?.title = "LLM 配置：已找到 llm.json（点击编辑）"
        } else {
            llmStatusItem?.title = "LLM 配置：未配置（点击生成 llm.json）"
        }

        updateStatusIcon()
    }

    private func updateStatusIcon() {
        if paused {
            statusItem?.button?.title = "CL⏸"
        } else if !lastKnownTrusted {
            statusItem?.button?.title = "CL⚠"
        } else {
            statusItem?.button?.title = "CL"
        }
    }

    private func installMonitors() {
        guard !paused else { return }

        let mask: NSEvent.EventTypeMask = [
            .flagsChanged,
            .leftMouseDown,
            .leftMouseUp,
            .rightMouseDown,
            .otherMouseDown,
            .scrollWheel,
            .keyDown
        ]

        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleEvent(event)
            }
        }) {
            eventMonitors.append(monitor)
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncForeground()
            }
        }

        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        syncForeground()
    }

    private func stopMonitors() {
        for m in eventMonitors { NSEvent.removeMonitor(m) }
        eventMonitors.removeAll()
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func nowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000)
    }

    private func currentMouseAXPoint() -> PixelPoint {
        let loc = CGEvent(source: nil)?.location ?? .zero
        return PixelPoint(x: Int(loc.x), y: Int(loc.y))
    }

    private func syncForeground() {
        let pid = SelectionReader.currentForegroundPID()
        let wasVisible = cycle.visible
        cycle.setForeground(pid)
        if holdProbeSource != pid {
            cancelHoldProbe()
        }
        if wasVisible && !cycle.visible {
            dismissCard()
        }
    }

    private func syncModifiers(option: Bool, control: Bool, command: Bool) {
        // macOS: Option-only trigger. Control never activates CtrlLookup.
        let newMode = SelectionModifiers.activeMacMode(
            option: option,
            control: control,
            command: command,
            optionMode: optionMode
        )

        let wasVisible = cycle.visible
        let prevMode = lastMode
        lastMode = newMode
        cycle.setMode(newMode)

        if newMode == .none {
            cancelHoldProbe()
        } else if prevMode == .none {
            let leftMouseDown = (NSEvent.pressedMouseButtons & 1) != 0
            if !leftMouseDown {
                holdProbeMode = newMode
                holdProbeSource = SelectionReader.currentForegroundPID()
                holdProbeDueMs = nowMs() + 140
            }
        } else if prevMode != newMode {
            cancelHoldProbe()
        }

        if wasVisible && !cycle.visible {
            dismissCard()
        }
    }

    private func syncModifiersFromFlags(_ flags: NSEvent.ModifierFlags) {
        syncModifiers(
            option: flags.contains(.option),
            control: flags.contains(.control),
            command: flags.contains(.command)
        )
    }

    private func pollHardwareModifiers() {
        let cgFlags = CGEventSource.flagsState(.combinedSessionState)
        syncModifiers(
            option: cgFlags.contains(.maskAlternate),
            control: cgFlags.contains(.maskControl),
            command: cgFlags.contains(.maskCommand)
        )
    }

    private func cancelHoldProbe() {
        holdProbeDueMs = nil
        holdProbeMode = .none
        holdProbeSource = 0
    }

    private func handleEvent(_ event: NSEvent) {
        guard !paused else { return }
        syncForeground()
        syncModifiersFromFlags(event.modifierFlags)
        let now = nowMs()

        switch event.type {
        case .flagsChanged:
            break
        case .leftMouseDown:
            cancelHoldProbe()
            let pid = SelectionReader.currentForegroundPID()
            let shift = event.modifierFlags.contains(.shift)
            cycle.leftDown(source: pid, position: currentMouseAXPoint(), shift: shift, now: now)
            if !cycle.visible { dismissCard() }
        case .leftMouseUp:
            cancelHoldProbe()
            cycle.leftUp(position: currentMouseAXPoint(), now: now)
        case .rightMouseDown, .otherMouseDown, .scrollWheel:
            cancelHoldProbe()
            cycle.dismiss()
            dismissCard()
        case .keyDown:
            cancelHoldProbe()
            let flags = event.modifierFlags
            let action = SelectionModifiers.classifyMacKey(
                keyCode: event.keyCode,
                shift: flags.contains(.shift),
                control: flags.contains(.control),
                option: flags.contains(.option),
                command: flags.contains(.command)
            )
            cycle.keyDown(action: action, now: now)
            if action == .dismiss { dismissCard() }
        default:
            break
        }
    }

    private func tick() {
        guard !paused else { return }

        let now = nowMs()
        if !lastKnownTrusted && (now / 1000) != ((now - 25) / 1000) {
            let trustedNow = SelectionReader.isAccessibilityTrusted(prompt: false)
            if trustedNow {
                lastKnownTrusted = true
                updateStatusIcon()
                // Re-install global event monitors now that Accessibility is granted so key/mouse events flow.
                stopMonitors()
                installMonitors()
                diagnostics.write("辅助功能权限已授予，已重新挂载全局监听。")
                return
            }
        }

        // Always poll hardware modifier state via CGEventSource so Option hold works even if NSEvent drops flagsChanged.
        syncForeground()
        pollHardwareModifiers()

        if let due = holdProbeDueMs, now >= due {
            let mode = holdProbeMode
            let source = holdProbeSource
            cancelHoldProbe()
            if mode != .none && mode == lastMode && source != 0 && source == SelectionReader.currentForegroundPID() {
                diagnostics.write("检测到 Option 按住：尝试读取前台应用选区。")
                cycle.triggerHold(source: source, position: currentMouseAXPoint(), now: now)
            }
        }

        guard let probe = cycle.advance(now: nowMs()) else { return }

        guard let snapshot = SelectionReader.read(probe: probe, diagnostics: diagnostics) else {
            _ = cycle.complete(probe: probe, usable: false, now: nowMs())
            return
        }

        let shown = panel.present(snapshot: snapshot, probe: probe)
        if cycle.complete(probe: probe, usable: shown, now: nowMs()) {
            diagnostics.write("已读取选区并显示浮窗。")
            enrichment?.submit(probe: probe, text: snapshot.text)
        } else {
            panel.clear()
        }
    }

    private func dismissCard() {
        enrichment?.clear()
        panel.clear()
    }

    private func checkMissingDictionaries() {
        let hasEn = FileManager.default.fileExists(atPath: OfflineDictionary.defaultPath)
        let hasZh = FileManager.default.fileExists(atPath: OfflineDictionary.chinesePath)
        if !hasEn || !hasZh {
            let missing = [!hasEn ? "英汉(ECDICT)" : nil, !hasZh ? "汉英(CC-CEDICT)" : nil].compactMap { $0 }.joined(separator: "、")
            diagnostics.write("离线词库提示：尚未安装 \(missing)，可运行 setup-dictionary-mac.sh 安装。")
        }
    }

    @objc private func selectWritingMode() {
        optionMode = .writing
        diagnostics.write("已切换 Option 键功能为：英语矫正与润色。")
        refreshMenuStatus()
    }

    @objc private func selectLookupMode() {
        optionMode = .lookup
        diagnostics.write("已切换 Option 键功能为：查词与翻译。")
        refreshMenuStatus()
    }

    @objc private func togglePause() {
        paused.toggle()
        if paused {
            stopMonitors()
            cancelHoldProbe()
            cycle.dismiss()
            dismissCard()
            pauseMenuItem?.title = "恢复监听"
            diagnostics.write("已暂停划词监听。")
        } else {
            installMonitors()
            pauseMenuItem?.title = "暂停监听"
            diagnostics.write("已恢复划词监听。")
        }
        updateStatusIcon()
    }

    @objc private func requestAccessibility() {
        let trusted = SelectionReader.isAccessibilityTrusted(prompt: true)
        lastKnownTrusted = trusted
        updateStatusIcon()
        if !trusted {
            SelectionReader.openAccessibilitySettings()
        } else {
            let alert = NSAlert()
            alert.messageText = "已授予辅助功能权限"
            alert.informativeText = "CtrlLookup 已获得辅助功能权限。请先选中一段文字，再按住 Option 键测试。"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func openDictionarySetup() {
        let alert = NSAlert()
        alert.messageText = "安装离线词典"
        alert.informativeText = "在项目根目录运行 ./setup-dictionary-mac.sh 即可下载并安装英汉 (ECDICT) 与汉英 (CC-CEDICT) 离线词库，安装完成后无需重启 CtrlLookup。\n\n词库目录：\(AppPaths.dictionaryDirectory.path)"
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func openOrCreateLlmConfig() {
        let url = URL(fileURLWithPath: LlmClient.settingsPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            let template = """
            {
              "endpoint": "https://api.openai.com/v1/chat/completions",
              "model": "gpt-4o-mini",
              "apiKey": ""
            }
            """
            try? template.write(to: url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(url)
    }

    @objc private func reloadLlmConfig() {
        reloadEnrichment()
        refreshMenuStatus()
    }

    @objc private func openDiagnostics() {
        if diagnosticWindow == nil {
            diagnosticWindow = DiagnosticWindowController(diagnostics: diagnostics)
        }
        diagnosticWindow?.refresh()
        diagnosticWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openConfigDirectory() {
        try? FileManager.default.createDirectory(at: AppPaths.configDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(AppPaths.configDirectory)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
