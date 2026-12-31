import AppKit
import O2Core
import SwiftUI
import T3Kit

/// A visual reply in a thread: the page `html_render` published.
@Observable final class Visual {
  let reference: Render.Reference
  let thread: ThreadModel
  @ObservationIgnored weak var item: InlineItem?
  private(set) var page: Page?
  private(set) var error: String?
  /// The page has said how tall it is, or has loaded without saying.
  private(set) var isShown = false
  @ObservationIgnored private var follower = Render.HeightFollower()
  @ObservationIgnored private var content: Double?
  @ObservationIgnored private var width = Double(Render.column)
  @ObservationIgnored private var isLoading = false
  @ObservationIgnored private var isDark = false

  init(_ reference: Render.Reference, in thread: ThreadModel) {
    self.reference = reference
    self.thread = thread
  }

  private var environment: String { Visuals.server(thread)?.environmentId ?? thread.id.server }
  private var remembered: Double? { Heights.get(Heights.name(environment, reference.attachmentId, width)) }

  var height: Double { Render.fitHeight(reference, width: width, content: content ?? remembered) }

  private func resize() {
    if let item, item.height != height { item.height = height }
  }

  func fit(width: Double) {
    guard width > 0, width != self.width else { return }
    self.width = width
    resize()
  }

  private var resource: JSON {
    [
      "_tag": "attachment", "attachmentId": .string(reference.attachmentId), "fileName": .string(Render.fileName(reference.title)),
      "mimeType": "text/html", "disposition": "inline",
    ]
  }

  private func address(isDark: Bool, fullscreen: Bool) async throws -> URL {
    var url = try await Visuals.asset(resource, for: thread).url
    if fullscreen { url.append(queryItems: [URLQueryItem(name: "t3-fullscreen", value: "")]) }
    let fragment = Theme.current(dark: isDark).fragment + "&t3-inert-links" + (fullscreen ? "" : "&t3-contain-scroll")
    return URL(string: url.absoluteString + fragment) ?? url
  }

  func load(isDark: Bool) async {
    self.isDark = isDark
    guard page == nil, !isLoading else { return }
    isLoading = true
    defer { isLoading = false }
    error = nil
    do {
      let url = try await address(isDark: isDark, fullscreen: false)
      let page = makePage(url)
      page.failed = { [weak self] reason in
        self?.error = reason
        self?.unload()
      }
      page.message = { [weak self, weak page] message, active, focused in
        if let self, let page { self.receive(message, active: active, focused: focused, from: page) }
      }
      self.page = page
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func makePage(_ url: URL) -> Page {
    let page = Page(url: url, frame: .visual, title: reference.title, isDark: isDark)
    page.web.items = { [weak self] in self?.menu ?? [] }
    return page
  }

  /// Lets go of a page far out of sight. Its height is kept, so nothing moves.
  func unload() {
    page?.close()
    page = nil
    isShown = false
    follower = Render.HeightFollower()
  }

  func retry(isDark: Bool) {
    error = nil
    Task { await load(isDark: isDark) }
  }

  func adopt(isDark: Bool) {
    guard self.isDark != isDark else { return }
    self.isDark = isDark
    page?.setDark(isDark)
    page?.post(Theme.current(dark: isDark).message)
  }

  private func receive(_ message: JSON, active: Bool, focused: Bool, from page: Page) {
    if message["t3"]?.string == "loaded" {
      isShown = true
      // In case the appearance changed while it loaded.
      page.post(Theme.current(dark: isDark).message)
    } else if let size = Render.contentSize(message) {
      guard page === self.page else { return }
      isShown = true
      content = follower.follow(size.height, now: ProcessInfo.processInfo.systemUptime * 1000)
      Heights.remember(Heights.name(environment, reference.attachmentId, size.width.map(Double.init) ?? width), size.height)
      resize()
    } else {
      act(message, active: active, focused: focused, from: page)
    }
  }

  /// What a page may ask for, and only while the person is using it.
  private func act(_ message: JSON, active: Bool, focused: Bool, from page: Page) {
    if focused, Render.isEscape(message) { return Viewer.close() }
    guard active else { return }
    if let link = Render.link(message) {
      Visuals.open(link.url, outside: link.metaKey || link.ctrlKey)
      page.post(["jsonrpc": "2.0", "id": link.id, "result": [:]])
    } else if let found = Render.images(message) {
      Viewer.images(found.images, at: found.index)
    }
  }

  // MARK: What a person can do with it

  private var menu: [NSMenuItem] {
    [
      ActionItem.make("Open Larger", "arrow.up.left.and.arrow.down.right") { [weak self] in self?.expand() },
      ActionItem.make("Open in Browser", "safari") { [weak self] in self?.openInBrowser() },
      ActionItem.make("Save…", "square.and.arrow.down") { [weak self] in self?.save() },
    ]
  }

  func expand() {
    Task { [self] in
      do {
        let url = try await address(isDark: isDark, fullscreen: true)
        let page = makePage(url)
        page.web.items = { [] }
        page.message = { [weak self, weak page] message, active, focused in
          if let self, let page { self.act(message, active: active, focused: focused, from: page) }
        }
        Viewer.show(reference.title, PageViewer(page: page, visual: self)) { page.close() }
      } catch {
        Visuals.app?.problem = error.localizedDescription
      }
    }
  }

  func openInBrowser() {
    Task {
      do {
        let url = try await Visuals.asset(resource, for: thread).url
        Visuals.open(url.absoluteString, outside: true)
      } catch {
        Visuals.app?.problem = error.localizedDescription
      }
    }
  }

  func save() {
    let window = page?.web.window
    Task {
      do {
        let url = try await Visuals.asset(resource, for: thread).url
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Refusal("The server no longer has this page.") }
        Saving.save(data, as: Render.fileName(reference.title), over: Viewer.current?.window ?? window)
      } catch {
        Visuals.app?.problem = error.localizedDescription
      }
    }
  }
}

struct VisualView: View {
  let visual: Visual
  @Environment(\.colorScheme) private var scheme
  @State private var distance = Double.infinity
  @State private var isPointedAt = false
  @FocusState private var focusedTool: Int?

