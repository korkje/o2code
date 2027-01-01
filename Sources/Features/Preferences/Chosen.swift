import O2Core
import SwiftUI
import T3Kit

/// A yes or no that belongs to this Mac, by T3's name for it.
struct Chosen: View {
  let name: String
  let title: String
  var note = ""
  let fallback: Bool
  /// Off for a checkbox in a group, which has no room for a button of its own.
  var canReset = true

  var body: some View {
    let isOn = Binding(get: { Choices.shared[name]?.bool ?? fallback }, set: { Choices.shared[name] = .bool($0) })
    if canReset {
      DeviceRow(name: name, title: title, note: note) { Toggle(title, isOn: isOn).toggleStyle(.switch) }
    } else {
      Toggle(title, isOn: isOn).id(name)
    }
  }
}

/// One setting of this Mac, with the way back to its default as the server's rows have it.
struct DeviceRow<Control: View>: View {
  let name: String
  let title: String
  var note = ""
  @ViewBuilder let control: () -> Control

  var body: some View {
    LabeledContent {
      HStack(spacing: 8) {
        if let setting = DeviceSetting.named(name), setting.isChanged {
          Button("Reset to Default", systemImage: "arrow.uturn.backward") { setting.reset() }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Reset to Default")
        }
        control().labelsHidden()
      }
    } label: {
      Text(title)
      if !note.isEmpty { Text(note) }
    }
    .id(name)
  }
}

struct SidebarRows: View {
  @Bindable private var choices = Choices.shared

  var body: some View {
    Chosen(name: "boringSidebarEnabled", title: "Group by project", note: "A folder for each project, with its latest thread first.", fallback: false)
    Chosen(name: "sidebarWorkingShelfEnabled", title: "Working section", note: "Threads that are busy fold away below the others until they need you or finish.", fallback: true)
      .disabled(choices.groupsByProject)
    DeviceRow(name: "sidebarProjectSortOrder", title: "Project order", note: "In the sidebar and for new threads.") {
      Picker("Project order", selection: $choices.projectOrder) {
        Text("Last Used").tag(Choices.ProjectOrder.recent)
        Text("Newest").tag(Choices.ProjectOrder.created)
        Text("Name").tag(Choices.ProjectOrder.name)
      }
      .fixedSize()
    }
    DeviceRow(name: "sidebarProjectGroupingMode", title: "Matching projects", note: "Clones of one repository, also on several machines.") {
      Picker("Matching projects", selection: $choices.projectGrouping) {
        Text("List as One").tag(Choices.ProjectGrouping.repository)
        Text("Same Folder as One").tag(Choices.ProjectGrouping.folder)
        Text("Keep Apart").tag(Choices.ProjectGrouping.separate)
      }
      .fixedSize()
    }
    LabeledContent {
      VStack(alignment: .leading) {
        Chosen(name: "row.branch", title: "Branch", fallback: false, canReset: false)
        Chosen(name: "row.machine", title: "Machine", fallback: true, canReset: false)
        Chosen(name: "row.pullRequest", title: "Pull requests", fallback: true, canReset: false)
        Chosen(name: "row.agent", title: "Agent", fallback: true, canReset: false)
      }
      .toggleStyle(.checkbox)
    } label: {
      Text("Shown under a title")
      Text("Resting the pointer on a thread shows the rest.")
    }
    .id("sidebarRowLayout")
  }
}

struct BesideRows: View {
  @Bindable private var choices = Choices.shared

  var body: some View {
    Chosen(
      name: "proactivePanelsEnabled", title: "Open subagents and changes automatically",
      note: "Subagents and pull requests, and otherwise changes to at least 3 files or 50 lines. Not when you opened or closed something during the turn.", fallback: false)
    Chosen(name: "pullRequestLinksOpenInApp", title: "Pull requests open here", note: "In place of the default browser.", fallback: true)
    DeviceRow(name: "sideThreadOpenTarget", title: "Side chats open in") {
      Picker("Side chats open in", selection: $choices.sideChatsOpenBeside) {
        Text("Inspector").tag(true)
        Text("Main Area").tag(false)
      }
      .fixedSize()
    }
  }
}

struct UsageRows: View {
  var body: some View {
    Chosen(name: "usageLimitsShowUsed", title: "Show usage consumed", note: "What you have used of a limit, in place of what is left.", fallback: false)
  }
}

struct ConfirmationRows: View {
  var body: some View {
    Chosen(name: "confirmThreadUnpin", title: "Unpinning a thread", fallback: false)
    Chosen(name: "confirmThreadArchive", title: "Archiving a thread", fallback: false)
    Chosen(name: "confirmThreadDelete", title: "Deleting a thread", fallback: true)
    Chosen(name: "confirmTerminalClose", title: "Closing a terminal", note: "Closing one stops what runs in it.", fallback: true)
  }
}

struct MessageBoxRows: View {
  @Bindable private var choices = Choices.shared

  var body: some View {
    DeviceRow(name: "sendShortcut", title: "Send with", note: "⇧Return always starts a new line.") {
      Picker("Send with", selection: $choices.sendKey) {
        Text("Return").tag(Choices.SendKey.enter)
        Text("⌘Return for several lines").tag(Choices.SendKey.commandForSeveralLines)
        Text("⌘Return").tag(Choices.SendKey.command)
      }
      .fixedSize()
    }
    Chosen(name: "showSkillsInSlashMenu", title: "Skills in the / menu", note: "They are always there after $.", fallback: true)
  }
}

struct ReadingRows: View {
  @Bindable private var choices = Choices.shared

  var body: some View {
    DeviceRow(name: "textSize", title: "Text size", note: "Of messages. Also ⌥⌘+ and ⌥⌘−.") {
      HStack {
        Text("\(Int(choices.textSize)) pt").monospacedDigit()
        Stepper("Text size", value: $choices.textSize, in: Choices.textSizes).labelsHidden()
      }
    }
    DeviceRow(name: "chatWidth", title: "Message width") {
      Picker("Message width", selection: $choices.chatWidth) {
        Text("Comfortable").tag(Choices.ChatWidth.comfortable)
        Text("Wide").tag(Choices.ChatWidth.wide)
        Text("Full").tag(Choices.ChatWidth.full)
      }
      .fixedSize()
    }
    DeviceRow(name: "toolCallVisibility", title: "Tool calls", note: "The commands, edits and searches of agents. Approvals, questions and errors always show.") {
      Picker("Tool calls", selection: $choices.toolCalls) {
        Text("Show All").tag(Transcript.ToolCalls.all)
        Text("Hide Successful").tag(Transcript.ToolCalls.failures)
        Text("Hide All").tag(Transcript.ToolCalls.none)
        Text("Answers Only").tag(Transcript.ToolCalls.answersOnly)
      }
      .fixedSize()
    }
    Chosen(name: "openThreadsAtLastUserMessage", title: "Open threads at your last message", note: "With the reply below it, instead of at the end.", fallback: false)
  }
}
