import O2Core
import SwiftUI
import T3Kit

/// A yes or no that belongs to this Mac, by T3's name for it.
struct Chosen: View {
  let name: String
  let title: String
  var note = ""
  let fallback: Bool

  var body: some View {
    Toggle(isOn: Binding(get: { Choices.shared[name]?.bool ?? fallback }, set: { Choices.shared[name] = .bool($0) })) {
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
    Picker(selection: $choices.projectOrder) {
      Text("Last Used").tag(Choices.ProjectOrder.recent)
      Text("Newest").tag(Choices.ProjectOrder.created)
      Text("Name").tag(Choices.ProjectOrder.name)
    } label: {
      Text("Project order")
      Text("In the sidebar and for new threads.")
    }
    .id("sidebarProjectSortOrder")
    LabeledContent {
      VStack(alignment: .leading) {
        Chosen(name: "row.branch", title: "Branch", fallback: false)
        Chosen(name: "row.machine", title: "Machine", fallback: true)
        Chosen(name: "row.pullRequest", title: "Pull requests", fallback: true)
        Chosen(name: "row.agent", title: "Agent", fallback: true)
      }
      .toggleStyle(.checkbox)
    } label: {
      Text("Shown under a title")
      Text("Resting the pointer on a thread shows the rest.")
    }
    .id("sidebarRowLayout")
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
    Picker(selection: $choices.sendKey) {
      Text("Return").tag(Choices.SendKey.enter)
      Text("⌘Return for several lines").tag(Choices.SendKey.commandForSeveralLines)
      Text("⌘Return").tag(Choices.SendKey.command)
    } label: {
      Text("Send with")
      Text("⇧Return always starts a new line.")
    }
    .id("sendShortcut")
    Chosen(name: "showSkillsInSlashMenu", title: "Skills in the / menu", note: "They are always there after $.", fallback: true)
  }
}

struct ReadingRows: View {
  @Bindable private var choices = Choices.shared

  var body: some View {
    LabeledContent {
      HStack {
        Text("\(Int(choices.textSize)) pt").monospacedDigit()
        Stepper("Text size", value: $choices.textSize, in: Choices.textSizes).labelsHidden()
      }
    } label: {
      Text("Text size")
      Text("Of messages. Also ⌥⌘+ and ⌥⌘−.")
    }
    .id("textSize")
    Picker("Message width", selection: $choices.chatWidth) {
      Text("Comfortable").tag(Choices.ChatWidth.comfortable)
      Text("Wide").tag(Choices.ChatWidth.wide)
      Text("Full").tag(Choices.ChatWidth.full)
    }
    .id("chatWidth")
    Picker(selection: $choices.toolCalls) {
      Text("Show All").tag(Transcript.ToolCalls.all)
      Text("Hide Successful").tag(Transcript.ToolCalls.failures)
      Text("Hide All").tag(Transcript.ToolCalls.none)
      Text("Answers Only").tag(Transcript.ToolCalls.answersOnly)
    } label: {
      Text("Tool calls")
      Text("The commands, edits and searches of agents. Approvals, questions and errors always show.")
    }
    .id("toolCallVisibility")
    Chosen(name: "openThreadsAtLastUserMessage", title: "Open threads at your last message", note: "With the reply below it, instead of at the end.", fallback: false)
  }
}
