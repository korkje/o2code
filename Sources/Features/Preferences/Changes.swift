import O2Core
import SwiftUI

/// How diffs and files are shown, kept on this Mac.
struct ChangesPane: View {
  var body: some View {
    Pane(reach: .none) { _ in
      Page {
        Section {
          Kept(key: "diffSplit", fallback: false, title: "Side-by-side diffs", note: "Old and new in two columns.")
          Kept(key: "diffFilesCollapsed", fallback: true, title: "Start with files folded")
          Kept(key: "diffWrap", fallback: true, title: "Wrap lines in diffs")
          Kept(key: "diffIgnoreWhitespace", fallback: true, title: "Hide whitespace changes")
        } header: {
          Text("Diffs")
        } footer: {
          Text("Changes you have already opened take these up the next time the app is opened.")
        }
        Section("Files") {
          Kept(key: "fileWrap", fallback: true, title: "Wrap lines in files")
        }
      }
    }
  }
}

/// A choice this Mac keeps under a key other parts of the app read.
struct Kept: View {
  let key: String
  let title: String
  let note: String
  @State private var isOn: Bool

  init(key: String, fallback: Bool, title: String, note: String = "") {
    (self.key, self.title, self.note) = (key, title, note)
    _isOn = State(initialValue: UserDefaults.standard.object(forKey: key) as? Bool ?? fallback)
  }

  var body: some View {
    Toggle(isOn: $isOn) {
      Text(title)
      if !note.isEmpty { Text(note) }
    }
    .id(key)
    .onChange(of: isOn) { if !AppModel.isStudio { UserDefaults.standard.set(isOn, forKey: key) } }
  }
}
