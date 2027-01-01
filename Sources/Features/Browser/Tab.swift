import AppKit
import O2Core
import Observation
import WebKit

/// The web view of a tab. Its type name is how shortcuts know the browser has the keyboard.
final class PageView: WKWebView {}

/// One page in the panel: what it shows, and what it asks.
@Observable final class Tab: NSObject, Identifiable {
  let id = UUID()
  /// Whose tabs these are.
  let place: Destination
  @ObservationIgnored weak var server: Server?
  let serverId: Server.ID?
  /// Recent pages are kept per project.
  let project: String
  @ObservationIgnored var opener: Tab.ID?
  /// What a private page's sites keep, gone with its last page. Recent pages leave it out.
  @ObservationIgnored var ownData: WKWebsiteDataStore?
  var isPrivate: Bool { ownData != nil }
  /// It has a window of its own.
  var isAlone = false
  /// The panel it came from was closed meanwhile.
  @ObservationIgnored var hasLostPanel = false

  /// The address as the thread's machine knows it. Nil until something is opened.
  private(set) var url: String?
  private(set) var title: String?
  private(set) var isLoading = false
  private(set) var progress = 0.0
  private(set) var canGoBack = false
  private(set) var canGoForward = false
  var failure: PageFailure?
  private(set) var prompts: [Prompt] = []
  private(set) var downloads: [PageDownload] = []
  /// Something that went wrong beside the page, such as a screenshot.
  var notice: String?

  var zoom: Double
  var viewport: Viewport?
  var appearance: BrowserPreferences.Appearance

  var isFinding = false
  var query = ""
  /// The match in view and how many there are. Nil before a search.
  private(set) var matches: (index: Int, count: Int)?
  @ObservationIgnored private(set) var searched = ""
  var marking: Marking?

  @ObservationIgnored private(set) var view: PageView?
  /// Goes up each time there is a new web view to put on screen.
  private(set) var viewGeneration = 0
  @ObservationIgnored private var observations: [NSKeyValueObservation] = []
  @ObservationIgnored private var loading: Task<Void, Never>?
  @ObservationIgnored private var pendingDownloads: [ObjectIdentifier: WKDownload] = [:]

  init(place: Destination, server: Server?, project: String, preferences: BrowserPreferences) {
    self.place = place
    self.server = server
    serverId = server?.id
    self.project = project
    zoom = preferences.zoom
    viewport = preferences.viewport
    appearance = preferences.appearance
  }

