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
          ForEach([Panel.Kind.changes, .files, .terminal, .browser, .subagents], id: \.self) { kind in
            Button(kind.title, systemImage: kind.symbol) { model.show(Panel(kind, kind.isSingle ? "" : UUID().uuidString)) }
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
          ContentUnavailableView("Nothing Open", systemImage: "sidebar.right")
        }
      }
      // Whatever a tab has to show, the tabs stay at the top.
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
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
