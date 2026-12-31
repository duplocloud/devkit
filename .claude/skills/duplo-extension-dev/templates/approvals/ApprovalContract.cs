// Copy-in contract for extension approvals shown by the Slack bot. Copy this file into your backend as-is;
// see reference/24-approvals.md. The DuploCloud platform has no package for it.
using System;
using System.Collections.Generic;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace DuploCloud.ExtensionApprovals;

public static class ApprovalStates
{
    public const string Pending = "pending";
    public const string Closed = "closed";
}

public static class ButtonTypes
{
    public const string Approve = "approve";
    public const string Reject = "reject";
    public const string Other = "other";
}

public static class CommentRules
{
    public const string None = "none";
    public const string Optional = "optional";
    public const string Required = "required";
}

/// <summary>Path suffixes under a resource base (<c>.../environment/{restSegment}</c>).</summary>
public static class ApprovalPaths
{
    public const string List = "approvals";
    public static string One(string id) => $"approvals/{Uri.EscapeDataString(id)}";
    public static string Decision(string id) => $"{One(id)}/decision";
}

public class ApprovalRequest
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("title")] public string Title { get; set; } = "";
    [JsonPropertyName("link")] public ApprovalLink? Link { get; set; }
    [JsonPropertyName("fields")] public List<ApprovalField> Fields { get; set; } = new();
    [JsonPropertyName("requestedBy")] public string RequestedBy { get; set; } = "";
    [JsonPropertyName("requestedAt")] public DateTimeOffset RequestedAt { get; set; }
    [JsonPropertyName("approvers")] public List<string> Approvers { get; set; } = new();
    [JsonPropertyName("state")] public string State { get; set; } = ApprovalStates.Pending;
    [JsonPropertyName("buttons")] public List<ApprovalButton>? Buttons { get; set; }
    [JsonPropertyName("notes")] public List<ApprovalNote> Notes { get; set; } = new();
    [JsonPropertyName("result")] public ApprovalResult? Result { get; set; }
}

