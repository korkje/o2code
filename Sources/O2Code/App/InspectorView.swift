import O2Core
import SwiftUI
import T3Kit

/// The panel on the right. Each tab belongs to a feature.
struct InspectorView: View {
  /// Over a narrow window there is nothing to gain.
  var canMaximize = true
  @Environment(AppModel.self) private var model
  @State private var hovered: Panel.ID?
  @State private var widths: [Panel.ID: Double] = [:]
  @State private var moving: Move?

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
        if canMaximize {
          let isLarge = model.panels.isMaximized
          Button(isLarge ? "Restore Size" : "Maximize", systemImage: isLarge ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
            withAnimation(.snappy(duration: 0.25)) { model.panels.isMaximized.toggle() }
          }
          .labelStyle(.iconOnly).buttonStyle(.borderless).help(isLarge ? "Restore the panel’s size" : "Maximize the panel")
        }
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
    let keep = Extensions.app.panelPreview[panel.kind]?(panel, model)
    return HStack(spacing: 5) {
      Button { model.panels.selectedId = panel.id } label: {
        Label { Text(panel.title).italic(keep != nil) } icon: { icon(panel) }.lineLimit(1).frame(maxWidth: 160)
      }
      .accessibilityAddTraits(isSelected ? .isSelected : []).accessibilityValue(keep == nil ? "" : "Preview")
      Button("Close Tab", systemImage: "xmark") { model.askToClose(panel) }
        .labelStyle(.iconOnly).imageScale(.small).foregroundStyle(.secondary).opacity(isSelected || hovered == panel.id ? 1 : 0)
    }
    .buttonStyle(.plain).fixedSize()
    .padding(.horizontal, 10).padding(.vertical, 5)
    .background(.primary.opacity(isSelected ? 0.1 : hovered == panel.id ? 0.05 : 0), in: .capsule)
    .contentShape(.capsule)
    .onHover { if $0 { hovered = panel.id } else if hovered == panel.id { hovered = nil } }
    .onGeometryChange(for: Double.self) { $0.size.width } action: { widths[panel.id] = $0 }
    .offset(x: moving?.id == panel.id ? moving?.offset ?? 0 : 0).zIndex(moving?.id == panel.id ? 1 : 0)
    .simultaneousGesture(TapGesture(count: 2).onEnded { keep?() })
    .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global).onChanged { drag(panel.id, by: $0.translation.width) }.onEnded { _ in
      withAnimation(.snappy(duration: 0.2)) { moving = nil }
    })
    .overlay { MiddleClick { model.askToClose(panel) } }
    .contextMenu { menu(panel, keep) }
  }

  /// A tab of agents says when one is at work or waits for an answer.
  @ViewBuilder private func icon(_ panel: Panel) -> some View {
    let agents: [ThreadSummary] =
      switch panel.kind {
      case .subagents: model.selectedThread.map { model.children(of: $0.ref, areSideChats: false) } ?? []
      case .thread: model.server.flatMap { $0.shell.threads[panel.value] }.map { [$0] } ?? []
      default: []
      }
    if agents.contains(where: { [.approval, .question].contains($0.status) }) {
      Image(systemName: panel.kind.symbol).foregroundStyle(.orange).accessibilityLabel("Needs you")
    } else if agents.contains(where: { [.working, .waiting].contains($0.status) }) {
      ProgressView().controlSize(.mini).accessibilityLabel("Working")
    } else {
      Image(systemName: panel.kind.symbol)
    }
  }

  @ViewBuilder private func menu(_ panel: Panel, _ keep: (() -> Void)?) -> some View {
    let open = model.panels.open
    let place = open.firstIndex(of: panel) ?? 0
    if let keep {
      Button("Keep Open", systemImage: "pin", action: keep)
      Divider()
    }
    Button("Close Tab", systemImage: "xmark") { model.askToClose(panel) }
    Button("Close Other Tabs") { close(open.filter { $0.id != panel.id }) }.disabled(open.count < 2)
    Button("Close Tabs to the Right") { close(Array(open[(place + 1)...])) }.disabled(place >= open.count - 1)
    Button("Close All Tabs") { close(open) }
  }

  /// Those that end something when they close are asked about, and stay until then.
  private func close(_ panels: [Panel]) { for panel in panels { model.askToClose(panel) } }

  /// The tab stays under the pointer, and the others make room.
  private func drag(_ id: Panel.ID, by distance: Double) {
    var move = moving?.id == id ? moving! : Move(id: id)
    move.offset = distance - move.passed
    let open = model.panels.open
    if let place = open.firstIndex(where: { $0.id == id }) {
      let side = move.offset > 0 ? 1 : -1
      if let next = open[safe: place + side], let width = widths[next.id], abs(move.offset) > width / 2 + 4 {
        move.passed += Double(side) * (width + 4)
        move.offset = distance - move.passed
        withAnimation(.snappy(duration: 0.2)) { model.panels.open.swapAt(place, place + side) }
      }
    }
    moving = move
  }

  private struct Move {
    let id: Panel.ID
    var offset = 0.0
    /// The room that the tabs it went past gave up.
    var passed = 0.0
  }
}

/// Takes clicks of the middle button, and leaves all others to what is below.
private struct MiddleClick: NSViewRepresentable {
  let act: () -> Void

  final class Catcher: NSView {
    var act: () -> Void = {}
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let event = NSApp.currentEvent, event.type == .otherMouseDown || event.type == .otherMouseUp, event.buttonNumber == 2 else { return nil }
      return super.hitTest(point)
    }
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { act() } }
  }

  func makeNSView(context: Context) -> Catcher { Catcher() }
  func updateNSView(_ view: Catcher, context: Context) { view.act = act }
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
