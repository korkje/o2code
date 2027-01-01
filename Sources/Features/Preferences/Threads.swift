import O2Core
import SwiftUI
import T3Kit

/// The thread list: snoozing, settling, titles and how replies arrive.
struct ThreadsPane: View {
  var body: some View {
    Pane { servers in
      let targets = servers.targets
      Page {
        Section("Snooze") {
          SnoozeSetting(targets: targets)
          Flag(
            path: "snoozeLimitedThreads", title: "Snooze until limits reset",
            note: "Snooze threads until their usage limits reset.", targets: targets)
          Flag(
            path: "autoResumeLimitedThreads", title: "Resume after usage limits",
            note: "Continue threads by themselves when their usage limits reset. Each thread can cancel it.", targets: targets)
        }
        .jumpSection("snooze")
        Section("Auto-Settle") {
          SettleRules(targets: targets)
        }
        .jumpSection("settle")
        if !targets.filter({ Store.shared.supports("threadGroups", $0.server) }).isEmpty {
          Section("Groups") {
            Flag(
              path: "threadGroupsEnabled", title: "Thread groups (beta)",
              note: "Keep threads with a shared goal together in the sidebar, also across projects and machines.",
              targets: targets.filter { Store.shared.supports("threadGroups", $0.server) })
          }
          .jumpSection("groups")
        }
        Section("Titles") {
          ModelSetting(
            path: "textGenerationModelSelection", title: "Text generation model",
            note: "For thread titles and other generated text. Source control has its own.", targets: targets)
          Paragraph(
            path: "threadTitleInstructions", title: "Thread title instructions",
            note: "Added to the prompt for new and regenerated thread titles.", targets: targets)
        }
        .jumpSection("titles")
        Section("Replies") {
          Choice(
            path: "responseStreamingMode", title: "Response streaming", note: "When an agent’s text appears.", targets: targets,
            options: [("Show Finished Paragraphs", "paragraph"), ("Wait for the Full Response", "turn")])
          Flag(
            path: "promptSuggestionsEnabled", title: "Suggest next prompt",
            note: "Claude and Codex suggest what to ask next after a turn.", targets: targets)
          Choice(
            path: "idleCompaction", title: "Compact idle threads", note: "Shortens a long thread’s context while it is quiet.",
            targets: targets,
            options: [("When You Return", "onReturn"), ("Before the Cache Expires (Beta)", "beforeCacheExpires"), ("Never", "off")])
        }
        .jumpSection("replies")
        Section("Thread Details") {
          ForEach(CardItem.allCases) { item in
            Toggle(item.title, isOn: .init(get: { Choices.shared.shows(item) }, set: { Choices.shared.show(item, $0) }))
          }
          .id("threadDetailsItems")
          Button("Reset to Default") { Choices.shared.resetCard() }.disabled(Choices.shared.hasDefaultCard)
        }
        .jumpSection("details")
      }
    }
  }
}

/// The rules for moving a finished thread out of the way. A project can have its own.
struct SettleRules: View {
  let targets: [Target]

  var body: some View {
    Flag(
      path: "sidebarAutoSettleOnMerge", title: "Auto-settle merged threads",
      note: "Settle a thread when its pull request merges. Closed pull requests settle either way.", targets: targets)
    Days(
      path: "sidebarAutoSettleAfterDays", title: "Auto-settle inactive threads",
      note: "Threads with no activity for this long settle. Any new activity brings one back.", targets: targets, range: 1...90,
      initial: 7)
    if targets.contains(where: { !Rules.value("sidebarAutoSettleAfterDays", in: Store.shared.settings(of: $0.server), project: $0.project).isNull }) {
      Flag(
        path: "sidebarAutoSettleKeepPullRequests", title: "Keep threads with a pull request",
        note: "Inactivity does not settle threads with a pull request. Merging and closing still do.", targets: targets)
    }
  }
}
