using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Documents;
using System.Windows.Interop;
using System.Windows.Media;
using CtrlLookup.Core;

namespace CtrlLookup;

public partial class PreviewWindow : Window
{
    private static readonly SolidColorBrush Paper = Brush(0xF9, 0xFD, 0xFD);
    private static readonly SolidColorBrush Ink = Brush(0x12, 0x32, 0x43);
    private static readonly SolidColorBrush Edge = Brush(0x6F, 0x94, 0x9C);
    private static readonly SolidColorBrush EditHighlight = Brush(0xFF, 0xEB, 0xAD);
    private readonly nint _hwnd;
    private CardPlacement? _placement;
    private string _originalText = string.Empty;

    public PreviewWindow()
    {
        InitializeComponent();
        _hwnd = new WindowInteropHelper(this).EnsureHandle();
        var styles = Native.GetWindowLongPtr(_hwnd, Native.ExStyle);
        Native.SetWindowLongPtr(_hwnd, Native.ExStyle, styles | Native.NoActivate | Native.ToolWindow | Native.Transparent);
    }

    internal bool Present(SelectionSnapshot snapshot, Probe probe)
    {
        var nearest = probe.Gesture == SelectionGesture.Mouse ? probe.End : snapshot.Fallback ?? snapshot.Bounds.FirstOrDefault().Center;
        var monitor = Native.MonitorArea(nearest);
        var lines = snapshot.Bounds.Select(rect => rect.Intersect(monitor)).Where(rect => !rect.IsEmpty).ToArray();
        if (lines.Length == 0 && snapshot.Bounds.Count > 0)
        {
            nearest = snapshot.Bounds[0].Center;
            monitor = Native.MonitorArea(nearest);
            lines = snapshot.Bounds.Select(rect => rect.Intersect(monitor)).Where(rect => !rect.IsEmpty).ToArray();
        }

        var work = Native.WorkArea(nearest);
        if (work.IsEmpty || (lines.Length == 0 && !snapshot.Fallback.HasValue)) return false;
        var anchor = lines.Length == 0 ? PopupPlacement.At(snapshot.Fallback!.Value) : MakeAnchor(lines, nearest);

        // Move the hidden HWND to the target monitor before measuring DIPs. Keep all placement in physical pixels.
        var topmost = new nint(-1);
        if (!Native.SetWindowPos(_hwnd, topmost, work.Left, work.Top, 1, 1, Native.SwpNoActivate)) return false;
        var dpi = Native.GetDpiForWindow(_hwnd);
        var scale = dpi == 0 ? 1 : dpi / 96.0;
        var highContrast = SystemParameters.HighContrast;
        Card.Background = highContrast ? SystemColors.WindowBrush : Paper;
        Card.BorderBrush = highContrast ? SystemColors.WindowTextBrush : Edge;
        Body.Foreground = highContrast ? SystemColors.WindowTextBrush : Ink;
        _originalText = snapshot.Text;
        if (probe.Mode == SelectionMode.Writing && WritingQuery.FromSelection(snapshot.Text) is { Task: WritingTask.Spelling })
            ShowSpelling(SpellingResult.Checking(snapshot.Text));
        else Body.Text = snapshot.Text;
        var card = new CardPlacement(work, anchor, scale);
        var placement = Measure(card);
        if (!Move(placement)) return false;
        Show();
        if (!Move(placement)) return false;
        _placement = card;
        return true;
    }

    internal void ShowResult(EnrichmentResult result, SelectionMode mode)
    {
        if (!IsVisible || _placement is not { } card) return;
        var original = _originalText;
        if (mode == SelectionMode.Writing && result.Spelling is { } spelling)
            ShowSpelling(spelling);
        else if (mode == SelectionMode.Writing)
        {
            if (result.PolishUnchanged)
            {
                Body.Inlines.Clear();
                Body.Inlines.Add(new Run("No changes suggested.") { FontSize = 12, FontWeight = FontWeights.SemiBold });
                Body.Inlines.Add(new LineBreak());
                Body.Inlines.Add(new Run(result.Text));
            }
            else if (result.Edits is { Count: > 0 } edits) ShowPolishedText(result.Text, edits);
            else Body.Text = result.Text;
        }
        else
        {
            Body.Inlines.Clear();
            Body.Inlines.Add(new Run(original) { FontWeight = FontWeights.SemiBold });
            Body.Inlines.Add(new LineBreak());
            Body.Inlines.Add(new Run(result.Text));
        }
        // Reuse the current monitor and anchor without hiding or re-showing the window.
        if (!Move(Measure(card))) Body.Text = original;
    }

