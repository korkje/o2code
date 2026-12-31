import AppKit
import O2Core
import SwiftUI
import T3Kit
import WebKit

/// What an agent or a workflow attached to a pull request (T3's PullRequestArtifactsTab).
nonisolated enum Artifact {
  /// The artifacts page on the host; nil where T3 shows no tab. Only github.com has one.
  static func page(_ detail: JSON) -> URL? {
    var url = detail.text("url")
    guard detail["capabilities"]?.has("artifacts") == true, detail.text("provider") == "github", url.hasPrefix("https://github.com/")
    else { return nil }
    while url.hasSuffix("/") { url.removeLast() }
    return URL(string: url + "/artifacts")
  }

  /// Every address on the network. A rule's pattern has no "or", so there is one for each scheme.
  static let rules = "[" + ["^http", "^ws", "^ftp"].map {
    #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"#
  }.joined(separator: ",") + "]"

  static let policy = [
    "default-src 'none'",
    "script-src 'unsafe-inline'",
    "style-src 'unsafe-inline'",
    "img-src data: blob:",
    "font-src data:",
    "worker-src 'none'",
    "form-action 'none'",
    "base-uri 'none'",
  ].joined(separator: "; ")

  /// The page a preview loads: the artifact in a frame without an origin, under a policy that lets
  /// nothing in or out (T3's pullRequestArtifactDocument). The frame is white, as T3's web view of it
  /// is, so a page that sets no colours stays readable in dark mode.
  static func document(_ html: String) -> String {
    // By scalar, so a combining mark after a quote cannot carry it past the escape.
    var escaped = String.UnicodeScalarView()
    for scalar in html.unicodeScalars {
      switch scalar {
      case "&": escaped.append(contentsOf: "&amp;".unicodeScalars)
      case "<": escaped.append(contentsOf: "&lt;".unicodeScalars)
      case "\"": escaped.append(contentsOf: "&quot;".unicodeScalars)
      default: escaped.append(scalar)
      }
    }
    return "<!doctype html><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
      + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><meta name=\"color-scheme\" content=\"light dark\">"
      + "<body style=\"margin:0\"><iframe sandbox=\"allow-scripts\" referrerpolicy=\"no-referrer\" srcdoc=\"\(String(escaped))\""
      + " style=\"display:block;width:100%;height:100dvh;border:0;background:#fff\"></iframe>"
  }

  /// Whether the web view may go there. The page is loaded once, and after that only the frame's own
  /// document and blank ones are allowed, so nothing leaves and no other program opens.
  static func allows(_ url: URL?, mainFrame: Bool, first: Bool) -> Bool {
    let address = url?.absoluteString
    return mainFrame ? first && address == "about:blank" : address == "about:srcdoc" || address == "about:blank"
  }
}

/// Where the tab stands, for one commit.
struct ArtifactPlace: Equatable {
  var head: String?
  var page = 1
  var open: Int?
}

private struct ReadKey: Equatable {
  var head: String?
  var page: Int
  var revision: Int
  var retry: Int
  var connection: ObjectIdentifier?
}

struct Artifacts: View {
  @Environment(Review.self) private var review
  let host: URL
  @State private var data: JSON?
  /// The page and commit the data is of; a refresh of the same ones keeps it on screen.
  @State private var shown: ArtifactPlace?
  @State private var problem: String?
  @State private var retry = 0

  private var head: String? { review.data["headSha"]?.string }
  private var place: ArtifactPlace { review.artifacts.head == head ? review.artifacts : ArtifactPlace(head: head) }

