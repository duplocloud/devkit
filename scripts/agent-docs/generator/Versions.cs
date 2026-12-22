using System.Text.RegularExpressions;

namespace AgentDocs;

internal static partial class Versions
{
    /// <summary>Orders by the semver rules. Other text is ordered too, so the result never depends on the disk.</summary>
    public static readonly IComparer<string> Order = Comparer<string>.Create(Compare);

    public static bool IsValid(string version) => Pattern().IsMatch(version);

    // \z and not $, which also accepts a line break at the end.
    [GeneratedRegex(@"^[A-Za-z0-9][A-Za-z0-9._-]*\z")]
    private static partial Regex Pattern();

    private static int Compare(string a, string b)
    {
        var (coreA, preA) = Split(a);
        var (coreB, preB) = Split(b);
        var result = CompareParts(coreA, coreB);
        // A release is newer than its own pre-releases.
        if (result == 0) result = (preA == null).CompareTo(preB == null);
        if (result == 0 && preA != null) result = CompareParts(preA, preB!);
        return result != 0 ? result : string.CompareOrdinal(a, b);
    }

    private static (string Core, string? PreRelease) Split(string version)
    {
        var dash = version.IndexOf('-');
        return dash < 0 ? (version, null) : (version[..dash], version[(dash + 1)..]);
    }

    private static int CompareParts(string a, string b)
    {
        var (partsA, partsB) = (a.Split('.'), b.Split('.'));
        foreach (var (partA, partB) in partsA.Zip(partsB))
        {
            var (numberA, numberB) = (partA.All(char.IsAsciiDigit), partB.All(char.IsAsciiDigit));
            // Digits are compared by length first, so a long number cannot overflow. A number is older than a word.
            var result = numberA && numberB
                ? CompareNumbers(partA.TrimStart('0'), partB.TrimStart('0'))
                : numberA != numberB ? (numberA ? -1 : 1) : string.CompareOrdinal(partA, partB);
            if (result != 0) return result;
        }
        return partsA.Length.CompareTo(partsB.Length);
    }

    private static int CompareNumbers(string a, string b) =>
        a.Length != b.Length ? a.Length.CompareTo(b.Length) : string.CompareOrdinal(a, b);
}