public class ApprovalLink
{
    [JsonPropertyName("url")] public string Url { get; set; } = "";
    [JsonPropertyName("title"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Title { get; set; }
}

public class ApprovalField
{
    [JsonPropertyName("label")] public string Label { get; set; } = "";
    [JsonPropertyName("from"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? From { get; set; }
    [JsonPropertyName("to"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? To { get; set; }
    [JsonPropertyName("value"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Value { get; set; }
}

public class ApprovalButton
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("label")] public string Label { get; set; } = "";
    [JsonPropertyName("type")] public string Type { get; set; } = ButtonTypes.Other;
    [JsonPropertyName("comment")] public string? Comment { get; set; }

    /// <summary>The buttons used when a request sends none. A fresh list each call.</summary>
    public static IReadOnlyList<ApprovalButton> Defaults => new[]
    {
        new ApprovalButton { Id = "approve", Label = "Approve", Type = ButtonTypes.Approve },
        new ApprovalButton { Id = "reject", Label = "Reject", Type = ButtonTypes.Reject },
    };
}

public class ApprovalNote
{
    [JsonPropertyName("id")] public string Id { get; set; } = "";
    [JsonPropertyName("by")] public string By { get; set; } = "";
    [JsonPropertyName("at")] public DateTimeOffset At { get; set; }
    [JsonPropertyName("text")] public string Text { get; set; } = "";
}

public class ApprovalResult
{
    [JsonPropertyName("label")] public string Label { get; set; } = "";
    [JsonPropertyName("type")] public string Type { get; set; } = ButtonTypes.Other;
    [JsonPropertyName("by"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? By { get; set; }
    [JsonPropertyName("text"), JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public string? Text { get; set; }
}

/// <summary>Body of <c>POST {base}/approvals/{id}/decision</c>.</summary>
public class ApprovalDecision
{
    [JsonPropertyName("buttonId")] public string ButtonId { get; set; } = "";
    [JsonPropertyName("comment")] public string? Comment { get; set; }
}

public static class ApprovalContract
{
    private static readonly Regex IdPattern = new("^[A-Za-z0-9_-]{1,64}\\z", RegexOptions.Compiled);
    private static readonly Regex ButtonIdPattern = new("^[a-z0-9_-]{1,40}\\z", RegexOptions.Compiled);

    private const int MaxFields = 10, MaxFieldText = 100, MaxButtons = 5, MaxButtonLabel = 30, MaxLinkTitle = 60;

    /// <summary>The buttons the bot will draw: the request's own, or the default pair when null or empty.</summary>
    public static IReadOnlyList<ApprovalButton> EffectiveButtons(ApprovalRequest r) =>
        r.Buttons is { Count: > 0 } ? r.Buttons : ApprovalButton.Defaults;

    /// <summary>One message per broken rule; empty means the bot will accept the request.</summary>
    public static IReadOnlyList<string> Validate(ApprovalRequest r)
    {
        var errors = new List<string>();
        if (r is null) return new[] { "request is null" };

        if (!IdPattern.IsMatch(r.Id ?? "")) errors.Add("id must be 1-64 characters of A-Z a-z 0-9 _ -");
        if (string.IsNullOrWhiteSpace(r.Title)) errors.Add("title is required");

        if (r.Link is not null)
        {
            if (string.IsNullOrEmpty(r.Link.Url) || !r.Link.Url.StartsWith('/'))
                errors.Add("link.url must start with /");
            if (r.Link.Title is { } lt && (lt.Length < 1 || lt.Length > MaxLinkTitle))
                errors.Add($"link.title must be 1-{MaxLinkTitle} characters when set");
        }

        var fields = r.Fields ?? new List<ApprovalField>();
        if (fields.Count > MaxFields) errors.Add($"fields: at most {MaxFields} allowed, got {fields.Count}");
        for (var i = 0; i < fields.Count; i++)
        {
            if (fields[i] is null) errors.Add($"fields[{i}] must not be null");
            else ValidateField(fields[i], i, errors);
        }

        if (r.State is not (ApprovalStates.Pending or ApprovalStates.Closed))
            errors.Add("state must be pending or closed");

        if (r.Buttons is { Count: > 0 })
        {
            if (r.Buttons.Count > MaxButtons) errors.Add($"buttons: at most {MaxButtons} allowed, got {r.Buttons.Count}");
            var seen = new HashSet<string>();
            for (var i = 0; i < r.Buttons.Count; i++)
            {
                var b = r.Buttons[i];
                if (b is null) { errors.Add($"buttons[{i}] must not be null"); continue; }
                ValidateButton(b, i, errors);
                if (b.Id is not null && !seen.Add(b.Id)) errors.Add($"buttons[{i}].id \"{b.Id}\" is used twice");
            }
        }

        var approvers = r.Approvers ?? new List<string>();
        for (var i = 0; i < approvers.Count; i++)
            if (approvers[i] is null) errors.Add($"approvers[{i}] must not be null");

        var notes = r.Notes ?? new List<ApprovalNote>();
        for (var i = 0; i < notes.Count; i++)
        {
            if (notes[i] is null) errors.Add($"notes[{i}] must not be null");
            else if (string.IsNullOrEmpty(notes[i].Id) || string.IsNullOrEmpty(notes[i].By))
                errors.Add($"notes[{i}] needs id and by");
        }

        if (r.State == ApprovalStates.Closed)
        {
            if (r.Result is null) errors.Add("result is required when state is closed");
            else ValidateResult(r.Result, errors);
        }
        return errors;
    }

    private static void ValidateField(ApprovalField f, int i, List<string> errors)
    {
        var p = $"fields[{i}]";
        if (string.IsNullOrEmpty(f.Label) || f.Label.Length > MaxFieldText)
            errors.Add($"{p}.label must be 1-{MaxFieldText} characters");
        var hasPair = f.From is not null || f.To is not null;
        if (f.Value is not null && hasPair) errors.Add($"{p} must have from + to or value, not both");
        else if (f.Value is null && (f.From is null || f.To is null)) errors.Add($"{p} needs from + to, or value");
        foreach (var (name, text) in new[] { ("from", f.From), ("to", f.To), ("value", f.Value) })
            if (text is { Length: > MaxFieldText }) errors.Add($"{p}.{name} is longer than {MaxFieldText} characters");
    }

    private static void ValidateButton(ApprovalButton b, int i, List<string> errors)
    {
        var p = $"buttons[{i}]";
        if (!ButtonIdPattern.IsMatch(b.Id ?? "")) errors.Add($"{p}.id must be 1-40 characters of a-z 0-9 _ -");
        if (string.IsNullOrEmpty(b.Label) || b.Label.Length > MaxButtonLabel)
            errors.Add($"{p}.label must be 1-{MaxButtonLabel} characters");
        if (b.Type is not (ButtonTypes.Approve or ButtonTypes.Reject or ButtonTypes.Other))
            errors.Add($"{p}.type must be approve, reject or other");
        if (b.Comment is not (null or CommentRules.None or CommentRules.Optional or CommentRules.Required))
            errors.Add($"{p}.comment must be none, optional, required or null");
    }

    private static void ValidateResult(ApprovalResult res, List<string> errors)
    {
        if (string.IsNullOrEmpty(res.Label)) errors.Add("result.label is required");
        if (res.Type is not (ButtonTypes.Approve or ButtonTypes.Reject or ButtonTypes.Other))
            errors.Add("result.type must be approve, reject or other");
    }
}