  var body: some View {
    let current = shown?.page == place.page && shown?.head == head
    let items = current ? data?.items("items") ?? [] : []
    Group {
      if problem == nil && (data == nil || !current) {
        ProgressView("Loading artifacts…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let problem, items.isEmpty {
        ContentUnavailableView {
          Label("Could Not Load Artifacts", systemImage: "exclamationmark.triangle")
        } description: {
          Text(problem).textSelection(.enabled)
        } actions: {
          Button("Try Again") { retry += 1 }
          Link("Open on GitHub", destination: host)
          if place.page > 1 { Button("Previous") { go(to: place.page - 1) } }
        }
      } else if items.isEmpty && place.page == 1 {
        ContentUnavailableView("No Artifacts for This Revision", systemImage: "shippingbox")
      } else {
        list(items)
      }
    }
    .task(id: ReadKey(head: head, page: place.page, revision: review.revision, retry: retry,
                      connection: review.connection.map(ObjectIdentifier.init))) { await load() }
    .onReceive(NotificationCenter.default.publisher(for: .requestErrand)) { event in
      // A studio run can't press a row or a button.
      guard let value = event.object as? String else { return }
      if value.hasPrefix("artifact:"), let number = Int(value.dropFirst(9)) { toggle(number) }
      else if value == "artifacts-next" { go(to: place.page + 1) }
    }
  }

  private func list(_ items: [JSON]) -> some View {
    GeometryReader { room in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if let problem {
            HStack {
              Text("Could not load artifacts. \(problem)").textSelection(.enabled)
              Button("Try Again") { retry += 1 }
            }.font(.callout).padding(.bottom, 8)
          }
          ForEach(items, id: \.self) { item in
            if let number = item["number"]?.int {
              row(item, number, height: max(240, room.size.height * 0.6))
              Divider()
            }
          }
          if place.page > 1 || data?.has("hasNextPage") == true {
            HStack {
              Button("Previous") { go(to: place.page - 1) }.disabled(place.page == 1)
              Spacer()
              Button("Next") { go(to: place.page + 1) }.disabled(data?.has("hasNextPage") != true)
            }.controlSize(.small).padding(.top, 12)
          }
        }.padding(16)
      }.id(place.page)
    }
  }

  @ViewBuilder private func row(_ item: JSON, _ number: Int, height: Double) -> some View {
    let markdown = item["markdown"]?.string
    let updated = item["htmlUpdatedAt"]?.string
    let expandable = markdown != nil || updated != nil
    let open = expandable && place.open == number
    let url = host.appending(path: String(number))
    let name = item.text("name")
    let label = HStack(spacing: 10) {
      Image(systemName: updated != nil ? "chevron.left.forwardslash.chevron.right" : "doc.text")
        .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
          if let author = item["author"]?.string { Text("@\(author)").lineLimit(1) }
          if let sha = item["commitSha"]?.string { Text(String(sha.prefix(7))).monospaced() }
        }.font(.callout).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    if expandable {
      Button { toggle(number) } label: {
        HStack {
          label
          Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
            .rotationEffect(.degrees(open ? 90 : 0)).accessibilityHidden(true)
        }.padding(.vertical, 9).contentShape(.rect)
      }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
    } else {
      // Nothing to show here, so the row itself opens it on the host.
      Link(destination: url) {
        HStack {
          label
          Image(systemName: "arrow.up.right").imageScale(.small).foregroundStyle(.secondary).accessibilityHidden(true)
        }.padding(.vertical, 9).contentShape(.rect)
      }.buttonStyle(.plain).help("Open on GitHub")
    }
    if open {
      VStack(alignment: .leading, spacing: 10) {
        if let markdown { RemarkText(source: markdown) }
        if let updated {
          let input = review.ref.input.adding([
            "page": .number(Double(place.page)), "headSha": JSON(head), "html": ["number": .number(Double(number)), "updatedAt": JSON(updated)],
          ])
          HTMLArtifact(name: name, input: input, height: height).id(updated)
        }
        Link("Open on GitHub", destination: url).font(.callout)
      }.padding(.bottom, 12)
    }
  }

  private func toggle(_ number: Int) {
    var next = place
    next.open = next.open == number ? nil : number
    review.artifacts = next
  }

  private func go(to page: Int) {
    guard page > 0 else { return }
    problem = nil
    review.artifacts = ArtifactPlace(head: head, page: page)
  }

  private func load() async {
    let wanted = ArtifactPlace(head: head, page: place.page)
    if shown != wanted { problem = nil }
    guard let connection = review.connection else { problem = "This machine is offline."; return }
    do {
      let input = review.ref.input.adding(["page": .number(Double(wanted.page)), "headSha": JSON(wanted.head)])
      let result = try await PullRequestsFeature.read("artifacts", input, from: connection)
      try Task.checkCancellation()
      (data, shown, problem) = (result, wanted, nil)
    } catch {
      if Task.isCancelled { return }
      if shown != wanted { (data, shown) = (nil, wanted) }
      problem = explain(error)
    }
  }
}

