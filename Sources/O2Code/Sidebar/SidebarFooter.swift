import O2Core
import SwiftUI
import T3Kit

/// What stands below the threads: the way to settings and the pages, and what needs to be said.
struct SidebarFooter: View {
  @Environment(AppModel.self) private var model

  private var pages: [Page] {
    [Page.pullRequests, .issues, .usage].filter { $0 != .issues || model.servers.contains { $0.capabilities["issues"]?.bool == true } }
  }

  var body: some View {
    VStack(spacing: 0) {
      ForEach(model.servers) { server in
        if case .offline(let reason) = server.status {
          Label(model.servers.count > 1 ? "Reconnecting to \(server.name)…" : "Reconnecting…", systemImage: "wifi.exclamationmark")
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 6).help(reason)
        }
      }
      UpdateNotice()
      HStack(spacing: 10) {
        if model.destination?.isPage == true {
          // Leads back to the thread, in the place where T3 has it.
          Button("Back", systemImage: "chevron.left") { model.leavePage() }
            .buttonStyle(BarButtonStyle()).labelStyle(.iconOnly).glassEffect(.regular, in: .capsule)
            .help("Back to the thread (Esc)")
        }
        HStack(spacing: 0) {
          pageButton(.settings, hasFailedTools ? "Settings. A tool server did not start" : "Settings") {
            Image(systemName: "gearshape").overlay(alignment: .topTrailing) {
              if hasFailedTools { Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 2, y: -1) }
            }
          }
          ForEach(pages.filter { !Choices.shared.hiddenPages.contains($0) }) { page in
            pageButton(.page(page), page.title) { if page == .pullRequests { PullRequestIcon() } else { Image(systemName: page.symbol) } }
          }
        }
        .buttonStyle(BarButtonStyle()).labelStyle(.iconOnly)
        .glassEffect(.regular, in: .capsule)
        .contextMenu {
          Section("Show in Sidebar") { ForEach(pages) { page in Toggle(page.title, isOn: shows(page)) } }
        }
        if let notice = model.undoNotice {
          Button { model.undo() } label: {
            HStack(spacing: 4) {
              Text(notice.summary).foregroundStyle(.secondary)
              Text("Undo").foregroundStyle(.tint).layoutPriority(1)
            }
            .lineLimit(1).contentShape(.rect)
          }
          .buttonStyle(.plain).font(.callout).help("Undo (⌘Z)").transition(.opacity)
        }
        Spacer(minLength: 0)
        PressureWarning()
      }
      .animation(.easeOut(duration: 0.2), value: model.undoNotice?.summary)
      .padding(10)
    }
  }

  private var hasFailedTools: Bool { model.servers.contains(where: \.hasFailedTools) }

  private func shows(_ page: Page) -> Binding<Bool> {
    Binding(
      get: { !Choices.shared.hiddenPages.contains(page) },
      set: { if $0 { Choices.shared.hiddenPages.remove(page) } else { Choices.shared.hiddenPages.insert(page) } })
  }

  /// Opens a page. The one that is open is marked, and leads back to the thread.
  private func pageButton(_ page: Destination, _ title: String, @ViewBuilder icon: () -> some View) -> some View {
    let isOpen = model.destination == page
    return Button { model.toggle(page: page) } label: { Label { Text(title) } icon: { icon() } }
      .background(.primary.opacity(isOpen ? 0.12 : 0), in: .capsule)
      .help(title).accessibilityAddTraits(isOpen ? .isSelected : [])
  }
}

/// A machine that is short of memory, disk or time, which makes agents slow or fail.
private struct PressureWarning: View {
  @Environment(AppModel.self) private var model
  @State private var isOpen = false
  /// Until when a warning stays away, or for which occurrence, by machine and kind.
  @AppStorage("hiddenPressure") private var hidden = ""

  private struct Strain: Identifiable {
    let server: Server
    let pressure: HostPressure
    let kind: HostPressure.Kind
    var id: String { "\(server.id) \(kind.rawValue)" }
    var episode: String { pressure.episode(of: kind) }
  }

  private var strains: [Strain] {
    let hidden = (try? JSON.parse(hidden)) ?? [:]
    return model.servers.filter { $0.status == .online }.flatMap { server in
      (server.pressure?.kinds ?? []).map { Strain(server: server, pressure: server.pressure!, kind: $0) }
    }
    .filter { strain in
      guard let rule = hidden[strain.id] else { return true }
      if let until = rule.number { return Date.now.timeIntervalSince1970 >= until }
      return rule.string != strain.episode
    }
  }

  var body: some View {
    let strains = strains
    if let first = strains.first {
      let title = strains.count == 1 ? HostPressure.title(first.kind, on: first.server.name) : "\(strains.count) warnings about your machines"
      Button(title, systemImage: "exclamationmark.triangle.fill") { isOpen = true }
        .labelStyle(.iconOnly).buttonStyle(BarButtonStyle()).foregroundStyle(.orange).help(title)
        .popover(isPresented: $isOpen) {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(strains) { strain in
              VStack(alignment: .leading, spacing: 3) {
                Text(HostPressure.title(strain.kind, on: strain.server.name)).font(.headline)
                Text(strain.pressure.explanation(strain.kind)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
              }
            }
            Menu("Hide") {
              Button("For an Hour") { hide(strains) { _ in .number(Date.now.timeIntervalSince1970 + 3600) } }
              Button("Until Tomorrow") {
                let morning = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: .now + 86_400) ?? .now + 86_400
                hide(strains) { _ in .number(morning.timeIntervalSince1970) }
              }
              if strains.allSatisfy({ !$0.episode.isEmpty }) { Button("Until It Happens Again") { hide(strains) { .string($0.episode) } } }
            }
            .fixedSize()
          }
          .padding(16).frame(width: 300, alignment: .leading)
        }
    }
  }

  private func hide(_ strains: [Strain], _ rule: (Strain) -> JSON) {
    var fields = (try? JSON.parse(hidden))?.object ?? [:]
    for strain in strains { fields[strain.id] = rule(strain) }
    hidden = JSON.object(fields).serialized()
    isOpen = false
  }
}

/// Looks like the buttons in the window's toolbar, which share one piece of glass.
private struct BarButtonStyle: ButtonStyle {
  @Environment(\.appearsActive) private var isActive
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 15))
      .foregroundStyle(isActive ? .primary : .tertiary)
      .frame(width: 38, height: 36)
      .background(.primary.opacity(configuration.isPressed ? 0.14 : isHovered ? 0.07 : 0), in: .capsule)
      .contentShape(.capsule)
      .onHover { isHovered = $0 }
  }
}
