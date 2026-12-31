import O2Core
import SwiftUI
import T3Kit

/// What agents write for Git, how pull requests merge, and review guides.
struct SourceControlPane: View {
  var body: some View {
    Pane { servers in
      let targets = servers.targets
      let guides = servers.contains { Rules.value("reviewGuidesEnabled", in: Store.shared.settings(of: $0)).bool == true }
      Page {
        Section("Commit and Pull Request Writing") {
          WritingRows(targets: targets)
          ModelSetting(
            path: "sourceControlWriterModelSelection", title: "Source control writer model",
            note: "For commit messages, pull request text and branch names.", none: "Text generation model", targets: targets)
        }
        .jumpSection("writing")
        Section("Merging") {
          MergeRows(targets: targets)
        }
        .jumpSection("merging")
        Section("Repositories") {
          AutoPull(targets: targets)
        }
        .jumpSection("repositories")
        Section("Review Guides (Beta)") {
          Flag(
            path: "reviewGuidesEnabled", title: "Review guides",
            note: "Adds a guide to pull requests: an agent explains the changes and points out decisions to review.", targets: targets)
          if guides {
            ModelSetting(
              path: "reviewGuideModelSelection", title: "Review guide model",
              note: "A coding agent: it reads the pull request over many steps.", none: "Writer model", targets: targets)
            Paragraph(
              path: "reviewGuideInstructions", title: "Review guide instructions",
              note: "What to show first, dwell on or skip. The guide keeps its format.", targets: targets)
          }
        }
        .jumpSection("guides")
      }
    }
  }
}

struct WritingRows: View {
  let targets: [Target]

  private static let notes = [
    "repo_conventions": "Commit messages and pull request text match each project’s history.",
    "conventional_commits": "Conventional Commit prefixes, with short pull request titles and descriptions.",
    "custom": "Your instructions shape commit messages and pull request text.",
  ]

  var body: some View {
    let modes = targets.map { Rules.value("sourceControlWritingStyle.mode", in: Store.shared.settings(of: $0.server), project: $0.project) }
    let mode = Rules.common(modes)?.string
    Choice(
      path: "sourceControlWritingStyle.mode", title: "Writing style", note: Self.notes[mode ?? ""] ?? "", targets: targets,
      options: [("Repository conventions", "repo_conventions"), ("Conventional Commits", "conventional_commits"), ("Custom instructions", "custom")])
    if mode == "custom" {
      Paragraph(path: "sourceControlWritingStyle.customInstructions", title: "Writing instructions", targets: targets)
    }
    Flag(
      path: "sourceControlWritingStyle.followChangeRequestTemplates", title: "Follow pull request templates",
      note: "Use the repository’s pull request template when it has one.", targets: targets)
  }
}

struct MergeRows: View {
  let targets: [Target]

  var body: some View {
    Choice(
      path: "pullRequestMergeMethod", title: "Default merge method",
      note: "Last selected uses what you chose most recently.", targets: targets,
      options: [("Last selected", .null), ("Merge commit", "merge"), ("Squash and merge", "squash"), ("Rebase and merge", "rebase")])
    Flag(
      path: "removeAgentCreditsOnMerge", title: "Remove agent credits when merging",
      note: "Removes known agent credit lines from merge and squash messages, keeping human co-authors.", targets: targets)
  }
}

struct AutoPull: View {
  let targets: [Target]

  var body: some View {
    Flag(
      path: "defaultAutoPull", title: "Automatically pull",
      note: "Keeps the default branch current when the checkout has no local changes or commits.", targets: targets)
  }
}
