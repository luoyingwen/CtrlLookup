import Foundation
import CtrlLookupCore
import CtrlLookupDictionary

final class SelectionEnrichment {
    private let dictionaries: OfflineDictionaries
    private let client: LlmClient?
    private let diagnostics: DiagnosticLog
    private let history: LookupHistory
    private let completed: @MainActor (Probe, EnrichmentResult) -> Void

    private var currentProbe: Probe?
    private var activeTask: Task<Void, Never>?

    init(
        diagnostics: DiagnosticLog,
        dictionaries: OfflineDictionaries = OfflineDictionaries(),
        history: LookupHistory = LookupHistory(),
        completed: @escaping @MainActor (Probe, EnrichmentResult) -> Void
    ) {
        self.diagnostics = diagnostics
        self.dictionaries = dictionaries
        self.history = history
        self.client = LlmClient.tryCreate(diagnostics: diagnostics)
        self.completed = completed
    }

    @MainActor
    func submit(probe: Probe, text: String) {
        activeTask?.cancel()
        currentProbe = probe
        let dicts = dictionaries
        let llm = client
        let log = diagnostics
        let hist = history
        let onComplete = completed

        activeTask = Task.detached(priority: .userInitiated) {
            let result = await Self.enrich(
                mode: probe.mode,
                text: text,
                dictionaries: dicts,
                client: llm,
                diagnostics: log,
                history: hist
            )
            guard !Task.isCancelled, let result else { return }
            await MainActor.run { [weak self] in
                guard let self, self.currentProbe == probe else {
                    log.write("未显示结果：原浮窗已收起或选区已变化。")
                    return
                }
                onComplete(probe, result)
            }
        }
    }

    @MainActor
    func clear() {
        currentProbe = nil
        activeTask?.cancel()
        activeTask = nil
    }

    private static func enrich(
        mode: SelectionMode,
        text: String,
        dictionaries: OfflineDictionaries,
        client: LlmClient?,
        diagnostics: DiagnosticLog,
        history: LookupHistory
    ) async -> EnrichmentResult? {
        if Task.isCancelled { return nil }

        if mode == .writing {
            guard let request = WritingQuery.fromSelection(text) else {
                diagnostics.write("写作助手：选区不符合处理条件，未发送 LLM 请求。")
                return nil
            }
            diagnostics.write(client == nil ? "写作助手：未启用 LLM。" : "写作助手：尝试在线处理。")
            guard let reply = await client?.assist(request) else { return nil }
            let edits = request.task == .polish ? PolishDiff.findEdits(original: request.text, revised: reply) : nil
            return EnrichmentResult(text: reply, edits: edits)
        }

        guard mode == .lookup else { return nil }
        guard let query = DictionaryQuery.fromSelection(text) else {
            diagnostics.write("查词：选区不符合处理条件，未发送 LLM 请求。")
            return nil
        }
        let gloss = await DictionaryTranslation.lookup(
            dictionaries: dictionaries,
            client: client,
            query: query,
            diagnostics: diagnostics
        )
        history.record(query: query, gloss: gloss)
        return gloss.map { EnrichmentResult(text: $0) }
    }
}
