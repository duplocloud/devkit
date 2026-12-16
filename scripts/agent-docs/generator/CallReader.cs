using System.Reflection;
using System.Text.RegularExpressions;

namespace AgentDocs;

/// <summary>Action is the C# method.</summary>
internal sealed record Call(string Method, string Path, string Action, bool AdminOnly, Input Input);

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
        && type.Chain().Any(t => t.FullName == Mvc + "ControllerBase")
        && type.Chain().All(t => t.Find(Mvc + "NonControllerAttribute") == null);

    private static IEnumerable<Call> ReadController(Type controller)
    {
        // ASP.NET uses the routes of the nearest class that has any.
        var prefixes = controller.Chain().Select(Routes).FirstOrDefault(routes => routes.Count > 0) ?? [""];
        var adminController = controller.Chain().Any(NeedsAdmin);

        foreach (var method in controller.GetMethods(BindingFlags.Public | BindingFlags.Instance))
        {
            var levels = WithOverridden(method).ToList();
            if (levels.Any(m => m.Find(Mvc + "NonActionAttribute") != null)) continue;
            // ASP.NET takes the routes from the method itself or from its first definition, never from a method between them.
            var source = HasRoutes(method) ? method : levels[^1];
            var adminMethod = levels.Any(NeedsAdmin);
            var action = $"{controller.Name}.{method.Name}({string.Join(", ", ParameterTypes(method).Select(type => type.Name))})";
            var name = levels.Select(m => m.Find(Mvc + "ActionNameAttribute")?.FirstArgument()).FirstOrDefault(given => given != null)
                ?? WithoutSuffix(method.Name, "Async");
            var seen = new HashSet<(string, string)>();
            foreach (var (verb, route) in Actions(source))
            foreach (var prefix in prefixes)
            {
                var path = FullPath(prefix, route, controller, name);
                if (!seen.Add((verb, path.ToLowerInvariant()))) continue;
                var pathNames = RouteParameter().Matches(path).Select(match => match.Groups[1].Value).ToList();
                var admin = adminController || adminMethod || path.Contains("/admin/", StringComparison.OrdinalIgnoreCase);
                yield return new Call(verb, path, action, admin, InputReader.Read(levels, pathNames));
            }
        }
    }

    /// <summary>The method, then each method it overrides. GetBaseDefinition does not work on types that are only read.</summary>
    private static IEnumerable<MethodInfo> WithOverridden(MethodInfo method)
    {
        yield return method;
        // By type and not by name: an override can rename its parameters.
        var types = ParameterTypes(method).ToList();
        foreach (var type in method.DeclaringType!.Chain().Skip(1))
        {
            if (!method.IsVirtual || method.Attributes.HasFlag(MethodAttributes.NewSlot)) yield break;
            var overridden = type.GetMethods(BindingFlags.Public | BindingFlags.Instance | BindingFlags.DeclaredOnly)
                .FirstOrDefault(m => m.Name == method.Name && ParameterTypes(m).SequenceEqual(types));
            if (overridden == null) continue;
            yield return method = overridden;
        }
    }

    private static IEnumerable<Type> ParameterTypes(MethodInfo method) => method.GetParameters().Select(p => p.ParameterType);

    private static bool HasRoutes(MethodInfo method) =>
        method.GetCustomAttributesData().Any(a => a.AttributeType.Implements(Mvc + "Routing.IRouteTemplateProvider"));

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

    private static string FullPath(string prefix, string route, Type controller, string action)
    {
        var standsAlone = route.StartsWith('/') || route.StartsWith("~/");
        var parts = standsAlone ? [route.TrimStart('~')] : new[] { prefix.TrimStart('~'), route };
        var path = "/" + string.Join('/', parts.Select(part => part.Trim('/')).Where(part => part.Length > 0));
        path = ReplaceToken(path, "controller", WithoutSuffix(controller.Name, "Controller"));
        path = ReplaceToken(path, "action", action);
        return RouteParameter().Replace(path, "{$1}");
    }

    private static string ReplaceToken(string path, string token, string value) =>
        path.Replace($"[{token}]", value, StringComparison.OrdinalIgnoreCase);

    private static string WithoutSuffix(string name, string suffix) =>
        name.EndsWith(suffix, StringComparison.Ordinal) ? name[..^suffix.Length] : name;

    // A constraint can hold braces, written twice: {code:regex(^\d{{3}}$)}.
    [GeneratedRegex(@"\{\*{0,2}([^{}:=?*]+)(?:[:=?](?:[^{}]|\{\{|\}\})*)?\}")]
    private static partial Regex RouteParameter();
}