  var isBlank: Bool { url == nil && view?.url == nil }
  var label: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? url.flatMap { WebURL($0)?.host } ?? "New Tab" }

  // MARK: The web view

  private func makeView(_ configuration: WKWebViewConfiguration? = nil) -> PageView {
    if let view { return view }
    let configuration = configuration ?? {
      let configuration = WKWebViewConfiguration()
      configuration.websiteDataStore = ownData ?? WebData.store(for: server)
      configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
      // Adds Inspect Element to the page's own menu.
      configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
      // Sites turn away a browser that doesn't say which it is.
      configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
      return configuration
    }()
    let view = PageView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
    view.isInspectable = true
    // WebKit paints nothing in a window no screen shows, which is where a test run keeps it.
    let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    if AppModel.isStudio, view.responds(to: occlusion) { view.perform(occlusion, with: nil) }
    view.allowsBackForwardNavigationGestures = true
    view.navigationDelegate = self
    view.uiDelegate = self
    func follow<Value>(_ path: KeyPath<PageView, Value>, _ change: @escaping @MainActor (Tab, PageView) -> Void) {
      observations.append(view.observe(path) { [weak self] view, _ in
        MainActor.assumeIsolated { if let self { change(self, view) } }
      })
    }
    follow(\.title) { tab, view in
      guard let title = view.title, !title.isEmpty, tab.failure == nil else { return }
      tab.title = title
      if let url = tab.url, !tab.isPrivate { History.shared.setTitle(title, of: url, project: tab.project) }
    }
    follow(\.url) { tab, view in
      if let url = view.url, url.scheme != "about" { tab.url = tab.logical(url) }
    }
    follow(\.isLoading) { tab, view in tab.isLoading = view.isLoading }
    follow(\.estimatedProgress) { tab, view in tab.progress = view.estimatedProgress }
    follow(\.canGoBack) { tab, view in tab.canGoBack = view.canGoBack }
    follow(\.canGoForward) { tab, view in tab.canGoForward = view.canGoForward }
    self.view = view
    viewGeneration += 1
    return view
  }

  /// Lets go of the web view and keeps the address, so a closed panel plays and runs nothing.
  func release() {
    loading?.cancel()
    cancelPrompts()
    endMarking()
    for download in pendingDownloads.values { download.cancel { _ in } }
    pendingDownloads = [:]
    observations = []
    view?.stopLoading()
    view?.navigationDelegate = nil
    view?.uiDelegate = nil
    view?.removeFromSuperview()
    view = nil
    isLoading = false
    canGoBack = false
    canGoForward = false
    matches = nil
    isFinding = false
  }

  /// Brings a released tab back.
  func restore() {
    hasLostPanel = false
    if view == nil, let url { open(url) }
  }

  // MARK: Going places

  private func logical(_ url: URL) -> String { Forwards.shared.logical(url.absoluteString, on: serverId) }

  func open(_ address: String) {
    url = address
    failure = nil
    notice = nil
    let view = makeView()
    loading?.cancel()
    guard let parsed = WebURL(address) else { return fail(address, .unreachable("This is not an address the browser can open")) }
    isLoading = true
    loading = Task {
      do {
        let target = try await Forwards.shared.address(for: parsed, on: server)
        guard !Task.isCancelled, let target = URL(string: target.href) else { return }
        view.load(URLRequest(url: target))
      } catch {
        guard !Task.isCancelled else { return }
        isLoading = false
        // The machine's own address works when its server listens beyond localhost.
        var direct = parsed
        direct.hostname = server?.address ?? ""
        fail(address, .notCarried(error.localizedDescription, direct: server.map { Hosts.isPrivate($0.address) } == true ? direct.href : nil))
      }
    }
  }

  private func fail(_ address: String, _ kind: PageFailure.Kind) {
    url = address
    title = nil
    failure = PageFailure(url: address, kind: kind)
    endMarking()
  }

  func reload(fromOrigin: Bool = false) {
    guard let url else { return }
    // After a crash WebKit still has the page's history, which loading it anew would add to.
    if case .crashed = failure?.kind, let view, view.url != nil {
      failure = nil
      view.reload()
      return
    }
    if failure != nil || view?.url == nil { return open(url) }
    if fromOrigin { view?.reloadFromOrigin() } else { view?.reload() }
  }

  func stop() {
    loading?.cancel()
    view?.stopLoading()
    isLoading = false
  }

  func goBack() {
    // After a failed load the page before is still there.
    if failure != nil, let current = view?.url {
      failure = nil
      url = logical(current)
      title = view?.title
    } else {
      view?.goBack()
    }
  }

  func goForward() { view?.goForward() }

  // MARK: Finding

  func find(backwards: Bool = false) async {
    guard let view, !query.isEmpty else {
      matches = nil
      searched = ""
      _ = try? await view?.callAsyncJavaScript("window.getSelection().removeAllRanges()", contentWorld: PageScript.world)
      return
    }
    let configuration = WKFindConfiguration()
    configuration.backwards = backwards
    let wanted = query
    // A new query is looked for from where the last match began, so typing on does not skip ahead.
    if wanted != searched {
      searched = wanted
      _ = try? await view.callAsyncJavaScript(
        "const selection = window.getSelection(); if (selection.rangeCount) selection.collapseToStart()", contentWorld: PageScript.world)
    }
    let found = try? await view.find(wanted, configuration: configuration)
    let answer = try? await view.callAsyncJavaScript(PageScript.count, arguments: ["query": wanted], contentWorld: PageScript.world) as? [String: Any]
    guard wanted == query else { return }
    let count = answer?["count"] as? Int ?? 0
    matches = found?.matchFound == true ? (max(answer?["index"] as? Int ?? 1, 1), max(count, 1)) : (0, 0)
  }

  func endFinding() {
    isFinding = false
    matches = nil
    searched = ""
    Task { _ = try? await view?.callAsyncJavaScript("window.getSelection().removeAllRanges()", contentWorld: PageScript.world) }
  }

  // MARK: Pictures

  /// The page as shown, or a part of it given in the view's points.
  func picture(of rect: CGRect? = nil) async throws -> Data {
    guard let view else { throw CocoaError(.fileNoSuchFile) }
    let configuration = WKSnapshotConfiguration()
    if let rect { configuration.rect = rect }
    let image = try await view.takeSnapshot(configuration: configuration)
    guard let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    return data
  }

  func endMarking() {
    marking?.end()
    marking = nil
  }

  // MARK: Asking

  private func ask(_ kind: Prompt.Kind, from host: String) async -> (accepted: Bool, first: String, second: String) {
    await withCheckedContinuation { continuation in
      var isAnswered = false
      prompts.append(Prompt(kind: kind, host: host) { accepted, first, second in
        if isAnswered { return }
        isAnswered = true
        continuation.resume(returning: (accepted, first, second))
      })
    }
  }

  func answer(_ prompt: Prompt, _ accepted: Bool, _ first: String = "", _ second: String = "") {
    prompts.removeAll { $0.id == prompt.id }
    prompt.answer(accepted, first, second)
  }

  /// A page is owed an answer to everything it asked, also when it is left.
  private func cancelPrompts() {
    let waiting = prompts
    prompts = []
    for prompt in waiting { prompt.answer(false, "", "") }
  }

  func dismiss(_ download: PageDownload) {
    pendingDownloads.removeValue(forKey: download.id)?.cancel { _ in }
    downloads.removeAll { $0.id == download.id }
  }

  private func finish(_ download: WKDownload, _ state: PageDownload.State) {
    pendingDownloads[ObjectIdentifier(download)] = nil
    if let index = downloads.firstIndex(where: { $0.id == ObjectIdentifier(download) }) { downloads[index].state = state }
  }

  private static func host(_ origin: WKSecurityOrigin) -> String { origin.port == 0 ? origin.host : "\(origin.host):\(origin.port)" }
}

