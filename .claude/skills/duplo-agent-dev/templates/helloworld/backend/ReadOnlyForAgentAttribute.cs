namespace Duplo.Extension.HelloWorld;

// Copy as-is; the host matches this attribute by name.
/// <summary>Marks an action as read-only for the agent, so it runs without asking for approval.</summary>
[AttributeUsage(AttributeTargets.Method)]
public sealed class ReadOnlyForAgentAttribute : Attribute
{
}
