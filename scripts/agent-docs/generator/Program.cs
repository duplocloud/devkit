using AgentDocs;

// Usage: dotnet agent-docs.dll <inputs.txt> <extension-dir> <work-dir>
// inputs.txt: one absolute path per line, the compiled extension first and then its references.
if (args.Length != 3)
{
    Console.Error.WriteLine("ERROR: usage: agent-docs <inputs.txt> <extension-dir> <work-dir>");
    return 1;
}

try
{
    var inputs = File.ReadLines(args[0]).Where(line => line.Length > 0).ToArray();
    if (inputs.Length == 0) throw new DocsException($"{args[0]} is empty");
    new DocsWriter(args[1], args[2]).Write(CallReader.Read(inputs));
    return 0;
}
catch (DocsException e)
{
    foreach (var error in e.Errors) Console.Error.WriteLine($"ERROR: {error}");
}
catch (Exception e)
{
    var kind = e is IOException or UnauthorizedAccessException ? "" : $"unexpected {e.GetType().Name}: ";
    Console.Error.WriteLine($"ERROR: {kind}{e.Message.ReplaceLineEndings(" ")}");
}
return 1;

namespace AgentDocs
{
    /// <summary>A problem the author can fix. Each error is printed on its own.</summary>
    internal sealed class DocsException(params string[] errors) : Exception(string.Join("\n", errors))
    {
        public string[] Errors { get; } = errors;
    }
}
