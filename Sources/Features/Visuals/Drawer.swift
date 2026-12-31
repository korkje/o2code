import AppKit
import O2Core
import WebKit

/// Turns mermaid and TeX source into pictures. One web view without any network draws them all, one
/// at a time, so a long thread holds none.
final class Drawer: NSObject, WKNavigationDelegate {
  static let shared = Drawer()

  nonisolated enum Kind: String, Sendable { case mermaid, math }

  nonisolated struct Key: Hashable, Sendable {
    var kind: Kind
    var source: String
    var isDark: Bool
  }

  /// A vector picture at its natural size.
  struct Picture {
    let pdf: Data
    let image: NSImage
    var size: NSSize { image.size }
  }

  enum Outcome {
    case picture(Picture)
    /// The source is wrong, or the drawing failed, and why.
    case broken(String)
  }

  private(set) var done: [Key: Outcome] = [:]
  private var order: [Key] = []
  private var running: [Key: Task<Outcome, Never>] = [:]
  private var last: Task<Outcome, Never>?
  private var web: WKWebView?
  private var idle: Task<Void, Never>?
  private var loaded: CheckedContinuation<Void, Never>?
  private var drawn = 0
  private static let world = WKContentWorld.world(name: "o2draw")

  func draw(_ key: Key) async -> Outcome {
    if let known = done[key] { return known }
    if let task = running[key] { return await task.value }
    let before = last
    let task = Task {
      _ = await before?.value
      return await render(key)
    }
    last = task
    running[key] = task
    let outcome = await task.value
    running[key] = nil
    return outcome
  }

  private func keep(_ outcome: Outcome, for key: Key) {
    if done[key] == nil { order.append(key) }
    done[key] = outcome
    if order.count > 200 { done[order.removeFirst()] = nil }
  }

  private func render(_ key: Key) async -> Outcome {
    idle?.cancel()
    defer {
      idle = Task { [weak self] in
        try? await Task.sleep(for: .seconds(20))
        if !Task.isCancelled { self?.web = nil }
      }
    }
    do {
      let web = try await page()
      drawn += 1
      let size = try await run(web, key, number: drawn)
      let (width, height) = (ceil(min(size.width, 8000)), ceil(min(size.height, 8000)))
      guard width > 0, height > 0 else { throw Refusal("Nothing to draw.") }
      web.frame.size = NSSize(width: width, height: height)
      let configuration = WKPDFConfiguration()
      configuration.rect = CGRect(x: 0, y: 0, width: width, height: height)
      let pdf = try await web.pdf(configuration: configuration)
      guard let image = NSImage(data: pdf) else { throw Refusal("No picture came of it.") }
      let outcome = Outcome.picture(Picture(pdf: pdf, image: image))
      keep(outcome, for: key)
      return outcome
    } catch let error as Refusal {
      // Not kept, so the next look tries again.
      web = nil
      return .broken(error.localizedDescription)
    } catch {
      let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
      let outcome = Outcome.broken(Self.reason(message ?? error.localizedDescription))
      if message != nil { keep(outcome, for: key) } else { web = nil }
      return outcome
    }
  }

