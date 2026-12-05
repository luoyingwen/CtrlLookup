namespace CtrlLookup.Core;

public enum SpellingState { Checking, Suggestions, Correct, Unavailable, NotConfigured }

public sealed record SpellingSuggestion(string Word, IReadOnlyList<SpellingEdit> Edits);

public sealed record SpellingResult(string Original, SpellingState State, IReadOnlyList<SpellingSuggestion> Suggestions)
{
    public const string CorrectMessage = "Spelling looks correct.";

    public static SpellingResult Checking(string selection) => new(EnglishHeadword.TrimSelection(selection), SpellingState.Checking, []);

    /// <summary>Accepts word candidates only; model prose must never be displayed as a correction.</summary>
    public static SpellingResult FromReply(string selection, string? reply, bool configured = true)
    {
        var original = EnglishHeadword.TrimSelection(selection);
        if (!configured) return new(original, SpellingState.NotConfigured, []);
        if (string.IsNullOrWhiteSpace(reply)) return new(original, SpellingState.Unavailable, []);
        if (reply.Trim().TrimEnd('.').Equals(CorrectMessage.TrimEnd('.'), StringComparison.OrdinalIgnoreCase))
            return new(original, SpellingState.Correct, []);

        var suggestions = new List<SpellingSuggestion>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var normalizedOriginal = EnglishHeadword.Normalize(original);
        var repeatsOriginal = false;
        foreach (var line in reply.Split('\n'))
        {
            var word = EnglishHeadword.TrimSelection(line);
            if (EnglishHeadword.Normalize(word) is not { } normalized || !seen.Add(normalized)) continue;
            if (normalized == normalizedOriginal) { repeatsOriginal = true; continue; }
            suggestions.Add(new(word, SpellingDiff.FindEdits(original, word)));
            if (suggestions.Count == 5) break;
        }
        return new(original, suggestions.Count > 0 ? SpellingState.Suggestions
            : repeatsOriginal ? SpellingState.Correct : SpellingState.Unavailable, suggestions);
    }
}