/// An HTML artifact, shown as its source until the person asks for the preview of exactly that source.
private struct HTMLArtifact: View {
  @Environment(Review.self) private var review
  let name: String
  let input: JSON
  let height: Double
  @State private var data: JSON?
  @State private var problem: String?
  @State private var approved: String?
  @State private var retry = 0

  var body: some View {
    Group {
      if let html = data?["html"]?.string {
        let preview = approved == html
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Picker("View of \(name)", selection: Binding(get: { preview }, set: { approved = $0 ? html : nil })) {
              Label("Source", systemImage: "chevron.left.forwardslash.chevron.right").tag(false)
              Label("Preview", systemImage: "eye").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            Spacer()
            Text("HTML").font(.caption.monospaced()).foregroundStyle(.secondary)
          }
          Group {
            if preview {
              ArtifactWeb(html: html, name: name, failed: { problem = $0; approved = nil }).frame(height: height)
            } else {
              ArtifactSource(text: html, name: name).frame(height: min(320, height))
            }
          }.clipShape(.rect(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
          if let problem { Text(problem).font(.callout).textSelection(.enabled) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .requestErrand)) { event in
          // A studio run can't press the control.
          if event.object as? String == "html-preview" { approved = preview ? nil : html }
        }
      } else if let problem {
        HStack {
          Text(problem).textSelection(.enabled)
          Button("Try Again") { retry += 1 }
        }.font(.callout)
      } else if data != nil {
        Text("Preview unavailable").foregroundStyle(.secondary)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .task(id: "\(retry) \(input.serialized())") {
      guard let connection = review.connection else { problem = "This machine is offline."; return }
      do {
        let result = try await PullRequestsFeature.read("artifacts", input, from: connection)
        try Task.checkCancellation()
        (data, problem) = (result, nil)
      } catch { if !Task.isCancelled { problem = explain(error) } }
    }
  }
}

/// Source in a text view, which stays quick at the two megabytes a report may be.
private struct ArtifactSource: NSViewRepresentable {
  let text: String
  let name: String

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    guard let view = scroll.documentView as? NSTextView else { return scroll }
    view.isEditable = false
    view.isRichText = false
    view.drawsBackground = false
    view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    view.textColor = .textColor
    view.textContainerInset = NSSize(width: 4, height: 8)
    view.layoutManager?.allowsNonContiguousLayout = true
    scroll.drawsBackground = false
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let view = scroll.documentView as? NSTextView else { return }
    view.setAccessibilityLabel("Source of \(name)")
    if view.string != text { view.string = text }
  }
}

/// The preview of an untrusted page: a web view that keeps nothing, has no way to reach the app, loads
/// nothing from the network and goes nowhere.
private struct ArtifactWeb: NSViewRepresentable {
  let html: String
  let name: String
  let failed: (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.preferences.isElementFullscreenEnabled = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: configuration)
    web.allowsLinkPreview = false
    web.navigationDelegate = context.coordinator
    web.uiDelegate = context.coordinator
    // As the browser panel does, so an unseen test run draws the page.
    let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    if AppModel.isStudio, web.responds(to: occlusion) { web.perform(occlusion, with: nil) }
    return web
  }

  func updateNSView(_ web: WKWebView, context: Context) {
    let coordinator = context.coordinator
    coordinator.failed = failed
    web.setAccessibilityLabel(name)
    guard coordinator.html != html else { return }
    coordinator.html = html
    Task {
      do {
        // The policy in the page already refuses the network; this refuses it a second time.
        guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
          forIdentifier: "o2-artifact", encodedContentRuleList: Artifact.rules)
        else { throw ConnectionError.closed("No rules.") }
        guard coordinator.html == html else { return }
        web.configuration.userContentController.add(rules)
        coordinator.first = true
        web.loadHTMLString(Artifact.document(html), baseURL: nil)
      } catch { coordinator.failed("The preview could not be made safe.") }
    }
  }

  static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
    coordinator.html = nil
    web.stopLoading()
  }

  final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    var html: String?
    var first = false
    var failed: (String) -> Void = { _ in }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
      // Without a target frame it would be a new window.
      guard let frame = action.targetFrame, !action.shouldPerformDownload,
        Artifact.allows(action.request.url, mainFrame: frame.isMainFrame, first: first && action.navigationType == .other) else { return .cancel }
      if frame.isMainFrame { first = false }
      return .allow
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed("The page stopped working.") }

    func webView(
      _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? { nil }

    func webView(
      _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? { nil }
  }
}
