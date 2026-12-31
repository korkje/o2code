import AppKit
import O2Core
import SwiftUI
import T3Kit
import WebKit

/// A page an agent made, in a web view of its own that keeps nothing and can't reach the app. As
/// in T3 the page runs in a sandboxed frame without an origin, and this side hears it only through
/// the small page around the frame.
final class Page: NSObject, WKNavigationDelegate, WKUIDelegate {
  /// What frames the page: T3's visual reply, or an MCP app bound to its one document.
  enum Frame {
    case visual
    case app(allow: String, proof: String)
  }

  let web: PageWebView
  /// A message from the page. `active` says a person just clicked or typed in it.
  var message: (JSON, _ active: Bool, _ focused: Bool) -> Void = { _, _, _ in }
  var failed: (String) -> Void = { _ in }
  private let url: URL
  private let frame: Frame
  private var crashes = 0
  private var isClosed = false
  private static let world = WKContentWorld.world(name: "o2page")

  init(url: URL, frame: Frame, title: String, isDark: Bool) {
    self.url = url
    self.frame = frame
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    configuration.preferences.isElementFullscreenEnabled = !AppModel.isStudio
    configuration.mediaTypesRequiringUserActionForPlayback = .audio
    web = PageWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 400), configuration: configuration)
    super.init()
    web.setValue(false, forKey: "drawsBackground")
    // As the browser panel does, so an unseen test run draws the page.
    let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    if AppModel.isStudio, web.responds(to: occlusion) { web.perform(occlusion, with: nil) }
    web.navigationDelegate = self
    web.uiDelegate = self
    let scripts = configuration.userContentController
    scripts.add(Handler { [weak self] in self?.receive($0) }, name: "o2")
    scripts.add(Handler { [weak web] in web?.scrollsInside = $0.body as? Bool ?? false }, contentWorld: Self.world, name: "o2scroll")
    scripts.addUserScript(WKUserScript(source: Self.scrollScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
    web.setAccessibilityLabel(title)
    load(isDark: isDark)
  }

  private func load(isDark: Bool) {
    web.loadHTMLString(Self.document(url: url, frame: frame, isDark: isDark), baseURL: nil)
  }

  func post(_ message: JSON) {
    web.evaluateJavaScript("window.__o2Post(\(message.serialized()))", completionHandler: nil)
  }

  func setDark(_ isDark: Bool) {
    web.evaluateJavaScript("window.__o2Scheme(\(isDark ? "'dark'" : "'light'"))", completionHandler: nil)
  }

  func close() {
    guard !isClosed else { return }
    isClosed = true
    message = { _, _, _ in }
    web.configuration.userContentController.removeAllScriptMessageHandlers()
    web.stopLoading()
    web.loadHTMLString("", baseURL: nil)
    web.removeFromSuperview()
  }

  private func receive(_ body: WKScriptMessage) {
    // Every frame can reach the handler, so only the page around the frame is listened to.
    guard body.frameInfo.isMainFrame, let text = body.body as? String, let envelope = try? JSON.parse(Data(text.utf8)) else { return }
    message(envelope["message"] ?? .null, envelope["active"]?.bool == true, envelope["focused"]?.bool == true)
  }

  /// The script message handler keeps what it is given, so it gets this and not the page.
  private final class Handler: NSObject, WKScriptMessageHandler {
    let body: (WKScriptMessage) -> Void
    init(_ body: @escaping (WKScriptMessage) -> Void) { self.body = body }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) { body(message) }
  }

  // MARK: The page around the frame

  nonisolated static func literal(_ text: String) -> String { JSON.string(text).serialized().replacing("<", with: "\\u003c") }

  /// For a visual this hands messages both ways. For an app it is T3's mobile relay: the app's
  /// first script hands over a private port, and the app stops if its frame goes elsewhere.
  nonisolated static func document(url: URL, frame: Frame, isDark: Bool) -> String {
    let common = """
      var frame=document.createElement("iframe"),live=true;
      var send=function(m){var u=navigator.userActivation,f=document.activeElement===frame,text;
        try{text=JSON.stringify({focused:f,active:!!(u&&u.isActive)&&f,message:m});}catch(e){return;}
        if(text.length<33554432)window.webkit.messageHandlers.o2.postMessage(text);};
      window.__o2Scheme=function(s){frame.style.colorScheme=s;};
      """
    let scheme = isDark ? "dark" : "light"
    let body: String
    switch frame {
    case .visual:
      body = """
        window.addEventListener("message",function(e){if(e.source===frame.contentWindow)send(e.data);});
        frame.addEventListener("load",function(){frame.style.colorScheme=\(literal(scheme));send({t3:"loaded"});});
        window.__o2Post=function(m){if(frame.contentWindow)frame.contentWindow.postMessage(m,"*");};
        frame.setAttribute("sandbox","allow-scripts allow-forms");
        frame.setAttribute("allow","fullscreen");
        """
    case .app(let allow, let proof):
      body = """
        var proof=\(literal(proof)),port,loaded=false,timeout,unconfirmed=new Map(),probe=0;
        var dispose=function(){live=false;clearTimeout(timeout);if(port){port.onmessage=null;port.close();port=undefined;}unconfirmed.clear();};
        var stop=function(reason){dispose();send({t3:reason});};
        window.addEventListener("pagehide",function(e){if(e.isTrusted&&live)stop(port?"navigated":"unlinked");});
        frame.addEventListener("load",function(){
          if(!live)return;
          frame.style.colorScheme=\(literal(scheme));
          if(loaded)stop(port?"navigated":"unlinked");
          else if(!port)timeout=setTimeout(function(){stop("unlinked");},5000);
          loaded=true;
        });
        window.addEventListener("message",function(e){
          if(!live||e.source!==frame.contentWindow)return;
          if(!port){
            if(!e.data||e.data.t3!=="t3-mcp-app-document"||e.data.proof!==proof||e.ports.length!==1){
              for(var candidate of e.ports)candidate.close();
              stop("unlinked");
              return;
            }
            clearTimeout(timeout);
            port=e.ports[0];
            port.onmessage=function(r){
              if(!live||!r.data)return;
              if(r.data.closed===true){stop("navigated");return;}
              var key=r.data.alive;
              if(!unconfirmed.has(key))return;
              var message=unconfirmed.get(key);
              unconfirmed.delete(key);
              send(message);
            };
            return;
          }
          if(unconfirmed.size>=256)return;
          unconfirmed.set(probe,e.data);
          port.postMessage({alive:probe++});
        });
        window.__o2Post=function(m){if(live&&port)port.postMessage({message:m,origin:location.origin});};
        frame.setAttribute("sandbox","allow-scripts allow-forms");
        frame.setAttribute("allow",\(literal(allow)));
        frame.setAttribute("referrerpolicy","no-referrer");
        """
    }
    return """
      <!doctype html><html><head><meta charset="utf-8">
      <style>html,body{margin:0;height:100%;overflow:hidden;background:transparent}iframe{border:0;display:block;width:100%;height:100%}</style></head>
      <body><script>(function(){
      \(common)
      \(body)
      frame.src=\(literal(url.absoluteString));
      document.body.append(frame);
      })();</script></body></html>
      """
  }

  /// Says whether the pointer is on something of the page's that scrolls up and down by itself.
  private static let scrollScript = """
    (function(){
      var last=false;
      function set(now){if(now!==last){last=now;window.webkit.messageHandlers.o2scroll.postMessage(now);}}
      function scrolls(node){
        for(var e=node;e&&e.nodeType===1;e=e.parentElement){
          if(e.scrollHeight>e.clientHeight+1){
            var o=getComputedStyle(e).overflowY;
            if(o==="auto"||o==="scroll"||(e===document.scrollingElement&&o!=="hidden"))return true;
          }
        }
        return false;
      }
      if(window.parent===window)return;
      document.addEventListener("mouseover",function(event){set(scrolls(event.target));},true);
      document.addEventListener("mouseout",function(event){if(!event.relatedTarget)set(false);},true);
    })();
    """

  // MARK: Staying put

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    guard let frame = action.targetFrame, !action.shouldPerformDownload else { return .cancel }
    let address = action.request.url
    // The page around the frame is made here and never goes anywhere.
    if frame.isMainFrame { return address?.absoluteString == "about:blank" && action.navigationType == .other ? .allow : .cancel }
    // Never a scheme that would start another program.
    return ["http", "https", "about", "blob", "data"].contains(address?.scheme?.lowercased() ?? "") ? .allow : .cancel
  }

  func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
    if !response.isForMainFrame, response.response.url?.path() == url.path(), let status = (response.response as? HTTPURLResponse)?.statusCode, status >= 400 {
      failed("The server no longer has this page.")
      return .cancel
    }
    return response.canShowMIMEType ? .allow : .cancel
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    crashes += 1
    if crashes > 1 { failed("The page stopped working.") } else if !isClosed { load(isDark: web.effectiveAppearance.isDark) }
  }

  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? { nil }

  /// No page gets the camera or the microphone.
  func webView(
    _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
  ) async -> WKPermissionDecision { .deny }

  func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
    guard !AppModel.isStudio, let window = webView.window else { return nil }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
  }
}