    private void ShowSpelling(SpellingResult result)
    {
        Body.Inlines.Clear();
        if (result.State == SpellingState.Suggestions && result.Suggestions.Count > 0)
        {
            Body.Inlines.Add(new Run("Suggested spelling") { FontSize = 12 });
            Body.Inlines.Add(new LineBreak());
            var primary = result.Suggestions[0];
            AddSpellingWord(result.Original, primary.Edits, original: true, fontSize: 16);
            Body.Inlines.Add(new Run(" → ") { FontSize = 16 });
            AddSpellingWord(primary.Word, primary.Edits, original: false, fontSize: 16);
            if (result.Suggestions.Count > 1)
            {
                Body.Inlines.Add(new LineBreak());
                Body.Inlines.Add(new Run("Other suggestions") { FontSize = 12 });
                foreach (var suggestion in result.Suggestions.Skip(1))
                {
                    Body.Inlines.Add(new LineBreak());
                    AddSpellingWord(suggestion.Word, suggestion.Edits, original: false, fontSize: 14);
                }
            }
            return;
        }

        Body.Inlines.Add(new Run(result.Original) { FontWeight = FontWeights.SemiBold });
        Body.Inlines.Add(new LineBreak());
        Body.Inlines.Add(new Run(result.State switch
        {
            SpellingState.Checking => "Checking spelling…",
            SpellingState.Correct => SpellingResult.CorrectMessage,
            SpellingState.NotConfigured => "Configure an LLM to check spelling.",
            _ => "Couldn’t check spelling. Try again."
        }));
    }

    private void AddSpellingWord(string word, IReadOnlyList<SpellingEdit> edits, bool original, double fontSize)
    {
        var cursor = 0;
        foreach (var edit in edits)
        {
            var start = original ? edit.OriginalStart : edit.RevisedStart;
            var length = original ? edit.OriginalLength : edit.RevisedLength;
            if (cursor < start) Body.Inlines.Add(new Run(word[cursor..start]) { FontSize = fontSize });
            if (length > 0)
            {
                var changed = new Run(word.Substring(start, length)) { FontSize = fontSize };
                if (original)
                    changed.TextDecorations = edit.RevisedLength == 0 ? TextDecorations.Strikethrough : TextDecorations.Underline;
                else
                {
                    changed.FontWeight = FontWeights.SemiBold;
                    if (SystemParameters.HighContrast) changed.TextDecorations = TextDecorations.Underline;
                    else changed.Background = EditHighlight;
                }
                Body.Inlines.Add(changed);
            }
            cursor = start + length;
        }
        if (cursor < word.Length) Body.Inlines.Add(new Run(word[cursor..]) { FontSize = fontSize });
    }

    private void ShowPolishedText(string text, IReadOnlyList<PolishEdit> edits)
    {
        Body.Inlines.Clear();
        var cursor = 0;
        var highContrast = SystemParameters.HighContrast;
        foreach (var edit in edits)
        {
            if (cursor < edit.Start) Body.Inlines.Add(new Run(text[cursor..edit.Start]));
            if (edit.DeletedText is { } deleted)
            {
                var start = deleted.Length - deleted.AsSpan().TrimStart().Length;
                var end = deleted.AsSpan().TrimEnd().Length;
                if (start > 0) Body.Inlines.Add(new Run(deleted[..start]));
                Body.Inlines.Add(new Run(deleted[start..end]) { TextDecorations = TextDecorations.Strikethrough });
                if (end < deleted.Length) Body.Inlines.Add(new Run(deleted[end..]));
            }
            else
            {
                var addition = new Run(text.Substring(edit.Start, edit.Length)) { FontWeight = FontWeights.SemiBold };
                if (highContrast) addition.TextDecorations = TextDecorations.Underline;
                else addition.Background = EditHighlight;
                Body.Inlines.Add(addition);
            }
            cursor = edit.Start + edit.Length;
        }
        if (cursor < text.Length) Body.Inlines.Add(new Run(text[cursor..]));
    }

    private PixelRect Measure(CardPlacement card)
    {
        var (work, anchor, scale) = card;
        var maxWidthPx = Math.Min((int)Math.Floor(420 * scale), work.Width);
        var height = Math.Min(360, work.Height / scale);
        Body.MaxHeight = Math.Max(1, height - 20);
        Card.Measure(new Size(maxWidthPx / scale, height));
        // WPF can reflow an exact-fit line after pixel rounding during arrange (e.g. "week" at 200%).
        const int textWidthSlackPx = 2;
        var desired = new PixelSize(Math.Min(maxWidthPx, (int)Math.Ceiling(Card.DesiredSize.Width * scale) + textWidthSlackPx),
            (int)Math.Ceiling(Card.DesiredSize.Height * scale));
        return PopupPlacement.Fit(anchor, work, desired, (int)Math.Ceiling(6 * scale));
    }

    internal void Clear()
    {
        _placement = null;
        _originalText = string.Empty;
        if (IsVisible) Hide();
        Body.Inlines.Clear();
    }

    private bool Move(PixelRect rect) => Native.SetWindowPos(_hwnd, new nint(-1), rect.Left, rect.Top,
        rect.Width, rect.Height, Native.SwpNoActivate);

    private static PixelRect MakeAnchor(PixelRect[] lines, PixelPoint nearest)
    {
        var column = lines.OrderBy(r => Math.Abs((long)r.Center.Y - nearest.Y)).First();
        return new(column.Left, lines.Min(r => r.Top), column.Right, lines.Max(r => r.Bottom));
    }

    private readonly record struct CardPlacement(PixelRect Work, PixelRect Anchor, double Scale);

    private static SolidColorBrush Brush(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }
}
