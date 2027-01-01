import O2Core
import SwiftUI

/// The browser in the panel on the right: its tabs, its bar, and the page or what stands for it.
struct BrowserPanel: View {
  let panel: Panel
  @Environment(AppModel.self) private var model

  var body: some View {
    let store = BrowserStore.shared
    Group {
      if !BrowserStore.canShow(model) {
        ContentUnavailableView("No Thread Open", systemImage: "globe", description: Text("Open a thread to browse beside it."))
      } else if let tab = store.current(model) {
        VStack(spacing: 0) {
          if store.tabs(at: model.destination).count > 1 { TabStrip() }
          if tab.isAlone {
            ContentUnavailableView {
              Label("In Its Own Window", systemImage: "macwindow")
            } description: {
              Text(tab.label)
            } actions: {
              Button("Show Window") { PageWindow.show(tab, model) }
              Button("Bring Back") { PageWindow.close(tab) }
            }
          } else {
            PageColumn(tab: tab).id(tab.id)
          }
        }
      } else {
        Color.clear
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task(id: model.destination) {
      store.ensureTab(model)
      store.current(model)?.restore()
    }
    // A link from elsewhere in the app arrives as the panel's value.
    .onChange(of: panel.value, initial: true) { _, value in
      guard !value.isEmpty, BrowserStore.canShow(model) else { return }
      if let index = model.panels.open.firstIndex(where: { $0.id == panel.id }) { model.panels.open[index].value = "" }
      if let url = try? Address.normalize(value) { store.open(url, model) }
    }
  }
}

private struct TabStrip: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    let store = BrowserStore.shared
    let current = store.current(model)?.id
    HStack(spacing: 4) {
      ScrollView(.horizontal) {
        HStack(spacing: 2) {
          ForEach(store.tabs(at: model.destination)) { tab in
            HStack(spacing: 4) {
              Button {
                store.select(tab)
                tab.restore()
              } label: {
                HStack(spacing: 4) {
                  if tab.isPrivate { Image(systemName: "eyeglasses").imageScale(.small).accessibilityLabel("Private") }
                  Text(tab.label).lineLimit(1).frame(maxWidth: 140)
                }
              }
              .accessibilityAddTraits(tab.id == current ? .isSelected : [])
              .help(tab.url ?? "New Tab")
              Button("Close Page", systemImage: "xmark") { store.close(tab) }
                .labelStyle(.iconOnly).imageScale(.small).foregroundStyle(.secondary).opacity(tab.id == current ? 1 : 0.4)
            }
            .buttonStyle(.plain).fixedSize()
            .font(.callout)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.primary.opacity(tab.id == current ? 0.08 : 0), in: .rect(cornerRadius: 6))
          }
        }
      }
      .scrollIndicators(.never)
      Button("New Page", systemImage: "plus") {
        store.newTab(model)
        store.focusAddress()
      }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
    }
    .padding(.horizontal, 8).padding(.vertical, 4)
    Divider()
  }
}

/// One tab: its bar, the strips that apply, and the page.
struct PageColumn: View {
  let tab: Tab
  @Environment(AppModel.self) private var model
  @State private var zoomShown = false

