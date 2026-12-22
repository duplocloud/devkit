using System.Reflection;
using System.Text.Json.Nodes;

namespace AgentDocs;

internal sealed record Parameter(string Name, string In, JsonNode Type, bool Required);

/// <summary>Problem says why the input cannot be described, or is null.</summary>
internal sealed record Input(IReadOnlyList<Parameter> Parameters, JsonNode? Body, string? Problem);

/// <summary>Finds where ASP.NET reads each parameter of a method from.</summary>
internal static class InputReader
{
    private const string Mvc = "Microsoft.AspNetCore.Mvc.";

    /// <param name="levels">The method, then each method it overrides.</param>
    /// <param name="pathNames">The names in the path.</param>
    public static Input Read(IReadOnlyList<MethodInfo> levels, IReadOnlyList<string> pathNames)
    {
        try
        {
            var (parameters, body) = ReadParameters(levels, pathNames);
            return new Input(parameters, body, null);
        }
        catch (DocsException e)
        {
            return new Input([], null, e.Message);
        }
    }

    private static (List<Parameter> Parameters, JsonNode? Body) ReadParameters(IReadOnlyList<MethodInfo> levels, IReadOnlyList<string> pathNames)
    {
        var pathTypes = new Dictionary<string, JsonNode>(StringComparer.OrdinalIgnoreCase);
        var others = new List<Parameter>();
        var form = new JsonObject();
        var bodies = new List<(string Name, Type Type, bool Marked, bool Bound)>();

        foreach (var parameter in levels[0].GetParameters())
        {
            var type = parameter.ParameterType;
            var attributes = Attributes(levels, parameter);
            var from = attributes.FirstOrDefault(a => a.AttributeType.FullName!.StartsWith(Mvc + "From", StringComparison.Ordinal));
            if (type.FullName == "System.Threading.CancellationToken" || IsService(type, from, attributes)) continue;

            var given = BindingShape.GivenName(attributes);
            var name = given ?? parameter.Name!;
            var hasBinder = HasBinder(attributes);
            switch (from?.AttributeType.Name ?? InferSource(type, parameter.Name!, pathNames))
            {
                case "FromRouteAttribute":
                    pathTypes[name] = BindingShape.Instance.Of(type);
                    break;
                case "FromHeaderAttribute":
                    others.Add(new Parameter(name, "header", BindingShape.Instance.Of(type), IsRequired(parameter, attributes)));
                    break;
                case "FromQueryAttribute" when BindingShape.Instance.IsSimple(type):
                    others.Add(new Parameter(name, "query", BindingShape.Instance.Of(type), IsRequired(parameter, attributes)));
                    break;
                case "FromQueryAttribute":
                    others.AddRange(QueryProperties(type, given == null ? "" : given + "."));
                    break;
                // A binder of its own reads one field, in practice as JSON.
                case "FromFormAttribute" when hasBinder:
                    form[name] = JsonShape.Instance.Of(type);
                    break;
                // Without a given name, ASP.NET reads the fields of an object from the form itself.
                case "FromFormAttribute" when given == null && BindingShape.Instance.Of(type) is JsonObject fields:
                    foreach (var (key, shape) in fields) form[key] = shape!.DeepClone();
                    break;
                case "FromFormAttribute":
                    form[name] = BindingShape.Instance.Of(type);
                    break;
                case "FromBodyAttribute":
                    bodies.Add((name, type, from != null, hasBinder));
                    break;
            }
        }

        var fromPath = pathNames.Select(name => new Parameter(name, "path", pathTypes.GetValueOrDefault(name) ?? "string", true));
        return ([.. fromPath, .. others], ReadBody(bodies, form));
    }

