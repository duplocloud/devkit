using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace AgentDocs;

/// <summary>Joins the calls in the code with guide.md and calls.json, and writes the docs of the current version.</summary>
internal sealed class DocsWriter(string extensionDir, string workDir)
{
    private const string GuideFile = "agent-docs/guide.md";
    private const string CallsFile = "agent-docs/calls.json";
    private const string VersionsDir = "agent-docs/versions";
    private const int MaxSummary = 300;
    private const int MaxDocs = 25_000; // The agent's shell output is cut at about 30,000.

    private static readonly JsonSerializerOptions ReadOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
    };

    private static readonly JsonSerializerOptions WriteOptions = new()
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public void Write(IReadOnlyList<Call> calls)
    {
        var manifest = ReadJson<JsonObject>("manifest.json");
        var version = ManifestText(manifest, "version");
        if (!Versions.IsValid(version))
            throw new DocsException($"manifest.json: version '{version}' may only hold letters, digits, '.', '_' and '-'");

        var guide = ReadFile(GuideFile);
        var docs = new JsonObject
        {
            ["formatVersion"] = 1,
            ["id"] = ManifestText(manifest, "id"),
            ["name"] = ManifestText(manifest, "name"),
            ["version"] = version,
            ["summary"] = Summary(guide),
            ["guide"] = guide,
            ["calls"] = DescribedCalls(calls),
        };
        // Line breaks inside values are escaped, so this changes only the layout, which follows the machine's line ending.
        var text = docs.ToJsonString(WriteOptions).Replace("\r\n", "\n") + "\n";
        if (text.Length > MaxDocs)
            Warn($"the docs have {text.Length} characters; over {MaxDocs} the agent may not see all of them. "
                + $"Shorten {GuideFile} or {CallsFile}");

        Save($"{VersionsDir}/{version}.json", text);
        Directory.CreateDirectory(workDir);
        File.WriteAllText(Path.Combine(workDir, "versions.txt"), string.Concat(WrittenVersions().Select(v => v + "\n")));
    }

    private void Save(string file, string text)
    {
        var path = Path.Combine(extensionDir, file);
        var old = File.Exists(path) ? File.ReadAllText(path) : null;
        if (old == text)
        {
            Console.WriteLine($"{file} is up to date");
            return;
        }
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, text);
        if (old == null) Console.WriteLine($"wrote {file}; commit it");
        else Warn($"{file} was out of date and is rewritten; commit it");
    }

    private IEnumerable<string> WrittenVersions() =>
        Directory.GetFiles(Path.Combine(extensionDir, VersionsDir), "*.json")
            .Select(file => Path.GetFileNameWithoutExtension(file))
            .Where(Versions.IsValid)
            .OrderByDescending(version => version, Versions.Order);

    private static string Summary(string guide)
    {
        var lines = guide.Split('\n').Select(line => line.Trim())
            .SkipWhile(line => line.Length == 0 || line.StartsWith('#'))
            .TakeWhile(line => line.Length > 0 && !line.StartsWith('#'));
        var summary = string.Join(' ', lines);
        if (summary.Length == 0)
            throw new DocsException($"{GuideFile}: write a paragraph after the title; it becomes the summary");
        if (summary.Length <= MaxSummary) return summary;

        Warn($"{GuideFile}: the summary has {summary.Length} characters and is cut at {MaxSummary}. Shorten the first paragraph");
        var end = MaxSummary - 1;
        if (char.IsHighSurrogate(summary[end - 1])) end--; // Never cut a character in half.
        return summary[..end] + "…";
    }

    private JsonArray DescribedCalls(IReadOnlyList<Call> calls)
    {
        var notes = ReadJson<CallNotes>(CallsFile).Calls ?? throw new DocsException($"{CallsFile}: 'calls' is missing");
        var errors = new List<string>();
        var unknown = new List<string>();
        var seen = new HashSet<Call>(ReferenceEqualityComparer.Instance);
        var described = new JsonArray();

        foreach (var (note, index) in notes.Select((note, index) => (note, index)))
        {
            var missing = MissingFields(note);
            if (missing.Length > 0)
            {
                errors.Add($"{CallsFile}: calls[{index}] needs {string.Join(", ", missing)}");
                continue;
            }
            var name = $"{note!.Method!.ToUpperInvariant()} {note.Path}";
            var call = calls.FirstOrDefault(c => name.Equals($"{c.Method} {c.Path}", StringComparison.OrdinalIgnoreCase));
            if (call == null) unknown.Add(name);
            else if (!seen.Add(call)) errors.Add($"{CallsFile}: {name} is listed twice");
            else described.Add(Describe(call, note, errors));
        }

        if (unknown.Count > 0)
        {
            var known = calls.OrderBy(c => c.Path, StringComparer.Ordinal).ThenBy(c => c.Method, StringComparer.Ordinal)
                .Select(c => $"\n  {c.Method} {c.Path}");
            errors.Add($"{CallsFile}: not in the code: {string.Join(", ", unknown)}. The code has:{string.Concat(known)}");
        }
        return errors.Count == 0 ? described : throw new DocsException([.. errors]);
    }

    private static string[] MissingFields(CallNote? note) =>
        new[] { ("method", note?.Method), ("path", note?.Path), ("description", note?.Description) }
            .Where(field => string.IsNullOrWhiteSpace(field.Item2)).Select(field => field.Item1).ToArray();

    private static JsonObject Describe(Call call, CallNote note, List<string> errors)
    {
        var docs = new JsonObject
        {
            ["method"] = call.Method,
            ["path"] = call.Path,
            ["description"] = note.Description,
            ["changesData"] = note.ChangesData ?? call.Method is not ("GET" or "HEAD"),
            ["adminOnly"] = call.AdminOnly,
        };
        var parameters = DescribeParameters(call, note.Query ?? []);
        if (parameters.Count > 0) docs["parameters"] = parameters;
        if (DescribeBody(call, note.Body ?? [], errors) is { } body) docs["body"] = body;
        if (note.Returns != null) docs["returns"] = note.Returns;
        return docs;
    }

    private static JsonArray DescribeParameters(Call call, Dictionary<string, string> query)
    {
        var added = new Dictionary<string, string>(query, StringComparer.OrdinalIgnoreCase);
        var parameters = new JsonArray();
        foreach (var parameter in call.Parameters)
        {
            string? description = null;
            if (parameter.In == "query") added.Remove(parameter.Name, out description);
            parameters.Add(ParameterDocs(parameter, description));
        }
        foreach (var (name, description) in added) parameters.Add(ParameterDocs(new Parameter(name, "query", "string", false), description));
        return parameters;
    }

    private static JsonNode ParameterDocs(Parameter parameter, string? description)
    {
        var docs = new JsonObject
        {
            ["name"] = parameter.Name,
            ["in"] = parameter.In,
            ["type"] = parameter.Type.DeepClone(),
            ["required"] = parameter.Required,
        };
        if (description != null) docs["description"] = description;
        return docs;
    }

    /// <summary>The body's shape, with each note after the type of its field.</summary>
    private static JsonNode? DescribeBody(Call call, Dictionary<string, string> notes, List<string> errors)
    {
        var body = call.Body?.DeepClone();
        foreach (var (field, text) in notes)
        {
            JsonNode? shape = null;
            (body as JsonObject)?.TryGetPropertyValue(field, out shape);
            switch (shape)
            {
                case JsonValue value:
                    body![field] = $"{value}: {text}";
                    break;
                case JsonArray items when items[0] is JsonValue value:
                    body![field] = new JsonArray($"{value}: {text}");
                    break;
                case null:
                    errors.Add($"{CallsFile}: {call.Method} {call.Path}: the body has no field '{field}'");
                    break;
                default:
                    errors.Add($"{CallsFile}: {call.Method} {call.Path}: '{field}' holds an object and cannot have a note; use the description");
                    break;
            }
        }
        return body;
    }

    private static string ManifestText(JsonObject manifest, string key) =>
        manifest[key] is JsonValue value && value.TryGetValue(out string? text) && text.Length > 0
            ? text
            : throw new DocsException($"manifest.json: '{key}' is missing");

    private T ReadJson<T>(string file)
    {
        try
        {
            return JsonSerializer.Deserialize<T>(ReadFile(file), ReadOptions) ?? throw new DocsException($"{file} is empty");
        }
        catch (JsonException e)
        {
            throw new DocsException($"{file}: {e.Message}");
        }
    }

    private string ReadFile(string file)
    {
        var path = Path.Combine(extensionDir, file);
        return File.Exists(path) ? File.ReadAllText(path) : throw new DocsException($"{file} is missing");
    }

    private static void Warn(string message) => Console.WriteLine($"WARNING: {message}");

    private sealed record CallNotes(List<CallNote?>? Calls);

    private sealed record CallNote(
        string? Method, string? Path, string? Description, Dictionary<string, string>? Query, Dictionary<string, string>? Body,
        string? Returns, bool? ChangesData);
}