  /// The first line of what mermaid or KaTeX said, which names the trouble.
  nonisolated static func reason(_ message: String) -> String {
    var line = String(message.split(separator: "\n").first ?? "")
    line = line.replacing(#/^(Uncaught )?(Error|ParseError|UnknownDiagramError): /#, with: "")
    line = line.trimmingCharacters(in: CharacterSet(charactersIn: " :."))
    return line.isEmpty ? "The source could not be read" : String(line.prefix(200))
  }

  /// Runs the drawing with a limit, since some sources never finish.
  private func run(_ web: WKWebView, _ key: Key, number: Int) async throws -> NSSize {
    let theme = Theme.current(dark: key.isDark)
    let colors = Self.colors(theme)
    return try await withCheckedThrowingContinuation { continuation in
      var isDone = false
      func finish(_ result: Result<NSSize, Error>) {
        if isDone { return }
        isDone = true
        continuation.resume(with: result)
      }
      let limit = Task {
        try? await Task.sleep(for: .seconds(12))
        if !Task.isCancelled { finish(.failure(Refusal("Drawing it took too long."))) }
      }
      web.callAsyncJavaScript(
        "return await draw(kind, source, colors, number)",
        arguments: ["kind": key.kind.rawValue, "source": key.source, "colors": colors, "number": number], in: nil, in: Self.world
      ) { result in
        limit.cancel()
        switch result {
        case .success(let value):
          let size = value as? [Double] ?? []
          finish(.success(size.count == 2 ? NSSize(width: size[0], height: size[1]) : .zero))
        case .failure(let error): finish(.failure(error))
        }
      }
    }
  }

  private static func colors(_ theme: Theme) -> [String: Any] {
    func value(_ name: String) -> String { theme.variables[name] ?? "#888888" }
    return [
      "dark": theme.isDark, "background": value("--background"), "text": value("--foreground"), "muted": value("--muted-foreground"),
      "node": value("--muted"), "border": value("--border"), "second": value("--accent-surface"), "note": value("--warning-surface"),
      "font": "-apple-system, BlinkMacSystemFont, system-ui, sans-serif",
    ]
  }

  private static let script = """
    async function draw(kind, source, colors, number) {
      const out = document.getElementById("out");
      out.textContent = "";
      out.style.color = colors.text;
      if (kind === "math") {
        out.style.fontSize = "17px";
        out.style.padding = "4px 2px";
        katex.render(source, out, {displayMode: true, output: "mathml", throwOnError: true, trust: false, strict: "ignore", maxSize: 20, maxExpand: 1000});
      } else {
        out.style.padding = "2px";
        mermaid.initialize({
          startOnLoad: false, securityLevel: "strict", suppressErrorRendering: true, htmlLabels: false, flowchart: {htmlLabels: false},
          // Its own text is larger than the thread's; sequence diagrams only listen to this size.
          theme: "base", fontFamily: colors.font, fontSize: 13, sequence: {height: 44},
          themeVariables: {
            darkMode: colors.dark, background: colors.background, fontFamily: colors.font, fontSize: "13px",
            primaryColor: colors.node, primaryTextColor: colors.text, primaryBorderColor: colors.muted, lineColor: colors.muted,
            secondaryColor: colors.second, tertiaryColor: colors.node, textColor: colors.text, titleColor: colors.text,
            mainBkg: colors.node, nodeBorder: colors.muted, clusterBkg: "transparent", clusterBorder: colors.border,
            edgeLabelBackground: colors.background, actorBkg: colors.node, actorBorder: colors.muted, actorTextColor: colors.text,
            signalColor: colors.muted, signalTextColor: colors.text, labelBoxBkgColor: colors.node, labelTextColor: colors.text,
            noteBkgColor: colors.note, noteTextColor: colors.text, noteBorderColor: colors.border,
            sectionBkgColor: colors.node, altSectionBkgColor: colors.background, taskTextOutsideColor: colors.text, gridColor: colors.border,
            attributeBackgroundColorOdd: colors.background, attributeBackgroundColorEven: colors.node
          }
        });
        const {svg} = await mermaid.render("o2d" + number, source);
        out.innerHTML = svg;
        const drawing = out.querySelector("svg");
        const box = drawing.viewBox.baseVal;
        if (box && box.width > 0) {
          drawing.setAttribute("width", box.width);
          drawing.setAttribute("height", box.height);
          drawing.style.maxWidth = "none";
        }
      }
      const size = out.getBoundingClientRect();
      return [size.width, size.height];
    }
    """

  /// Nothing loads here: every request is blocked, twice over, and the page goes nowhere.
  private static let document = """
    <!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
    <style>html,body{margin:0;background:transparent}#out{display:inline-block;min-width:1px}math{font-family:"STIX Two Math",math}</style>
    <body><div id="out"></div>
    """

  private func page() async throws -> WKWebView {
    if let web { return web }
    guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
      forIdentifier: "o2-no-network", encodedContentRuleList: #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]"#)
    else { throw Refusal("The drawing page could not be made safe.") }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.userContentController.add(rules)
    for name in ["mermaid.min.js", "katex.min.js"] {
      guard let url = Resource.url(name), let source = try? String(contentsOf: url, encoding: .utf8) else { throw Refusal("\(name) is missing from the app.") }
      configuration.userContentController.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
    }
    configuration.userContentController.addUserScript(
      WKUserScript(source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world))
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 600), configuration: configuration)
    web.setValue(false, forKey: "drawsBackground")
    web.navigationDelegate = self
    await withCheckedContinuation { continuation in
      loaded = continuation
      web.loadHTMLString(Self.document, baseURL: nil)
    }
    self.web = web
    return web
  }

  private func finishLoading() {
    loaded?.resume()
    loaded = nil
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoading() }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoading() }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishLoading() }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    finishLoading()
    web = nil
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    action.request.url?.absoluteString == "about:blank" && action.navigationType == .other ? .allow : .cancel
  }
}
