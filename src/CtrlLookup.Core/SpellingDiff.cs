namespace CtrlLookup.Core;

public readonly record struct SpellingEdit(int OriginalStart, int OriginalLength, int RevisedStart, int RevisedLength);

public static class SpellingDiff
{
    /// <summary>Aligns short English words, treating adjacent swapped letters as one correction.</summary>
    public static IReadOnlyList<SpellingEdit> FindEdits(string original, string revised)
    {
        if (original == revised || original.Length > 48 || revised.Length > 48) return [];
        var costs = new int[original.Length + 1, revised.Length + 1];
        for (var i = original.Length; i >= 0; i--)
        {
            for (var j = revised.Length; j >= 0; j--)
            {
                if (i == original.Length) costs[i, j] = revised.Length - j;
                else if (j == revised.Length) costs[i, j] = original.Length - i;
                else if (original[i] == revised[j]) costs[i, j] = costs[i + 1, j + 1];
                else
                {
                    costs[i, j] = 1 + Math.Min(costs[i + 1, j + 1], Math.Min(costs[i + 1, j], costs[i, j + 1]));
                    if (Swapped(i, j)) costs[i, j] = Math.Min(costs[i, j], 1 + costs[i + 2, j + 2]);
                }
            }
        }

        var edits = new List<SpellingEdit>();
        var before = 0;
        var after = 0;
        while (before < original.Length || after < revised.Length)
        {
            if (before < original.Length && after < revised.Length && original[before] == revised[after])
            {
                before++;
                after++;
                continue;
            }
            int removed, added;
            if (Swapped(before, after) && costs[before, after] == 1 + costs[before + 2, after + 2])
                (removed, added) = (2, 2);
            else if (before < original.Length && after < revised.Length && costs[before, after] == 1 + costs[before + 1, after + 1])
                (removed, added) = (1, 1);
            else if (before < original.Length && costs[before, after] == 1 + costs[before + 1, after])
                (removed, added) = (1, 0);
            else
                (removed, added) = (0, 1);

            if (edits.Count > 0 && edits[^1] is var previous
                && previous.OriginalStart + previous.OriginalLength == before
                && previous.RevisedStart + previous.RevisedLength == after)
                edits[^1] = previous with { OriginalLength = previous.OriginalLength + removed, RevisedLength = previous.RevisedLength + added };
            else
                edits.Add(new(before, removed, after, added));
            before += removed;
            after += added;
        }
        return edits;

        bool Swapped(int i, int j) => i + 1 < original.Length && j + 1 < revised.Length
            && original[i] == revised[j + 1] && original[i + 1] == revised[j];
    }
}