  var body: some View {
    VStack(spacing: 0) {
      Toolbar(tab: tab)
      Divider()
      if let server = tab.server, tab.url != nil, tab.failure == nil { CarriedNote(tab: tab, server: server) }
      if tab.isFinding { FindBar(tab: tab) }
      if tab.viewport != nil, tab.url != nil { DeviceBar(tab: tab) }
      ZStack {
        // A window a page opened has no address until it goes somewhere.
        if tab.url == nil && tab.opener == nil {
          StartPage(tab: tab)
        } else {
          PageHost(
            tab: tab, model: model, generation: tab.viewGeneration, viewport: tab.viewport, zoom: tab.zoom, appearance: tab.appearance,
            isMarking: tab.marking != nil
          )
          .background(tab.viewport == nil ? AnyShapeStyle(.clear) : AnyShapeStyle(.quaternary))
          if let failure = tab.failure { FailureView(tab: tab, failure: failure) }
          if let prompt = tab.prompts.first { PromptCard(tab: tab, prompt: prompt).id(prompt.id) }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipped()
      .overlay(alignment: .topTrailing) {
        if zoomShown {
          Text(tab.zoom.formatted(.percent.precision(.fractionLength(0))))
            .font(.callout).monospacedDigit().padding(.horizontal, 10).padding(.vertical, 5)
            .glassEffect().padding(8)
        }
      }
      if let notice = tab.notice { NoticeRow(text: notice) { tab.notice = nil } }
      ForEach(tab.downloads) { DownloadRow(tab: tab, download: $0) }
      if let picker = tab.marking { PickBar(tab: tab, picker: picker) }
    }
    .task(id: tab.zoom) {
      // T3 shows the percentage for a moment after it changes.
      guard zoomShown || tab.zoom != BrowserSettings.shared.values.zoom else { return }
      zoomShown = true
      try? await Task.sleep(for: .seconds(1.5))
      if !Task.isCancelled { zoomShown = false }
    }
  }
}

private struct Toolbar: View {
  let tab: Tab
  @Environment(AppModel.self) private var model
  @State private var draft = ""
  @State private var isEditing = false

  var body: some View {
    HStack(spacing: 6) {
      Button("Back", systemImage: "chevron.backward") { tab.goBack() }
        .disabled(!tab.canGoBack && !(tab.failure != nil && tab.view?.url != nil))
      Button("Forward", systemImage: "chevron.forward") { tab.goForward() }.disabled(!tab.canGoForward)
      if tab.isLoading {
        Button("Stop", systemImage: "xmark") { tab.stop() }
      } else {
        Button("Reload", systemImage: "arrow.clockwise") { tab.reload() }.disabled(tab.url == nil)
      }
      Field(
        text: $draft, prompt: "Search or enter address", focus: BrowserStore.shared.addressRequests, onSubmit: { _ in submit() },
        onCancel: {
          draft = tab.url ?? ""
          tab.view?.window?.makeFirstResponder(tab.view)
        },
        onFocus: {
          isEditing = $0
          if !$0 { draft = tab.url ?? "" }
        }
      )
      .padding(.horizontal, 2)
      Toggle("Annotate Page", systemImage: "cursorarrow.rays", isOn: Binding { tab.marking != nil } set: { _ in Actions.annotate(model, tab) })
        .toggleStyle(.button)
        .disabled(tab.url == nil || tab.failure != nil || !Actions.canAttach(model))
        .help("Point at an element or draw a region, and add a note to your message")
      Button("Add Page Picture to Message", systemImage: "camera") { Actions.attachPicture(model, tab) }
        .disabled(tab.url == nil || tab.failure != nil || !Actions.canAttach(model))
        .help("Add Page Picture to Message")
      Button("Open in Default Browser", systemImage: "safari") { Actions.openExternally(tab) }.disabled(tab.url == nil)
        .help("Open in Default Browser")
      menu
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .padding(.horizontal, 8).padding(.vertical, 6)
    .overlay(alignment: .bottom) {
      if tab.isLoading {
        ProgressView(value: max(tab.progress, 0.05)).progressViewStyle(.linear).controlSize(.mini).offset(y: 3).accessibilityLabel("Loading")
      }
    }
    .onChange(of: tab.url, initial: true) { _, url in if !isEditing { draft = url ?? "" } }
  }

  private func submit() {
    guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    do {
      let url = try Address.resolve(draft, search: BrowserSettings.shared.values.searchTemplate)
      isEditing = false
      draft = url
      tab.open(url)
      tab.view?.window?.makeFirstResponder(tab.view)
    } catch {
      tab.notice = "Could not open this address. Enter an http or https URL."
    }
  }

  private var menu: some View {
    Menu("Page Options", systemImage: "ellipsis") {
      Button("Find on Page…", systemImage: "text.magnifyingglass") { Actions.find(tab) }.disabled(tab.url == nil)
      Button("Reload Ignoring Cache", systemImage: "arrow.clockwise.circle") { tab.reload(fromOrigin: true) }.disabled(tab.url == nil)
      Divider()
      Button("Copy Address", systemImage: "doc.on.doc") { Actions.copyAddress(tab) }.disabled(tab.url == nil)
      Button("Web Inspector", systemImage: "ladybug") { Actions.inspect(tab) }.disabled(tab.url == nil)
      Divider()
      Toggle("Device Size", systemImage: "iphone", isOn: Binding { tab.viewport != nil } set: { on in toggleDevice(on) })
      Picker("Appearance", systemImage: "circle.lefthalf.filled", selection: Binding { tab.appearance } set: { tab.appearance = $0 }) {
        ForEach(BrowserPreferences.Appearance.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.menu)
      Menu("Zoom: \(tab.zoom.formatted(.percent.precision(.fractionLength(0))))", systemImage: "plus.magnifyingglass") {
        Button("Zoom In") { Actions.zoom(tab, by: 1) }
        Button("Zoom Out") { Actions.zoom(tab, by: -1) }
        Button("Actual Size") { Actions.zoom(tab, by: 0) }
      }
      Divider()
      if !tab.isAlone {
        Button("Open in New Window", systemImage: "macwindow.badge.plus") { PageWindow.show(tab, model) }.disabled(tab.url == nil)
        Button("New Page", systemImage: "plus") {
          BrowserStore.shared.newTab(model)
          BrowserStore.shared.focusAddress()
        }
        Button("New Private Page", systemImage: "eyeglasses") {
          BrowserStore.shared.newTab(model, isPrivate: true)
          BrowserStore.shared.focusAddress()
        }
      }
      Button("Close Page", systemImage: "xmark") { BrowserStore.shared.close(tab) }
      Divider()
      Button("Clear Cookies", systemImage: "trash") {
        Task {
          await WebData.clear(.cookies)
          tab.reload()
        }
      }
      Button("Clear Cache", systemImage: "trash") { Task { await WebData.clear(.cache) } }
    }
    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
  }

  private func toggleDevice(_ on: Bool) {
    guard on else { return tab.viewport = nil }
    // Without a device of choice, the size the page has now, ready to change.
    let size = tab.view.map { CGSize(width: $0.frame.width / $0.pageZoom, height: $0.frame.height / $0.pageZoom) } ?? CGSize(width: 1024, height: 768)
    tab.viewport = BrowserSettings.shared.values.viewport ?? Viewport(width: Int(size.width), height: Int(size.height))
  }
}
