using System.Reflection;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace AgentDocs;

internal sealed record Parameter(string Name, string In, JsonNode Type, bool Required);

/// <summary>Action is the C# method. Problem says why the call cannot be described, or is null.</summary>
internal sealed record Call(
    string Method, string Path, string Action, bool AdminOnly, IReadOnlyList<Parameter> Parameters, JsonNode? Body, string? Problem);

/// <summary>Finds the API calls of a compiled extension. Reads it as data and never runs it.</summary>
internal static partial class CallReader
{
    private const string Mvc = "Microsoft.AspNetCore.Mvc.";
    private static readonly string[] Verbs = ["Get", "Head", "Post", "Put", "Patch", "Delete", "Options"];
    private static readonly string[] AdminRoles = ["Administrator", "AIStudioAdmin"];

    public static IReadOnlyList<Call> Read(string[] inputs)
    {
        using var context = new MetadataLoadContext(new PathAssemblyResolver(inputs.DistinctBy(Path.GetFileName)));
        return context.LoadFromAssemblyPath(inputs[0]).GetTypes().Where(IsServed).SelectMany(ReadController).ToList();
    }

    // The same rules as ASP.NET. IsPublic is false for a class inside another class.
    private static bool IsServed(Type type) =>
        type.IsClass && type.IsPublic && !type.IsAbstract && !type.ContainsGenericParameters
        && Chain(type).Any(t => t.FullName == Mvc + "ControllerBase")
        && Chain(type).All(t => t.Find(Mvc + "NonControllerAttribute") == null);

    private static IEnumerable<Call> ReadController(Type controller)
    {
        // ASP.NET uses the routes of the nearest class that has any.
        var prefixes = Chain(controller).Select(Routes).FirstOrDefault(routes => routes.Count > 0) ?? [""];
        var adminController = Chain(controller).Any(NeedsAdmin);

        foreach (var method in controller.GetMethods(BindingFlags.Public | BindingFlags.Instance))
        {
            var levels = WithOverridden(method).ToList();
            if (levels.Any(m => m.Find(Mvc + "NonActionAttribute") != null)) continue;
            if (levels.FirstOrDefault(m => Actions(m).Any()) is not { } source) continue;

            var adminMethod = levels.Any(NeedsAdmin);
            var action = $"{controller.Name}.{method.Name}({string.Join(", ", ParameterTypes(method).Select(type => type.Name))})";
            var seen = new HashSet<(string, string)>();
            foreach (var (verb, route) in Actions(source))
            foreach (var prefix in prefixes)
            {
                var path = FullPath(prefix, route, controller, method);
                if (!seen.Add((verb, path.ToLowerInvariant()))) continue;
                var (parameters, body, problem) = ReadInput(levels, path);
                var admin = adminController || adminMethod || path.Contains("/admin/", StringComparison.OrdinalIgnoreCase);
                yield return new Call(verb, path, action, admin, parameters, body, problem);
            }
        }
    }

    private static IEnumerable<Type> Chain(Type type)
    {
        for (Type? t = type; t != null; t = t.BaseType) yield return t;
    }

    /// <summary>The method, then each method it overrides. GetBaseDefinition does not work on types that are only read.</summary>
    private static IEnumerable<MethodInfo> WithOverridden(MethodInfo method)
    {
        yield return method;
        // By type and not by name: an override can rename its parameters.
        var types = ParameterTypes(method).ToList();
        foreach (var type in Chain(method.DeclaringType!).Skip(1))
        {
            if (!method.IsVirtual || method.Attributes.HasFlag(MethodAttributes.NewSlot)) yield break;
            var overridden = type.GetMethods(BindingFlags.Public | BindingFlags.Instance | BindingFlags.DeclaredOnly)
                .FirstOrDefault(m => m.Name == method.Name && ParameterTypes(m).SequenceEqual(types));
            if (overridden == null) continue;
            yield return method = overridden;
        }
    }

    private static IEnumerable<Type> ParameterTypes(MethodInfo method) => method.GetParameters().Select(p => p.ParameterType);

    private static List<string> Routes(MemberInfo member) =>
        member.FindAll(Mvc + "RouteAttribute").Select(a => a.FirstArgument() ?? "").ToList();