extension NSAppearance {
  var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

/// Scrolling up and down over a page moves the thread, unless the pointer is on something that scrolls itself.
final class PageWebView: WKWebView {
  var scrollsInside = false
  var items: () -> [NSMenuItem] = { [] }
  private var isPassing = false

  override func scrollWheel(with event: NSEvent) {
    // Decided as a swipe starts, so it does not change hands halfway.
    if event.phase == .began || event.phase.isEmpty && event.momentumPhase.isEmpty {
      isPassing = !scrollsInside && abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) && enclosingScrollView != nil
    }
    if isPassing { enclosingScrollView?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
  }

  override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
    super.willOpenMenu(menu, with: event)
    // Reload and going back would leave the frame empty.
    let gone = ["WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward"]
    menu.items.filter { gone.contains($0.identifier?.rawValue ?? "") }.forEach(menu.removeItem)
    let own = items()
    if !own.isEmpty {
      if !menu.items.isEmpty { menu.addItem(.separator()) }
      own.forEach(menu.addItem)
    }
  }
}

/// A menu item that runs a closure.
final class ActionItem: NSObject {
  private let run: () -> Void
  private init(_ run: @escaping () -> Void) { self.run = run }
  @objc private func choose() { run() }

  static func make(_ title: String, _ symbol: String, _ run: @escaping () -> Void) -> NSMenuItem {
    let action = ActionItem(run)
    let item = NSMenuItem(title: title, action: #selector(ActionItem.choose), keyEquivalent: "")
    item.target = action
    // The item keeps the target only weakly.
    item.representedObject = action
    item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    return item
  }
}

/// Puts a web view that lives elsewhere into SwiftUI, so it can move between the thread and a window.
struct WebHolder: NSViewRepresentable {
  let web: WKWebView

  func makeNSView(context: Context) -> NSView { NSView() }

  func updateNSView(_ view: NSView, context: Context) {
    guard web.superview !== view else { return }
    view.subviews.forEach { $0.removeFromSuperview() }
    web.removeFromSuperview()
    web.frame = view.bounds
    web.autoresizingMask = [.width, .height]
    view.addSubview(web)
  }
}
