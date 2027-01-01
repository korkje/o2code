import O2Core
import SwiftUI

/// The panel on the right. Each tab belongs to a feature.
struct InspectorView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        ScrollViewReader { tabs in
          ScrollView(.horizontal) {
            HStack(spacing: 4) { ForEach(model.panels.open) { tab($0) } }
          }
          .scrollIndicators(.never)
          .onGeometryChange(for: Double.self) { $0.size.width } action: { _ in reveal(tabs) }
          .onChange(of: [model.panels.selectedId, model.panels.selected?.title]) { reveal(tabs) }
        }
        Menu("New Tab", systemImage: "plus") {
          ForEach(offers) { offer in
            Button(offer.title, systemImage: offer.symbol, action: offer.open).disabled(offer.obstacle != nil)
          }
        }
        .labelStyle(.iconOnly).menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize()
      }
      .padding(.horizontal, 10).padding(.vertical, 8)
      Divider()
      Group {
        if let panel = model.panels.selected {
          if let view = Extensions.app.panels[panel.kind] { view(panel).id(panel.id) } else { NotBuiltYet(panel.kind.title, symbol: panel.kind.symbol) }
        } else {
          launcher
        }
      }
      // Whatever a tab has to show, the tabs stay at the top.
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private struct Offer: Identifiable {
    let kind: Panel.Kind
    var title: String
    /// Why it cannot be opened here.
    var obstacle: String?
    var open: () -> Void
    var id: String { title }
    var symbol: String { kind.symbol }
  }

  /// What can be opened, in T3's order.
  private var offers: [Offer] {
    let thread = model.selectedThread
    let inFolder = model.folder == nil ? "This needs a project" : nil
    func plain(_ kind: Panel.Kind, _ obstacle: String?) -> Offer {
      Offer(kind: kind, title: kind.title, obstacle: obstacle) { model.show(Panel(kind, kind.isSingle ? "" : UUID().uuidString)) }
    }
    var offers = [
      plain(.browser, nil), plain(.terminal, inFolder), plain(.files, inFolder),
      plain(.changes, inFolder ?? (thread.map(model.hasRepository) ?? model.hasGit ? nil : "The project has no Git repository")),
      Offer(kind: .pullRequest, title: "Pull Request", obstacle: thread?.pullRequests.isEmpty == false ? nil : "No pull request is linked to this thread") {
        if let request = thread?.pullRequests.first, let url = URL(string: request.url) { model.open(link: url) }
      },
    ]
    if let thread, !thread.isChild {
      offers.append(plain(.subagents, nil))
      offers.append(Offer(kind: .thread, title: "Side Chat", obstacle: nil) { model.startSideChat() })
    }
    return offers
  }

  /// With no tabs open, what there is to open.
  private var launcher: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("Open a Panel").font(.headline).padding(.horizontal, 10).padding(.bottom, 6)
      ForEach(offers) { offer in
        Button(action: offer.open) {
          HStack(spacing: 10) {
            Image(systemName: offer.symbol).frame(width: 20).foregroundStyle(.secondary)
            Text(offer.title)
            Spacer(minLength: 8)
            if let obstacle = offer.obstacle { Text(obstacle).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
          }
          .contentShape(.rect)
        }
        .buttonStyle(LauncherStyle()).disabled(offer.obstacle != nil)
      }
    }
    .frame(maxWidth: 380).padding(20)
  }

  /// A moment later, when a tab that is new or has a new name has its place.
  private func reveal(_ tabs: ScrollViewProxy) {
    DispatchQueue.main.async { if let id = model.panels.selectedId { tabs.scrollTo(id) } }
  }

  private func tab(_ panel: Panel) -> some View {
    let isSelected = panel.id == model.panels.selectedId
    return HStack(spacing: 5) {
      Button { model.panels.selectedId = panel.id } label: {
        Label(panel.title, systemImage: panel.kind.symbol).lineLimit(1).frame(maxWidth: 160)
      }
      .accessibilityAddTraits(isSelected ? .isSelected : [])
      Button("Close Tab", systemImage: "xmark") { model.askToClose(panel) }
        .labelStyle(.iconOnly).imageScale(.small).foregroundStyle(.secondary).opacity(isSelected ? 1 : 0)
    }
    .buttonStyle(.plain).fixedSize()
    .padding(.horizontal, 10).padding(.vertical, 5)
    .background(.primary.opacity(isSelected ? 0.1 : 0), in: .capsule)
  }
}

private struct LauncherStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.padding(.horizontal, 10).padding(.vertical, 8).opacity(isEnabled ? 1 : 0.5)
      .background(.primary.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.12 : isHovered ? 0.07 : 0), in: .rect(cornerRadius: 9))
      .onHover { isHovered = $0 }
  }
}