    /// <summary>The HTTP attributes on this method. One without a route takes it from [Route].</summary>
    private static IEnumerable<(string Verb, string Route)> Actions(MethodInfo method) =>
        from verb in Verbs
        from attribute in method.FindAll($"{Mvc}Http{verb}Attribute")
        from route in attribute.FirstArgument() is { } own ? [own] : Routes(method).DefaultIfEmpty("")
        select (verb.ToUpperInvariant(), route);

    private static bool NeedsAdmin(MemberInfo member) =>
        member.FindAll("Microsoft.AspNetCore.Authorization.AuthorizeAttribute").Any(attribute =>
            attribute.Named("Roles")?.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries) is { Length: > 0 } roles
            && roles.All(role => AdminRoles.Contains(role, StringComparer.OrdinalIgnoreCase)));

    private static string FullPath(string prefix, string route, Type controller, MethodInfo method)
    {
        var standsAlone = route.StartsWith('/') || route.StartsWith("~/");
        var parts = standsAlone ? [route.TrimStart('~')] : new[] { prefix.TrimStart('~'), route };
        var path = "/" + string.Join('/', parts.Select(part => part.Trim('/')).Where(part => part.Length > 0));
        path = ReplaceToken(path, "controller", WithoutSuffix(controller.Name, "Controller"));
        path = ReplaceToken(path, "action", WithoutSuffix(method.Name, "Async"));
        return RouteParameter().Replace(path, "{$1}");
    }

    private static string ReplaceToken(string path, string token, string value) =>
        path.Replace($"[{token}]", value, StringComparison.OrdinalIgnoreCase);

    private static string WithoutSuffix(string name, string suffix) =>
        name.EndsWith(suffix, StringComparison.Ordinal) ? name[..^suffix.Length] : name;

    // A constraint can hold braces, written twice: {code:regex(^\d{{3}}$)}.
    [GeneratedRegex(@"\{\*{0,2}([^{}:=?*]+)(?:[:=?](?:[^{}]|\{\{|\}\})*)?\}")]
    private static partial Regex RouteParameter();

    private static (List<Parameter> Parameters, JsonNode? Body, string? Problem) ReadInput(List<MethodInfo> levels, string path)
    {
        var pathNames = RouteParameter().Matches(path).Select(match => match.Groups[1].Value).ToList();
        var pathTypes = new Dictionary<string, JsonNode>(StringComparer.OrdinalIgnoreCase);
        var others = new List<Parameter>();
        var form = new JsonObject();
        var bodies = new List<(string Name, JsonNode Shape, bool Marked, bool Bound)>();

        foreach (var parameter in levels[0].GetParameters())
        {
            var type = parameter.ParameterType;
            // ASP.NET also reads a parameter's attributes from the overridden methods.
            var attributes = levels.SelectMany(m => m.GetParameters()[parameter.Position].GetCustomAttributesData()).ToList();
            var from = attributes.FirstOrDefault(a => a.AttributeType.FullName!.StartsWith(Mvc + "From", StringComparison.Ordinal));
            if (type.FullName == "System.Threading.CancellationToken" || IsService(type, from, attributes)) continue;

            var name = from?.Named("Name") ?? parameter.Name!;
            var source = from?.AttributeType.Name ?? InferSource(type, name, pathNames);
            switch (source)
            {
                case "FromRouteAttribute":
                    pathTypes[name] = JsonShape.Of(type);
                    break;
                case "FromHeaderAttribute":
                    others.Add(new Parameter(name, "header", JsonShape.Of(type), IsRequired(parameter, attributes)));
                    break;
                case "FromQueryAttribute" when JsonShape.IsSimple(type):
                    others.Add(new Parameter(name, "query", JsonShape.Of(type), IsRequired(parameter, attributes)));
                    break;
                case "FromQueryAttribute":
                    others.AddRange(QueryProperties(type));
                    break;
                case "FromFormAttribute" when JsonShape.Of(type) is JsonObject properties:
                    foreach (var (key, shape) in properties) form[key] = shape!.DeepClone();
                    break;
                case "FromFormAttribute":
                    form[name] = JsonShape.Of(type);
                    break;
                case "FromBodyAttribute":
                    bodies.Add((name, JsonShape.Of(type), from != null, HasBinder(type, attributes)));
                    break;
            }
        }

        var fromPath = pathNames.Select(name => new Parameter(name, "path", pathTypes.GetValueOrDefault(name) ?? "string", true));
        List<Parameter> parameters = [.. fromPath, .. others];
        // ASP.NET takes an object without an attribute from the services when it can, so [FromBody] wins.
        var marked = bodies.Any(b => b.Marked);
        if (marked) bodies.RemoveAll(b => !b.Marked);
        var names = bodies.Select(b => b.Name).Concat(marked ? form.Select(field => field.Key) : []).ToList();
        if (names.Count > 1)
            return (parameters, null, $"the method reads more than one body: {string.Join(", ", names)}. Mark services with [FromServices]");

        if (form.Count == 0) return (parameters, bodies.FirstOrDefault().Shape, null);
        // Next to a form, ASP.NET refuses an object without an attribute or takes it from the services.
        if (bodies.FirstOrDefault(b => !b.Bound).Name is { } plain)
            return (parameters, null, $"the method reads a form, and no attribute says where '{plain}' comes from. Mark it with [FromServices] or [FromForm]");
        foreach (var (name, shape, _, _) in bodies) form[name] = shape;
        return (parameters, form, null);
    }

    // An interface without an attribute is a service, unless it is a list or dictionary, or says how to fill it.
    private static bool IsService(Type type, CustomAttributeData? from, List<CustomAttributeData> attributes) =>
        attributes.Any(a => a.Is(Mvc + "FromServicesAttribute")
            || a.Is("Microsoft.Extensions.DependencyInjection.FromKeyedServicesAttribute"))
        || (from == null && type.IsInterface && !JsonShape.IsFile(type) && !JsonShape.IsEnumerable(type)
            && !JsonShape.HasJsonRules(type) && !HasBinder(type, attributes));

    // ASP.NET reads an object with a plain [ModelBinder] from the JSON body, as if the attribute were not there.
    private static bool HasBinder(Type type, List<CustomAttributeData> attributes) =>
        attributes.Concat(type.GetCustomAttributesData()).Any(a =>
            a.AttributeType.FullName!.StartsWith(Mvc + "ModelBinderAttribute`1", StringComparison.Ordinal)
            || (a.Is(Mvc + "ModelBinderAttribute")
                && a.ConstructorArguments.Concat(a.NamedArguments.Select(named => named.TypedValue)).Any(argument => argument.Value is Type)));

    private static string InferSource(Type type, string name, List<string> pathNames) =>
        pathNames.Contains(name, StringComparer.OrdinalIgnoreCase) ? "FromRouteAttribute"
        : JsonShape.IsFile(type) ? "FromFormAttribute"
        : JsonShape.IsScalar(type) ? "FromQueryAttribute"
        : "FromBodyAttribute";

    // A property's default value is not in the metadata, so only [Required] makes one required.
    // A list or dictionary has no fixed names to show; calls.json adds those.
    private static IEnumerable<Parameter> QueryProperties(Type type) =>
        from property in JsonShape.ItemType(type) == null ? JsonShape.WritableProperties(type) : []
        where !JsonShape.IsDictionary(property.PropertyType)
        let name = property.Find(Mvc + "FromQueryAttribute")?.Named("Name") ?? JsonShape.CamelCase(property.Name)
        select new Parameter(name, "query", JsonShape.Of(property.PropertyType), HasRequired(property.GetCustomAttributesData()));

    private static bool IsRequired(ParameterInfo parameter, IEnumerable<CustomAttributeData> attributes) =>
        HasRequired(attributes)
        || (parameter.ParameterType.IsValueType && !JsonShape.IsNullable(parameter.ParameterType) && !parameter.IsOptional);

    private static bool HasRequired(IEnumerable<CustomAttributeData> attributes) =>
        attributes.Any(a => a.Is("System.ComponentModel.DataAnnotations.RequiredAttribute"));
}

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