  private var isDark: Bool { scheme == .dark }

  var body: some View {
    ZStack {
      if let page = visual.page {
        WebHolder(web: page.web).opacity(visual.isShown ? 1 : 0)
      }
      if let error = visual.error {
        VStack(spacing: 6) {
          Text("Couldn’t load “\(visual.reference.title)”. \(error)").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
          Button("Try Again") { visual.retry(isDark: isDark) }.controlSize(.small)
        }
      } else if !visual.isShown {
        ProgressView().controlSize(.small).accessibilityLabel("Loading \(visual.reference.title)")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .overlay(alignment: .topTrailing) { if visual.page != nil { tools } }
    .onHover { isPointedAt = $0 }
    .onGeometryChange(for: CGFloat.self, of: \.size.width) { visual.fit(width: $0) }
    .background(Near { distance = $0 })
    .onChange(of: distance) {
      if distance <= 0.75 { load() } else if distance > 3 { visual.unload() }
    }
    .onChange(of: scheme) { visual.adopt(isDark: isDark) }
    // A page that could not load tries again once the server is back.
    .onChange(of: Visuals.server(visual.thread)?.status) {
      if visual.error != nil, Visuals.server(visual.thread)?.status == .online, distance <= 0.75 { visual.retry(isDark: isDark) }
    }
    .onDisappear { visual.unload() }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(visual.reference.title)
    // The buttons are unseen until pointed at, which VoiceOver does not do.
    .accessibilityAction(named: "Open Larger") { visual.expand() }
    .accessibilityAction(named: "Open in Browser") { visual.openInBrowser() }
    .accessibilityAction(named: "Save") { visual.save() }
  }

  private func load() {
    if visual.error == nil { Task { await visual.load(isDark: isDark) } }
  }

  private var tools: some View {
    HStack(spacing: 10) {
      Button("Open Larger", systemImage: "arrow.up.left.and.arrow.down.right") { visual.expand() }.help("Open larger").focused($focusedTool, equals: 0)
      Button("Open in Browser", systemImage: "safari") { visual.openInBrowser() }.help("Open in browser").focused($focusedTool, equals: 1)
      Button("Save…", systemImage: "square.and.arrow.down") { visual.save() }.help("Save the page").focused($focusedTool, equals: 2)
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .glassEffect()
    .padding(6)
    .opacity(isPointedAt || focusedTool != nil ? 1 : 0)
  }
}

/// The page in the larger window, where it scrolls by itself and zooms by reflowing.
private struct PageViewer: View {
  let page: Page
  let visual: Visual
  @Environment(\.colorScheme) private var scheme
  @State private var zoom = 1.0

  var body: some View {
    WebHolder(web: page.web)
      // The widest the server measures a page; wider and it stretches badly.
      .frame(maxWidth: 1144)
      .frame(maxWidth: .infinity)
      .padding(16)
      .overlay(alignment: .bottom) {
        ViewerBar(zoom: $zoom, range: 0.5...2) {
          Divider().frame(height: 14)
          Button("Open in Browser", systemImage: "safari") { visual.openInBrowser() }.help("Open in browser")
          Button("Save…", systemImage: "square.and.arrow.down") { visual.save() }.help("Save the page")
        }
      }
      .onChange(of: zoom) { page.web.pageZoom = zoom }
      .onChange(of: scheme) {
        page.setDark(scheme == .dark)
        page.post(Theme.current(dark: scheme == .dark).message)
      }
  }
}