    private static JsonNode? ReadBody(List<(string Name, Type Type, bool Marked, bool Bound)> bodies, JsonObject form)
    {
        // ASP.NET takes an object without an attribute from the services when it can, so [FromBody] wins.
        var marked = bodies.Any(b => b.Marked);
        if (marked) bodies.RemoveAll(b => !b.Marked);
        var names = bodies.Select(b => b.Name).Concat(marked ? form.Select(field => field.Key) : []).ToList();
        if (names.Count > 1)
            throw new DocsException($"the method reads more than one body: {string.Join(", ", names)}. Mark services with [FromServices]");

        if (form.Count == 0) return bodies.Count == 0 ? null : JsonShape.Instance.Of(bodies[0].Type);
        // Next to a form, ASP.NET refuses an object without an attribute or takes it from the services.
        if (bodies.FirstOrDefault(b => !b.Bound).Name is { } plain)
            throw new DocsException($"the method reads a form, and no attribute says where '{plain}' comes from. Mark it with [FromServices] or [FromForm]");
        foreach (var (name, type, _, _) in bodies) form[name] = JsonShape.Instance.Of(type);
        return form;
    }

    // Also from the overridden methods and the type. An attribute on the override hides the same one below it.
    private static List<CustomAttributeData> Attributes(IReadOnlyList<MethodInfo> levels, ParameterInfo parameter) =>
        levels.SelectMany(method => method.GetParameters()[parameter.Position].GetCustomAttributesData())
            .Concat(parameter.ParameterType.Chain().SelectMany(type => type.GetCustomAttributesData()))
            .DistinctBy(attribute => attribute.AttributeType).ToList();

    // An interface without an attribute is a service, unless it is a list or dictionary, or says how to fill it.
    private static bool IsService(Type type, CustomAttributeData? from, List<CustomAttributeData> attributes) =>
        attributes.Any(a => a.Is(Mvc + "FromServicesAttribute")
            || a.Is("Microsoft.Extensions.DependencyInjection.FromKeyedServicesAttribute"))
        || (from == null && type.IsInterface && !type.IsFile() && !type.IsEnumerable() && !JsonShape.HasJsonRules(type) && !HasBinder(attributes));

    // ASP.NET reads an object with a plain [ModelBinder] from the JSON body, as if the attribute were not there.
    private static bool HasBinder(List<CustomAttributeData> attributes) =>
        attributes.Any(a =>
            a.AttributeType.FullName!.StartsWith(Mvc + "ModelBinderAttribute`1", StringComparison.Ordinal)
            || (a.Is(Mvc + "ModelBinderAttribute")
                && a.ConstructorArguments.Concat(a.NamedArguments.Select(named => named.TypedValue)).Any(argument => argument.Value is Type)));

    // An array is never inferred as a query value, not even byte[], which is one text.
    private static string InferSource(Type type, string name, IReadOnlyList<string> pathNames) =>
        type.IsFile() ? "FromFormAttribute"
        : type.IsArray || !BindingShape.Instance.IsValue(type) ? "FromBodyAttribute"
        : pathNames.Contains(name, StringComparer.OrdinalIgnoreCase) ? "FromRouteAttribute"
        : "FromQueryAttribute";

    // A property's default value is not in the metadata, so only [Required] makes one required.
    // A list or dictionary has no fixed names to show; calls.json adds those.
    private static IEnumerable<Parameter> QueryProperties(Type type, string prefix) =>
        from field in type.ItemType() == null ? BindingShape.Instance.Properties(type) : []
        where !field.Property.PropertyType.IsDictionary()
        select new Parameter(prefix + field.Name, "query", BindingShape.Instance.Of(field.Property.PropertyType),
            HasRequired(field.Property.GetCustomAttributesData()));

    // As in ASP.NET: required when the code says it cannot be null. A missing list is an empty one.
    private static bool IsRequired(ParameterInfo parameter, IEnumerable<CustomAttributeData> attributes)
    {
        var type = parameter.ParameterType;
        if (HasRequired(attributes)) return true;
        if (parameter.IsOptional) return false;
        return type.IsValueType ? !type.IsNullable()
            : BindingShape.Instance.IsValue(type) && new NullabilityInfoContext().Create(parameter).ReadState == NullabilityState.NotNull;
    }

    private static bool HasRequired(IEnumerable<CustomAttributeData> attributes) =>
        attributes.Any(a => a.Is("System.ComponentModel.DataAnnotations.RequiredAttribute"));
}
