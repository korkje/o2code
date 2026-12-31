import O2Core
import SwiftUI
import T3Kit

/// One setting in a form, for one or several machines: what it is, its value or that they differ,
/// whether an administrator holds it, and the way back to the default.
struct Setting<Control: View>: View {
  let path: String
  let title: String
  var note = ""
  let targets: [Target]
  /// The control takes a line of its own, under the name.
  var isWide = false
  /// The value they share, nil when they differ, and how to change it.
  @ViewBuilder let control: (JSON?, @escaping (JSON) -> Void) -> Control

  private var store: Store { .shared }

  var body: some View {
    let values = targets.map { Rules.value(path, in: store.settings(of: $0.server), project: $0.project) }
    let common = Rules.common(values)
    let holder = targets.lazy.compactMap { store.locked(path, on: $0.server) }.first
    let row = LabeledContent {
      HStack(spacing: 8) {
        if holder == nil, isChanged { resetButton }
        if common == nil, targets.count > 1 { applyMenu }
        if !isWide { control(common, set) }
      }
    } label: {
      Text(title)
      if !note.isEmpty { Text(note) }
      if let holder { Label("Managed by \(holder)", systemImage: "lock") }
      if common == nil { Text("Differs between machines.") }
      if targets.first?.project != nil, isChanged { Text("Set for this project.") }
    }
    Group {
      if isWide {
        VStack(alignment: .leading) {
          row
          control(common, set)
        }
      } else {
        row
      }
    }
    .disabled(holder != nil || !targets.contains { $0.server.status == .online })
    .id(path)
  }

  private var isChanged: Bool {
    targets.contains { target in
      let settings = store.settings(of: target.server)
      if let project = target.project {
        let top = String(path.prefix { $0 != "." })
        guard Rules.override(top, in: settings, project: project) != nil else { return false }
        return top == path || Rules.value(path, in: settings, project: project) != Rules.value(path, in: settings)
      }
      let standard = Rules.value(path, in: [:])
      return Rules.defaults[String(path.prefix { $0 != "." })] != nil && Rules.value(path, in: settings) != standard
    }
  }

  private var resetButton: some View {
    let help = targets.first?.project == nil ? "Reset to Default" : "Use the Machine’s Setting"
    return Button(help, systemImage: "arrow.uturn.backward") {
      store.save(to: targets.map(\.server)) { server, settings in
        Rules.reset(path, in: settings, project: targets.first { $0.server.id == server.id }?.project)
      }
    }
    .labelStyle(.iconOnly).buttonStyle(.borderless).help(help)
  }

  private var applyMenu: some View {
    Menu("Apply to All") {
      ForEach(targets, id: \.server.id) { source in
        Button("Use \(source.server.name)’s Setting") {
          set(Rules.value(path, in: store.settings(of: source.server), project: source.project))
        }
      }
    }
    .fixedSize()
  }

  /// Writes to the machines that differ from the new value.
  private func set(_ value: JSON) {
    let differing = targets.filter { Rules.value(path, in: store.settings(of: $0.server), project: $0.project) != value }
    guard !differing.isEmpty else { return }
    store.save(to: differing.map(\.server)) { server, settings in
      Rules.patch(path, to: value, in: settings, project: differing.first { $0.server.id == server.id }?.project)
    }
  }
}

/// A switch. While machines differ it is off, so the first click turns it on everywhere.
struct Flag: View {
  let path: String
  let title: String
  var note = ""
  let targets: [Target]

  var body: some View {
    Setting(path: path, title: title, note: note, targets: targets) { value, set in
      Toggle(title, isOn: Binding(get: { value?.bool == true }, set: { set(.bool($0)) })).labelsHidden().toggleStyle(.switch)
    }
  }
}

struct Choice: View {
  let path: String
  let title: String
  var note = ""
  let targets: [Target]
  let options: [(String, JSON)]

