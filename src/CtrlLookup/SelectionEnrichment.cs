using System;
using System.Collections.Generic;
using System.Threading;
using CtrlLookup.Core;
using CtrlLookup.Dictionary;

namespace CtrlLookup;

internal sealed record EnrichmentResult(string Text, IReadOnlyList<PolishEdit>? Edits = null,
    SpellingResult? Spelling = null, bool PolishUnchanged = false);

/// <summary>Best-effort lookup and writing assistance, with at most one queued selection.</summary>
internal sealed class SelectionEnrichment : IDisposable
{
    private readonly object _gate = new();
    private readonly OfflineDictionaries _dictionaries = new(OfflineDictionary.DefaultPath, OfflineDictionary.ChinesePath);
    private readonly LlmClient? _client;
    private readonly DiagnosticLog _diagnostics;
    private readonly LookupHistory _history = new(LookupHistory.DefaultPath);
    private readonly Action<Probe, EnrichmentResult> _completed;
    private (Probe Probe, string Text)? _pending;
    private Probe? _current;
    private CancellationTokenSource? _call;
    private bool _stopped;

    public SelectionEnrichment(Action<Probe, EnrichmentResult> completed, DiagnosticLog diagnostics)
    {
        _completed = completed;
        _diagnostics = diagnostics;
        _client = LlmClient.TryCreate(diagnostics);
        new Thread(Loop) { IsBackground = true, Name = "CtrlLookup.Enrichment" }.Start();
    }

    public void Submit(Probe probe, string text)
    {
        lock (_gate)
        {
            if (_stopped) return;
            _current = probe;
            _pending = (probe, text);
            _call?.Cancel();
            Monitor.Pulse(_gate);
        }
    }

    public void Clear()
    {
        lock (_gate)
        {
            _pending = null;
            _current = null;
            _call?.Cancel();
        }
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _stopped = true;
            _pending = null;
            _current = null;
            _call?.Cancel();
            Monitor.Pulse(_gate);
        }
    }

    private void Loop()
    {
        try
        {
            while (true)
            {
                (Probe Probe, string Text) job;
                CancellationTokenSource? call;
                lock (_gate)
                {
                    while (!_stopped && _pending is null) Monitor.Wait(_gate);
                    if (_stopped) return;
                    job = _pending!.Value;
                    _pending = null;
                    // Register cancellation before releasing the lock, so Clear can cancel a just-dequeued job.
                    call = _call = _client is null ? null : new CancellationTokenSource();
                }

                try
                {
                    var result = Enrich(job.Probe.Mode, job.Text, call?.Token ?? CancellationToken.None);
                    if (result is null) continue;
                    lock (_gate)
                    {
                        if (_stopped || _current != job.Probe || call?.IsCancellationRequested == true)
                        {
                            _diagnostics.Write("未显示结果：原浮窗已收起或选区已变化。");
                            continue;
                        }
                    }
                    // The UI also checks the current generation, activation mode and visibility at delivery time.
                    _completed(job.Probe, result);
                }
                catch (Exception)
                {
                    // A failed lookup or request must not stop the worker. Exception text may contain sensitive data.
                    _diagnostics.Write("处理选区时发生意外错误，浮窗保留原文。");
                }
                finally
                {
                    lock (_gate) _call = null;
                    call?.Dispose();
                }
            }
        }
        finally { _client?.Dispose(); }
    }

    private EnrichmentResult? Enrich(SelectionMode mode, string text, CancellationToken cancellation)
    {
        if (cancellation.IsCancellationRequested) return null;
        if (mode == SelectionMode.Writing)
        {
            if (WritingQuery.FromSelection(text) is not { } request)
            {
                _diagnostics.Write("写作助手：选区不符合处理条件，未发送 LLM 请求。");
                return null;
            }
            _diagnostics.Write(_client is null ? "写作助手：未启用 LLM。" : "写作助手：尝试在线处理。");
            var reply = _client?.Assist(request, cancellation);
            if (request.Task == WritingTask.Spelling)
                return new(reply ?? string.Empty, Spelling: SpellingResult.FromReply(request.Text, reply, _client is not null));
            if (reply is null) return null;
            if (request.Text.ReplaceLineEndings("\n") == reply.ReplaceLineEndings("\n"))
                return new(reply, PolishUnchanged: true);
            return new(reply, PolishDiff.FindEdits(request.Text, reply));
        }

        if (mode != SelectionMode.Lookup) return null;
        if (DictionaryQuery.FromSelection(text) is not { } query)
        {
            _diagnostics.Write("查词：选区不符合处理条件，未发送 LLM 请求。");
            return null;
        }
        var gloss = DictionaryTranslation.Lookup(_dictionaries, _client, query, cancellation, _diagnostics);
        _history.Record(query, gloss);
        return gloss is null ? null : new(gloss);
    }
}
