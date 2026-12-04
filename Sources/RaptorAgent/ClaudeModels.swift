import Foundation

/// Claude Code has no model-listing protocol, so its catalog is the stable
/// aliases its `--model` flag accepts. Effort levels match `claude --effort`.
public enum ClaudeModels {
    /// Launches without `--model`, keeping Claude Code's configured model.
    public static let defaultModelID = "default"
    static let effort = ["low", "medium", "high", "xhigh", "max"]

    public static func catalog() -> AgentCatalog {
        AgentCatalog(agent: "claude", models: [
            AgentModel(id: defaultModelID, label: "Default (Claude Code setting)", reasoning: effort, isDefault: true),
            AgentModel(id: "opus", label: "Opus (latest)", reasoning: effort),
            AgentModel(id: "sonnet", label: "Sonnet (latest)", reasoning: effort),
            AgentModel(id: "haiku", label: "Haiku (latest)", reasoning: effort),
        ])
    }
}
