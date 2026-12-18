using System.Reflection;

namespace AgentDocs;

/// <summary>Reads attributes as data: typeof() and GetCustomAttribute need types that are loaded to run.</summary>
internal static class AttributeData
{
    public static bool Is(this CustomAttributeData attribute, string fullName) => attribute.AttributeType.FullName == fullName;

    public static IEnumerable<CustomAttributeData> FindAll(this MemberInfo member, string fullName) =>
        member.GetCustomAttributesData().Where(a => a.Is(fullName));

    public static CustomAttributeData? Find(this MemberInfo member, string fullName) => member.FindAll(fullName).FirstOrDefault();

    public static string? FirstArgument(this CustomAttributeData attribute) =>
        attribute.ConstructorArguments.Count > 0 ? attribute.ConstructorArguments[0].Value as string : null;

    public static string? Named(this CustomAttributeData attribute, string name) =>
        attribute.NamedArguments.FirstOrDefault(a => a.MemberName == name).TypedValue.Value as string;
}

internal static class TypeData
{
    /// <summary>The type, then each class it derives from.</summary>
    public static IEnumerable<Type> Chain(this Type type)
    {
        for (Type? t = type; t != null; t = t.BaseType) yield return t;
    }

    public static bool Implements(this Type type, string fullName) => type.GetInterfaces().Any(i => i.FullName == fullName);

    public static bool IsNullable(this Type type) => type.IsGenericType && type.GetGenericTypeDefinition().FullName == "System.Nullable`1";

    public static Type WithoutNullable(this Type type) => type.IsNullable() ? type.GetGenericArguments()[0] : type;

    public static bool IsFormFile(this Type type) => type.FullName == "Microsoft.AspNetCore.Http.IFormFile";

    public static bool IsFile(this Type type) => type.IsFormFile() || (type.ItemType() is { } item && item.IsFormFile());

    public static bool IsFreeJson(this Type type) =>
        type.Namespace is "System.Text.Json.Nodes" or "Newtonsoft.Json.Linq"
        || type.FullName is "System.Text.Json.JsonElement" or "System.Text.Json.JsonDocument"
            or "MongoDB.Bson.BsonDocument" or "MongoDB.Bson.BsonValue";

    public static bool IsDictionary(this Type type) =>
        type.Interfaces().Any(i => i.FullName == "System.Collections.IDictionary"
            || (i.IsGenericType && i.GetGenericTypeDefinition().FullName is
                "System.Collections.Generic.IDictionary`2" or "System.Collections.Generic.IReadOnlyDictionary`2"));

    public static bool IsEnumerable(this Type type) => type.Interfaces().Any(i => i.FullName == "System.Collections.IEnumerable");

    /// <summary>The type of the items when this is a list, else null.</summary>
    public static Type? ItemType(this Type type) =>
        type.Interfaces().FirstOrDefault(i => i.IsGenericType && i.GetGenericTypeDefinition().FullName == "System.Collections.Generic.IEnumerable`1")
            ?.GetGenericArguments()[0];

    private static IEnumerable<Type> Interfaces(this Type type) => type.IsInterface ? type.GetInterfaces().Prepend(type) : type.GetInterfaces();
}
