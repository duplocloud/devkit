using System.Reflection;

namespace AgentDocs;

/// <summary>A type in a JSON body, by the rules of System.Text.Json.</summary>
internal sealed class JsonShape : Shape
{
    public static readonly JsonShape Instance = new();
    private const string Serialization = "System.Text.Json.Serialization.";
    private const BindingFlags Declared = BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Instance | BindingFlags.DeclaredOnly;

    /// <summary>True when attributes on the type tell the serializer how to read it, even when it is an interface.</summary>
    public static bool HasJsonRules(Type type) => type.GetCustomAttributesData().Any(a => a.AttributeType.FullName is
        Serialization + "JsonPolymorphicAttribute" or Serialization + "JsonDerivedTypeAttribute" or Serialization + "JsonConverterAttribute");

    protected override string? Value(Type type, MemberInfo? member)
    {
        if (!type.IsEnum) return CommonValue(type);
        return string.Join(" | ", (Converter(member) ?? Converter(type)) switch
        {
            null => EnumFields(type).Select(field => $"{field.GetRawConstantValue()} ({field.Name})"),
            { FullName: Serialization + "JsonStringEnumConverter" } or { Name: "JsonStringEnumConverter`1", Namespace: "System.Text.Json.Serialization" } =>
                EnumFields(type).Select(field => field.Find(Serialization + "JsonStringEnumMemberNameAttribute")?.FirstArgument() ?? field.Name),
            var own => throw new DocsException($"the code does not show which values {type.Name} takes, because {own.Name} reads them. "
                + "Use JsonStringEnumConverter, or leave this call out"),
        });
    }

    private static Type? Converter(MemberInfo? member) =>
        member?.Find(Serialization + "JsonConverterAttribute")?.ConstructorArguments.FirstOrDefault().Value as Type;

    /// <summary>Own fields first, then inherited ones. One that hides another counts once.</summary>
    protected override IEnumerable<(string Name, Type Type, MemberInfo Member)> Fields(Type type)
    {
        var filled = ConstructorParameters(type);
        return
            from member in type.Chain().SelectMany(Members).DistinctBy(member => member.Name)
            where !IsIgnored(member) && (member is not PropertyInfo property || IsWritable(property, filled))
            let name = member.Find(Serialization + "JsonPropertyNameAttribute")?.FirstArgument() ?? CamelCase(member.Name)
            select (name, member is PropertyInfo p ? p.PropertyType : ((FieldInfo)member).FieldType, member);
    }

    private static IEnumerable<MemberInfo> Members(Type level) =>
        level.GetProperties(Declared).Where(p => p.GetIndexParameters().Length == 0 && (p.GetAccessors().Length > 0 || IsIncluded(p)))
            .Concat<MemberInfo>(level.GetFields(Declared).Where(IsIncluded));

    private static bool IsWritable(PropertyInfo property, HashSet<string> filled) =>
        property.GetSetMethod() != null || (property.SetMethod != null && IsIncluded(property)) || filled.Contains(property.Name);

    /// <summary>The parameters of the constructor that the serializer calls; they fill the properties of the same name.</summary>
    private static HashSet<string> ConstructorParameters(Type type)
    {
        var all = type.GetConstructors(Declared);
        var open = all.Where(constructor => constructor.IsPublic).ToList();
        var used = all.FirstOrDefault(constructor => constructor.Find(Serialization + "JsonConstructorAttribute") != null)
            ?? (open.Count == 1 && !type.IsValueType ? open[0] : null);
        return new HashSet<string>(used?.GetParameters().Select(p => p.Name!) ?? [], StringComparer.OrdinalIgnoreCase);
    }

    private static bool IsIncluded(MemberInfo member) => member.Find(Serialization + "JsonIncludeAttribute") != null;

    // [JsonIgnore] with a condition such as WhenWritingNull only affects writing; 1 is JsonIgnoreCondition.Always.
    private static bool IsIgnored(MemberInfo member) =>
        member.Find(Serialization + "JsonIgnoreAttribute") is { } attribute
        && attribute.NamedArguments.All(a => a.MemberName != "Condition" || a.TypedValue.Value is 1);
}
