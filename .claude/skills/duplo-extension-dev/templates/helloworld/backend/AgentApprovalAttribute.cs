namespace Duplo.Extension.HelloWorld;

// Copy as-is; the host matches this attribute by name.
/// <summary>Sets whether the agent must ask for approval before calling an action; overrides the skill's allowed-tools.</summary>
[AttributeUsage(AttributeTargets.Method)]
public sealed class AgentApprovalAttribute : Attribute
{
    /// <summary>True asks every time, false never asks.</summary>
    public bool Required { get; set; } = true;
}