// MARK: - Loading

extension Tab: WKNavigationDelegate {
  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let target = action.request.url else { return .allow }
    let scheme = target.scheme?.lowercased() ?? ""
    if !["http", "https", "about", "data", "blob"].contains(scheme) {
      // Another app is opened only for a link the person followed, and only after asking.
      if action.navigationType == .linkActivated, scheme != "file", scheme != "javascript" {
        Task {
          if await ask(.openApp(target), from: url.flatMap { WebURL($0)?.host } ?? "This page").accepted, !AppModel.isStudio {
            NSWorkspace.shared.open(target)
          }
        }
      }
      return .cancel
    }
    if action.shouldPerformDownload { return .download }
    guard scheme == "http" || scheme == "https" else { return .allow }
    if action.navigationType == .linkActivated, action.modifierFlags.contains(.command) {
      BrowserStore.shared.openBehind(logical(target), from: self)
      return .cancel
    }
    // A link to localhost on another machine names that machine's, not this Mac's.
    if action.targetFrame?.isMainFrame == true, let server, let parsed = WebURL(target.absoluteString),
      Forwards.shared.needsCarrying(parsed, on: server)
    {
      open(logical(target))
      return .cancel
    }
    return .allow
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
    let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased()
    if response.isForMainFrame, !response.canShowMIMEType || disposition?.hasPrefix("attachment") == true { return .download }
    return .allow
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    failure = nil
    cancelPrompts()
    endMarking()
    matches = nil
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    notice = nil
    title = webView.title
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard failure == nil, let shown = webView.url, ["http", "https"].contains(shown.scheme ?? "") else { return }
    if !isPrivate { History.shared.visit(logical(shown), project: project, title: webView.title) }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(webView, error as NSError) }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(webView, error as NSError) }

  private func failed(_ webView: WKWebView, _ error: NSError) {
    guard let message = PageFailure.message(for: error) else { return }
    let target = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
    let address = target.map(logical) ?? url ?? ""
    if let reason = PageFailure.certificateReason(for: error), let trust = error.userInfo[NSURLErrorFailingURLPeerTrustErrorKey],
      CFGetTypeID(trust as CFTypeRef) == SecTrustGetTypeID(), let info = Certificates.info(trust as! SecTrust)
    {
      return fail(address, .certificate(info, reason))
    }
    fail(address, .unreachable(message))
  }

  /// Trusts the certificate of the failed page from now on and loads it.
  func trustCertificate() {
    guard case .certificate(let info, _) = failure?.kind, let url, let parsed = WebURL(url) else { return }
    Certificates.remember(info, at: "\(parsed.hostname):\(parsed.effectivePort)")
    open(url)
  }

  func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    let space = challenge.protectionSpace
    switch space.authenticationMethod {
    case NSURLAuthenticationMethodServerTrust:
      // A carried port answers under another number here, so the address as known there decides.
      let here = "http://\(space.host.contains(":") ? "[\(space.host)]" : space.host):\(space.port)"
      let there = WebURL(Forwards.shared.logical(here, on: serverId))?.effectivePort ?? space.port
      if let trust = space.serverTrust, Certificates.isTrusted(trust, at: "\(space.host):\(there)") { return (.useCredential, URLCredential(trust: trust)) }
      return (.performDefaultHandling, nil)
    case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodDefault:
      let answer = await ask(.signIn(isRetry: challenge.previousFailureCount > 0), from: "\(space.host):\(space.port)")
      guard answer.accepted else { return (.cancelAuthenticationChallenge, nil) }
      return (.useCredential, URLCredential(user: answer.first, password: answer.second, persistence: .forSession))
    case NSURLAuthenticationMethodClientCertificate:
      // The system would open a window to pick one.
      return (AppModel.isStudio ? .rejectProtectionSpace : .performDefaultHandling, nil)
    default:
      return (.performDefaultHandling, nil)
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    cancelPrompts()
    isLoading = false
    if let url { fail(url, .crashed) }
  }

  func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { begin(download) }
  func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { begin(download) }

  private func begin(_ download: WKDownload) {
    pendingDownloads[ObjectIdentifier(download)] = download
    download.delegate = self
    isLoading = false
  }
}

