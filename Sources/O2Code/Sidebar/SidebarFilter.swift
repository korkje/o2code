import O2Core
import SwiftUI
import T3Kit

/// Narrows the thread list to machines and projects.
struct FilterMenu: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    Menu("Filter", systemImage: model.serverFilter == nil && model.filteredProjects.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
      if model.servers.count > 1 {
        Picker("Machine", selection: $model.serverFilter) {
          Text("All Machines").tag(Server.ID?.none)
          ForEach(model.servers) { Text($0.name).tag(Optional($0.id)) }
        }
        .pickerStyle(.inline)
      }
      Section("Project") {
        Toggle("All Projects", isOn: .init(get: { model.filteredProjects.isEmpty }, set: { _ in model.filter(by: []) }))
        ForEach(model.projectFamilies, id: \.first?.ref) { family in
          // With ⇧ or ⌘ it joins those that are chosen already.
          Toggle(title(family), isOn: .init(
            get: { model.filteredProjects.contains { $0.first?.ref == family.first?.ref } },
            set: { _ in model.filter(by: family, adding: !NSEvent.modifierFlags.isDisjoint(with: [.shift, .command])) }))
        }
      }
      Divider()
      Button("Add Project…", systemImage: "folder.badge.plus") { model.isAddingProject = true }.disabled(model.localServer == nil)
    }
    .menuIndicator(.hidden)
    .help("Filter. Hold ⇧ to choose several projects")
  }

  /// Different projects can have the same name on two machines, so the machine is named then.
  private func title(_ family: [Project]) -> String {
    guard let project = family.first else { return "" }
    guard family.count == 1, model.projectFamilies.filter({ $0.first?.title == project.title }).count > 1, let server = model.server(project.serverId) else { return project.title }
    return "\(project.title) – \(server.name)"
  }
}

/// Above the list while it is narrowed down.
struct FilterRow: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "line.3.horizontal.decrease").imageScale(.small).foregroundStyle(.secondary)
      Text(names).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 4)
      Button("Show All") { model.showAllThreads() }.buttonStyle(.plain).foregroundStyle(.tint)
    }
    .font(.subheadline).padding(.vertical, 5).selectionDisabled()
  }

  private var names: String {
    (model.filteredProjects.compactMap(\.first?.title) + [model.server(model.serverFilter)?.name].compactMap(\.self)).formatted(.list(type: .and, width: .narrow))
  }
}

struct RecentHeader: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    HStack {
      Text("Recent Searches").fontWeight(.medium)
      Spacer()
      Button("Clear") { model.threadSearch.forget() }.buttonStyle(.plain)
    }
    .font(.subheadline).foregroundStyle(.secondary).frame(height: 28).selectionDisabled()
  }
}

/// Instead of search results.
struct NothingFound: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    if model.threadSearch.isSearching {
      Text("Searching messages…").foregroundStyle(.secondary)
    } else if model.threadSearch.failed {
      ContentUnavailableView("Couldn’t Search Messages", systemImage: "magnifyingglass", description: Text("No title has these words either."))
    } else {
      ContentUnavailableView.search(text: model.search)
    }
  }
}

/// Instead of threads, with the way to some.
struct NoThreads: View {
  @Environment(AppModel.self) private var model
  /// There are threads, all of them settled and below.
  let hasSettled: Bool

  var body: some View {
    VStack(spacing: 10) {
      Text(words).foregroundStyle(.secondary).multilineTextAlignment(.center)
      if model.projects.isEmpty {
        Button("Add Project…") { model.isAddingProject = true }.disabled(model.localServer == nil)
      } else if !model.filteredProjects.isEmpty || model.serverFilter != nil {
        Button("Show All") { model.showAllThreads() }
      }
    }
    .controlSize(.small).padding(.horizontal, 20)
  }

  private var words: String {
    if model.projects.isEmpty { return "No projects yet" }
    let place = model.filteredProjects.count == 1 ? model.filteredProjects[0].first.map { " in \($0.title)" } ?? "" : model.filteredProjects.isEmpty ? "" : " in these projects"
    if place.isEmpty, let server = model.server(model.serverFilter) { return "No threads on \(server.name)" }
    return hasSettled ? "No active threads\(place)" : "No threads\(place) yet"
  }
}

/// While a folder is held over the sidebar.
struct FolderHint: View {
  var body: some View {
    Label("Add as Project", systemImage: "folder.badge.plus").font(.headline).padding(.horizontal, 16).padding(.vertical, 10)
      .glassEffect(.regular.tint(.accentColor.opacity(0.3))).allowsHitTesting(false)
  }
}
