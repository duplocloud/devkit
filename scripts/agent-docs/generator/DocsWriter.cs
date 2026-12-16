using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace AgentDocs;

/// <summary>Joins the calls in the code with guide.md and calls.json, and writes the docs of the current version.</summary>
internal sealed partial class DocsWriter(string extensionDir, string workDir)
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

    private static readonly JsonSerializerOptions WriteOptions = new(JsonSerializerOptions.Default)
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public void Write(IReadOnlyList<Call> calls)
    {
        var manifest = ReadJson<JsonObject>("manifest.json");
        var id = ManifestName(manifest, "id");
        var version = ManifestName(manifest, "version");

        var guide = ReadFile(GuideFile);
        var docs = new JsonObject
        {
            ["formatVersion"] = 1,
            ["id"] = id,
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

        var file = $"{VersionsDir}/{version}.json";
        // On a disk that ignores case, saving would overwrite the other version's file and keep its name.
        if (File.Exists(Path.Combine(extensionDir, file)) && !WrittenVersions().Contains(version))
            throw new DocsException($"manifest.json: version '{version}' differs only in case from a file that is already there: "
                + $"{VersionsDir}/{WrittenVersions().First(v => v.Equals(version, StringComparison.OrdinalIgnoreCase))}.json");
        Save(file, text);
        Directory.CreateDirectory(workDir);
        var versions = WrittenVersions().ToList();
        File.WriteAllText(Path.Combine(workDir, "versions.txt"), string.Concat(versions.Select(v => v + "\n")));
        File.WriteAllText(Path.Combine(workDir, "AgentDocsController.g.cs"), ControllerWriter.Write(id, version, versions));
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
        var lines = HtmlComment().Replace(guide, "").Split('\n').Select(line => line.Trim())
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

    [GeneratedRegex(@"<!--.*?(-->|\z)", RegexOptions.Singleline)]
    private static partial Regex HtmlComment();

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
            var matches = calls.Where(c => name.Equals(NameOf(c), StringComparison.OrdinalIgnoreCase)).ToList();
            if (matches.Count == 0)
            {
                unknown.Add(name);
                continue;
            }
            var call = matches[0];
            var actions = string.Join(", ", matches.Select(c => c.Action));
            if (matches.Count > 1) errors.Add($"{CallsFile}: {name}: more than one method answers it: {actions}");
            else if (call.Input.Problem != null) errors.Add($"{CallsFile}: {name}: {call.Input.Problem}");
            else if (!seen.Add(call)) errors.Add($"{CallsFile}: {name} is listed twice");
            else described.Add(Describe(call, note, errors));
        }

        if (unknown.Count > 0)
        {
            var known = calls.OrderBy(c => c.Path, StringComparer.Ordinal).ThenBy(c => c.Method, StringComparer.Ordinal)
                .Select(NameOf).Distinct().Select(name => $"\n  {name}");
            errors.Add($"{CallsFile}: not in the code: {string.Join(", ", unknown)}. The code has:{string.Concat(known)}");
        }
        return errors.Count == 0 ? described : throw new DocsException([.. errors]);
    }

    private static string NameOf(Call call) => $"{call.Method} {call.Path}";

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
        var parameters = DescribeParameters(call, note.Query ?? [], errors);
        if (parameters.Count > 0) docs["parameters"] = parameters;
        if (DescribeBody(call, note.Body ?? [], errors) is { } body) docs["body"] = body;
        if (note.Returns != null) docs["returns"] = note.Returns;
        return docs;
    }

    private static JsonArray DescribeParameters(Call call, Dictionary<string, string?> query, List<string> errors)
    {
        var added = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var (name, text) in query)
        {
            var error = string.IsNullOrWhiteSpace(text) ? "has no text"
                : call.Input.Parameters.Any(p => p.In == "path" && p.Name.Equals(name, StringComparison.OrdinalIgnoreCase)) ? "is part of the path"
                : added.TryAdd(name, text) ? null : "is there twice; upper and lower case are the same";
            if (error != null) errors.Add($"{CallsFile}: {NameOf(call)}: query '{name}' {error}");
        }

        var parameters = new JsonArray();
        foreach (var parameter in call.Input.Parameters)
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
    private static JsonNode? DescribeBody(Call call, Dictionary<string, string?> notes, List<string> errors)
    {
        var body = call.Input.Body?.DeepClone();
        foreach (var (field, text) in notes)
        {
            if (AddNote(body, field, text) is { } error) errors.Add($"{CallsFile}: {NameOf(call)}: {error}");
        }
        return body;
    }

    /// <summary>Adds a note at a path such as spec.status, through objects and lists. Returns what is wrong, or null.</summary>
    private static string? AddNote(JsonNode? body, string path, string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return $"body '{path}' has no text";
        var steps = path.Split('.');
        var node = WithoutLists(body);
        for (var i = 0; i < steps.Length; i++)
        {
            JsonNode? next = null;
            if (node is JsonObject fields && fields.TryGetPropertyValue(steps[i], out next)) node = WithoutLists(next);
            else if (node is JsonValue && IsObject(node)) return $"body '{path}': {NotShown(string.Join('.', steps[..i]), i)}";
            else return $"the body has no field '{path}'";
        }
        if (IsObject(node)) return $"body '{path}' is an object; write the note on its fields or in the description";
        node!.ReplaceWith($"{node}: {text}");
        return null;
    }

    // Both look the same in the shape: an object below the last level, and a dictionary or free JSON.
    private static string NotShown(string parent, int level) => level < Shape.MaxLevels
        ? $"'{parent}' is a dictionary or free JSON and has no fixed fields"
        : $"'{parent}' is a dictionary or free JSON and has no fixed fields, or its fields are below the three levels that the docs show";

    private static JsonNode? WithoutLists(JsonNode? node)
    {
        while (node is JsonArray list) node = list[0];
        return node;
    }

    private static bool IsObject(JsonNode? node) => node is JsonObject || node?.ToString() == "object";

    /// <summary>A text that is safe in a file name, a route and C# code.</summary>
    private static string ManifestName(JsonObject manifest, string key)
    {
        var text = ManifestText(manifest, key);
        return Versions.IsValid(text) ? text : throw new DocsException(
            $"manifest.json: {key} '{text}' must start with a letter or digit and may only hold letters, digits, '.', '_' and '-'");
    }

    private static string ManifestText(JsonObject manifest, string key) =>
        manifest[key] is JsonValue value && value.TryGetValue(out string? text) && text.Length > 0
            ? text
            : throw new DocsException($"manifest.json: '{key}' is missing");

    private T ReadJson<T>(string file)
    {
        try
        {
            var text = ReadFile(file);
            using var document = JsonDocument.Parse(text);
            // The serializer would keep only the last one.
            if (RepeatedKey(document.RootElement, "") is { } key) throw new DocsException($"{file}: {key} is there twice");
            return JsonSerializer.Deserialize<T>(text, ReadOptions) ?? throw new DocsException($"{file} is empty");
        }
        catch (JsonException e)
        {
            throw new DocsException($"{file}: {e.Message}");
        }
    }

    /// <summary>The place of the first key that an object holds twice, such as calls[1].body.status, or null.</summary>
    private static string? RepeatedKey(JsonElement element, string place)
    {
        if (element.ValueKind == JsonValueKind.Array)
            return element.EnumerateArray().Select((item, index) => RepeatedKey(item, $"{place}[{index}]")).FirstOrDefault(key => key != null);
        if (element.ValueKind != JsonValueKind.Object) return null;

        var seen = new HashSet<string>();
        foreach (var property in element.EnumerateObject())
        {
            var key = place.Length == 0 ? property.Name : $"{place}.{property.Name}";
            if (!seen.Add(property.Name)) return key;
            if (RepeatedKey(property.Value, key) is { } inner) return inner;
        }
        return null;
    }

    private string ReadFile(string file)
    {
        var path = Path.Combine(extensionDir, file);
        return File.Exists(path) ? File.ReadAllText(path) : throw new DocsException($"{file} is missing");
    }

    private static void Warn(string message) => Console.WriteLine($"WARNING: {message}");

    private sealed record CallNotes(List<CallNote?>? Calls);

    private sealed record CallNote(
        string? Method, string? Path, string? Description, Dictionary<string, string?>? Query, Dictionary<string, string?>? Body,
        string? Returns, bool? ChangesData);
}