extension Tab: WKDownloadDelegate {
  func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
    // A test run leaves the person's Downloads folder alone.
    let folder = AppModel.isStudio ? URL.temporaryDirectory.appending(path: "o2code-studio-downloads") : URL.downloadsDirectory
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = PageDownload.destination(for: suggestedFilename, in: folder) { FileManager.default.fileExists(atPath: $0.path) }
    let host = response.url.flatMap { WebURL(logical($0))?.host } ?? ""
    downloads.append(PageDownload(id: ObjectIdentifier(download), name: file.lastPathComponent, host: host, file: file))
    return file
  }

  func downloadDidFinish(_ download: WKDownload) { finish(download, .done) }
  func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { finish(download, .failed(error.localizedDescription)) }
}

// MARK: - What a page asks

extension Tab: WKUIDelegate {
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
    let scheme = action.request.url?.scheme?.lowercased() ?? ""
    guard action.targetFrame == nil, ["http", "https", "about", ""].contains(scheme) else { return nil }
    // A sign-in window talks back to the page that opened it, so it must use what WebKit gives.
    let child = BrowserStore.shared.child(of: self, isBehind: action.modifierFlags.contains(.command))
    return child.makeView(configuration)
  }

  func webViewDidClose(_ webView: WKWebView) { BrowserStore.shared.close(self) }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
    _ = await ask(.alert(message), from: Self.host(frame.securityOrigin))
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
    await ask(.confirm(message), from: Self.host(frame.securityOrigin)).accepted
  }

  func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
    let answer = await ask(.question(prompt, initial: defaultText ?? ""), from: Self.host(frame.securityOrigin))
    return answer.accepted ? answer.first : nil
  }

  func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
    // A test run opens no panel.
    guard !AppModel.isStudio, let window = webView.window else {
      print("browser: a file was asked for")
      return nil
    }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
  }

  func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
    let devices = switch type {
    case .camera: ["camera"]
    case .microphone: ["microphone"]
    default: ["camera", "microphone"]
    }
    // Without its reason in Info.plist, macOS ends an app that reaches for the device.
    let reasons = devices.map { $0 == "camera" ? "NSCameraUsageDescription" : "NSMicrophoneUsageDescription" }
    guard reasons.allSatisfy({ Bundle.main.object(forInfoDictionaryKey: $0) != nil }) || AppModel.isStudio else {
      notice = "o2code can’t use the \(devices.joined(separator: " or ")) yet. Open this page in your default browser."
      return .deny
    }
    let answer = await ask(.permission("use your \(devices.joined(separator: " and "))"), from: Self.host(origin))
    // A test run must not make macOS ask.
    return answer.accepted && !AppModel.isStudio ? .grant : .deny
  }
}
