using System.Reflection;

namespace AgentDocs;

/// <summary>A type in the query, a header, the path or a form, by the rules of ASP.NET model binding.</summary>
internal sealed class BindingShape : Shape
{
    public static readonly BindingShape Instance = new();

    /// <summary>The name that an attribute such as [FromQuery(Name)] or [ModelBinder(Name)] gives, or null.</summary>
    public static string? GivenName(IEnumerable<CustomAttributeData> attributes) =>
        attributes.Where(a => a.AttributeType.Implements("Microsoft.AspNetCore.Mvc.ModelBinding.IModelNameProvider"))
            .Select(a => a.Named("Name")).FirstOrDefault(name => name != null);

    protected override string? Value(Type type, MemberInfo? member) =>
        type.IsEnum ? string.Join(" | ", EnumFields(type).Select(field => field.Name))
        : CommonValue(type) ?? (ReadsText(type) ? "string" : null);

    private static bool ReadsText(Type type) =>
        type.Chain().Any(t => t.Find("System.ComponentModel.TypeConverterAttribute") != null)
        || type.GetMethods(BindingFlags.Public | BindingFlags.Static).Any(method =>
            method.Name == "TryParse" && method.ReturnType.FullName == "System.Boolean"
            && method.GetParameters() is [var text, .., { IsOut: true } result] parameters && text.ParameterType.FullName == "System.String"
            && result.ParameterType.GetElementType() == type
            && (parameters.Length == 2 || (parameters.Length == 3 && parameters[1].ParameterType.FullName == "System.IFormatProvider")));

    public IEnumerable<(string Name, PropertyInfo Property)> Properties(Type type) =>
        type.GetProperties(BindingFlags.Public | BindingFlags.Instance)
            .Where(p => p.GetSetMethod() != null && p.GetIndexParameters().Length == 0)
            .DistinctBy(p => p.Name)
            .Select(p => (GivenName(p.GetCustomAttributesData()) ?? CamelCase(p.Name), p));

    protected override IEnumerable<(string Name, Type Type, MemberInfo Member)> Fields(Type type) =>
        Properties(type).Select(field => (field.Name, field.Property.PropertyType, (MemberInfo)field.Property));
}
