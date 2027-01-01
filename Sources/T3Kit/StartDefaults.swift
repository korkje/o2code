import Foundation

/// How a new thread starts when the person hasn't said. As in T3 (packages/shared/src/projectSettings.ts),
/// a project's own choice goes before the server's.
public struct StartDefaults: Equatable, Sendable {
  public var model: ModelChoice?
  public var mode: RuntimeMode
  /// Nil leaves it to the project's t3.json, and then to its own folder.
  public var inNewWorktree: Bool?
  /// The server removes a worktree by itself with its last thread.
  public var removesWorktrees: Bool

  public init(settings: JSON, project: Project?) {
    let own = project.flatMap { settings["projectSettingsOverrides"]?[$0.id] }
    // Before T3 kept them among the settings, two of these stood on the project itself.
    let isFolded = settings["projectSettingsFolded"]?.bool == true
    func value(_ key: String) -> JSON? { own?.object?[key] ?? settings[key] }

    let shared = settings["defaultModelSelection"].flatMap(ModelChoice.init)
    if let chosen = own?.object?["defaultModelSelection"] {
      model = ModelChoice(chosen)
    } else {
      model = (isFolded ? nil : project?.defaultModel) ?? shared
    }

    // A choice this app doesn't know must never turn into more freedom than was asked for.
    mode = value("defaultRuntimeMode")?.string.map { RuntimeMode(rawValue: $0) ?? .askFirst } ?? .fullAccess

    let workspace = own?["defaultThreadEnvMode"]?.string ?? (isFolded ? nil : project?.defaultWorkspace) ?? settings["defaultThreadEnvMode"]?.string
    inNewWorktree = workspace.map { $0 == "worktree" }

    let cleanup = value("worktreeCleanup")
    removesWorktrees = switch cleanup?["mode"]?.string {
    case "custom": cleanup?["rules"]?["worktreeOnDelete"]?.bool == true
    case "off": false
    default: settings["storageCleanup"]?["worktreeOnDelete"]?.bool == true
    }
  }
}
