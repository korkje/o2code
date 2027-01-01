import SwiftUI

/// How diffs and files are shown, kept on this Mac.
struct ChangesPane: View {
  var body: some View {
    Pane(reach: .none) { _ in
      Page {
        Section {
          Kept(key: "diffSplit", title: "Side-by-side diffs", note: "Old and new in two columns.")
          Kept(key: "diffFilesCollapsed", title: "Start with files folded")
          Kept(key: "diffWrap", title: "Wrap lines in diffs")
          Kept(key: "diffIgnoreWhitespace", title: "Hide whitespace changes")
        } header: {
          Text("Diffs")
        } footer: {
          Text("Changes you have already opened take these up the next time the app is opened.")
        }
        Section("Files") {
          Kept(key: "fileWrap", title: "Wrap lines in files")
        }
      }
    }
  }
}

/// A switch for a choice other parts of the app read.
struct Kept: View {
  let key: String
  let title: String
  var note = ""

  var body: some View {
    DeviceRow(name: key, title: title, note: note) {
      Toggle(title, isOn: Binding(get: { Device.shared[key]?.bool ?? false }, set: { Device.shared[key] = .bool($0) })).toggleStyle(.switch)
    }
  }
}
