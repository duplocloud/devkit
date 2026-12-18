using System.Reflection;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace AgentDocs;

/// <summary>Shows what a type looks like to the caller: type names for values, [x] for lists, and an object per class.</summary>
internal abstract class Shape
{
    /// <summary>Objects inside objects, and lists directly inside lists.</summary>
    public const int MaxLevels = 3;

    public JsonNode Of(Type type) => Of(type, null, 1);

    /// <summary>The text for a type that is one value, else null. The member is the one that holds it, if any.</summary>
    protected abstract string? Value(Type type, MemberInfo? member);

    protected abstract IEnumerable<(string Name, Type Type, MemberInfo Member)> Fields(Type type);

    /// <summary>A value or a list of values.</summary>
    public bool IsSimple(Type type) => IsValue(type) || (!type.IsDictionary() && type.ItemType() is { } item && IsValue(item));

    public bool IsValue(Type type) => Value(type.WithoutNullable(), null) != null;

    private JsonNode Of(Type type, MemberInfo? member, int level, int lists = 0)
    {
        type = type.WithoutNullable();
        if (Value(type, member) is { } name) return name;
        if (type.IsFormFile()) return "file";
        if (type.FullName == "System.Object" || type.IsFreeJson() || type.IsDictionary()) return "object";
        // A list can hold itself: class Menu : List<Menu>.
        if (type.ItemType() is { } item) return lists < MaxLevels ? new JsonArray(Of(item, null, level, lists + 1)) : "object";
        if (type.IsEnumerable()) return new JsonArray("object");
        if (level > MaxLevels) return "object";
        if (type.IsGenericType && type.GetGenericTypeDefinition().FullName == "System.Collections.Generic.KeyValuePair`2")
        {
            var pair = type.GetGenericArguments();
            return new JsonObject { ["key"] = Of(pair[0], null, level + 1), ["value"] = Of(pair[1], null, level + 1) };
        }

        var shape = new JsonObject();
        foreach (var field in Fields(type)) shape[field.Name] = Of(field.Type, field.Member, level + 1);
        return shape.Count > 0 ? shape : "object";
    }

    protected static string CamelCase(string name) => JsonNamingPolicy.CamelCase.ConvertName(name);

    protected static IEnumerable<FieldInfo> EnumFields(Type type) => type.GetFields(BindingFlags.Public | BindingFlags.Static);

    protected static string? CommonValue(Type type) => type.FullName switch
    {
        "System.String" or "System.Char" or "System.Guid" or "System.Uri" or "System.TimeSpan" or "System.DateOnly"
            or "System.TimeOnly" or "System.Byte[]" => "string",
        "System.Byte" or "System.SByte" or "System.Int16" or "System.UInt16" or "System.Int32" or "System.UInt32"
            or "System.Int64" or "System.UInt64" => "integer",
        "System.Single" or "System.Double" or "System.Decimal" => "number",
        "System.Boolean" => "boolean",
        "System.DateTime" or "System.DateTimeOffset" => "date-time",
        _ => null,
    };
}