  var body: some View {
    Setting(path: path, title: title, note: note, targets: targets) { value, set in
      Picker(title, selection: Binding<JSON?>(get: { value }, set: { if let new = $0 { set(new) } })) {
        if value == nil { Text("Mixed").tag(JSON?.none) }
        // A newer server may know choices this version doesn't.
        if let value, !options.contains(where: { $0.1 == value }) { Text(value.string ?? "Other").tag(Optional(value)) }
        ForEach(options, id: \.1) { Text($0.0).tag(Optional($0.1)) }
      }
      .labelsHidden().fixedSize()
    }
  }
}

/// A line of text, saved on Return or when the field is left.
struct Line: View {
  let path: String
  let title: String
  var note = ""
  var prompt = ""
  let targets: [Target]

  var body: some View {
    Setting(path: path, title: title, note: note, targets: targets) { value, set in
      DraftField(title: title, value: value.map { $0.string ?? "" }, prompt: value == nil ? "Mixed" : prompt) { set(.string($0)) }
        .frame(width: 220)
    }
  }
}

/// Several lines of text, under their name.
struct Paragraph: View {
  let path: String
  let title: String
  var note = ""
  let targets: [Target]

  var body: some View {
    Setting(path: path, title: title, note: note, targets: targets, isWide: true) { value, set in
      DraftField(title: title, value: value.map { $0.string ?? "" }, prompt: value == nil ? "Mixed" : "", isLong: true) { set(.string($0)) }
    }
  }
}

/// A number of days after which something happens, or never.
struct Days: View {
  let path: String
  let title: String
  var note = ""
  let targets: [Target]
  var range = 1...3650
  /// What turning it on starts with.
  var initial = 8

  /// Nil for what isn't a number in range. T3 then puts the saved one back.
  static func days(_ text: String, in range: ClosedRange<Int>) -> Int? {
    Int(text.trimmingCharacters(in: .whitespaces)).flatMap { range.contains($0) ? $0 : nil }
  }

  var body: some View {
    Setting(path: path, title: title, note: note, targets: targets) { value, set in
      if let days = value?.int {
        DraftField(title: "\(title), days", value: String(days), accepts: { Self.days($0, in: range) != nil }) { text in
          if let number = Self.days(text, in: range) { set(.number(Double(number))) }
        }
        .frame(width: 56)
        Text(days == 1 ? "day" : "days")
      } else if value == nil {
        Text("Mixed").foregroundStyle(.secondary)
      }
      Toggle(title, isOn: Binding(get: { value?.int != nil }, set: { set($0 ? .number(Double(initial)) : .null) }))
        .labelsHidden().toggleStyle(.switch)
    }
  }
}

/// A text field that keeps what is being typed until it is saved, while the value behind it may change.
struct DraftField: View {
  let title: String
  /// Nil when there is no single value to show.
  let value: String?
  var prompt = ""
  var isLong = false
  /// What it doesn't accept is put back.
  var accepts: (String) -> Bool = { _ in true }
  let save: (String) -> Void
  @State private var draft = ""
  @FocusState private var isFocused: Bool

  var body: some View {
    Group {
      if isLong {
        TextEditor(text: $draft).font(.body).frame(minHeight: 64, maxHeight: 160).accessibilityLabel(title)
      } else {
        TextField(title, text: $draft, prompt: prompt.isEmpty ? nil : Text(prompt)).labelsHidden().textFieldStyle(.roundedBorder)
          .multilineTextAlignment(.leading).onSubmit(commit)
      }
    }
    .focused($isFocused)
    .onChange(of: value, initial: true) { old, new in
      if !isFocused || draft == (old ?? "") { draft = new ?? "" }
    }
    .onChange(of: isFocused) { if !isFocused { commit() } }
    .onDisappear(perform: commit)
  }

  private func commit() {
    guard draft != (value ?? "") else { return }
    if accepts(draft) { save(draft) } else { draft = value ?? "" }
  }
}
