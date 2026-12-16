using System.Reflection;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace AgentDocs;

/// <summary>Shows what a type looks like in JSON: type names for values, [x] for lists, and an object per class.</summary>
internal static class JsonShape
{
    /// <summary>Objects inside objects, and lists directly inside lists.</summary>
    public const int MaxLevels = 3;
    private const string Serialization = "System.Text.Json.Serialization.";

    public static JsonNode Of(Type type) => Of(type, 1);

    private static JsonNode Of(Type type, int level, int lists = 0)
    {
        type = WithoutNullable(type);
        if (Scalar(type) is { } name) return name;
        if (IsFormFile(type)) return "file";
        if (type.FullName == "System.Object" || IsJsonNode(type) || IsDictionary(type)) return "object";
        // A list can hold itself: class Menu : List<Menu>.
        if (ItemType(type) is { } item) return lists < MaxLevels ? new JsonArray(Of(item, level, lists + 1)) : "object";
        if (IsEnumerable(type)) return new JsonArray("object");
        if (level > MaxLevels) return "object";
        if (type.IsGenericType && type.GetGenericTypeDefinition().FullName == "System.Collections.Generic.KeyValuePair`2")
        {
            var pair = type.GetGenericArguments();
            return new JsonObject { ["key"] = Of(pair[0], level + 1), ["value"] = Of(pair[1], level + 1) };
        }

        var shape = new JsonObject();
        foreach (var property in WritableProperties(type).Where(p => !IsIgnored(p)))
        {
            var key = property.Find(Serialization + "JsonPropertyNameAttribute")?.FirstArgument() ?? CamelCase(property.Name);
            shape[key] = Of(property.PropertyType, level + 1);
        }
        return shape.Count > 0 ? shape : "object";
    }

    public static bool IsScalar(Type type) => Scalar(WithoutNullable(type)) != null;

    /// <summary>A scalar or a list of scalars.</summary>
    public static bool IsSimple(Type type) => IsScalar(type) || (!IsDictionary(type) && ItemType(type) is { } item && IsScalar(item));

    public static bool IsFile(Type type) => IsFormFile(type) || (ItemType(type) is { } item && IsFormFile(item));

    public static bool IsNullable(Type type) => type.IsGenericType && type.GetGenericTypeDefinition().FullName == "System.Nullable`1";

    public static bool IsDictionary(Type type) =>
        Interfaces(type).Any(i => i.FullName == "System.Collections.IDictionary"
            || (i.IsGenericType && i.GetGenericTypeDefinition().FullName is
                "System.Collections.Generic.IDictionary`2" or "System.Collections.Generic.IReadOnlyDictionary`2"));

    public static bool IsEnumerable(Type type) => Interfaces(type).Any(i => i.FullName == "System.Collections.IEnumerable");

    /// <summary>True when attributes on the type tell the serializer how to read it, even when it is an interface.</summary>
    public static bool HasJsonRules(Type type) => type.GetCustomAttributesData().Any(a => a.AttributeType.FullName is
        Serialization + "JsonPolymorphicAttribute" or Serialization + "JsonDerivedTypeAttribute" or Serialization + "JsonConverterAttribute");

    /// <summary>Own properties first, then inherited ones. One that hides another counts once.</summary>
    public static IEnumerable<PropertyInfo> WritableProperties(Type type) =>
        type.GetProperties(BindingFlags.Public | BindingFlags.Instance)
            .Where(p => p.GetSetMethod() != null && p.GetIndexParameters().Length == 0)
            .DistinctBy(p => p.Name);

    public static string CamelCase(string name) => JsonNamingPolicy.CamelCase.ConvertName(name);

    private static Type WithoutNullable(Type type) => IsNullable(type) ? type.GetGenericArguments()[0] : type;

    private static string? Scalar(Type type) => type.IsEnum
        ? string.Join(" | ", type.GetFields(BindingFlags.Public | BindingFlags.Static).Select(f => f.Name))
        : type.FullName switch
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

    private static bool IsFormFile(Type type) => type.FullName == "Microsoft.AspNetCore.Http.IFormFile";

    private static bool IsJsonNode(Type type) =>
        type.Namespace is "System.Text.Json.Nodes" or "Newtonsoft.Json.Linq"
        || type.FullName is "System.Text.Json.JsonElement" or "System.Text.Json.JsonDocument";

    /// <summary>The type of the items when this is a list, else null.</summary>
    public static Type? ItemType(Type type) =>
        Interfaces(type).FirstOrDefault(i => i.IsGenericType && i.GetGenericTypeDefinition().FullName == "System.Collections.Generic.IEnumerable`1")
            ?.GetGenericArguments()[0];

    private static IEnumerable<Type> Interfaces(Type type) => type.IsInterface ? type.GetInterfaces().Prepend(type) : type.GetInterfaces();

    // [JsonIgnore] with a condition such as WhenWritingNull only affects writing; 1 is JsonIgnoreCondition.Always.
    private static bool IsIgnored(PropertyInfo property) =>
        property.Find(Serialization + "JsonIgnoreAttribute") is { } attribute
        && attribute.NamedArguments.All(a => a.MemberName != "Condition" || a.TypedValue.Value is 1);
}
