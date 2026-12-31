import Foundation
import T3Kit
import Testing

@testable import Browser

struct ViewportTests {
  @Test func keepsT3sLimits() {
    #expect(Viewport(width: 100, height: 9000) == Viewport(width: 240, height: 3840))
    let large = Viewport(width: 3840, height: 3840)
    #expect(large.width * large.height <= 3840 * 2160)
    #expect(Viewport(width: 390, height: 844, device: "iphone-12-pro").rotated == Viewport(width: 844, height: 390, device: "iphone-12-pro"))
    #expect(Viewport.devices.count == 17)
    #expect(Viewport.devices.allSatisfy { $0.viewport.width == $0.width && $0.viewport.height == $0.height })
  }

  @Test func stepsThroughT3sZoomLevels() {
    #expect(Viewport.zoom(1, by: 1) == 1.1)
    #expect(Viewport.zoom(1, by: -1) == 0.9)
    #expect(Viewport.zoom(5, by: 1) == 5)
    #expect(Viewport.zoom(0.25, by: -1) == 0.25)
  }

  @Test func laysThePageOut() {
    let area = CGSize(width: 400, height: 800)
    #expect(Viewport.layout(nil, zoom: 1.5, in: area) == (CGRect(x: 0, y: 0, width: 400, height: 800), 1.5))
    // Smaller than the panel: shown at its size, in the middle.
    let phone = Viewport.layout(Viewport(width: 300, height: 600), zoom: 1, in: area)
    #expect(phone.frame == CGRect(x: 50, y: 100, width: 300, height: 600) && phone.pageZoom == 1)
    // Wider than the panel: shrunk, and still laid out at its own width.
    let wide = Viewport.layout(Viewport(width: 800, height: 600), zoom: 1, in: area)
    #expect(wide.frame.width == 400 && wide.pageZoom == 0.5 && wide.frame.width / wide.pageZoom == 800)
    // Zoom makes it larger on screen and leaves the page's width alone.
    let zoomed = Viewport.layout(Viewport(width: 300, height: 400), zoom: 1.25, in: CGSize(width: 1000, height: 1000))
    #expect(zoomed.frame.width == 375 && zoomed.frame.width / zoomed.pageZoom == 300)
  }
}

struct HistoryTests {
  @Test func cleansAddresses() {
    #expect(History.cleaned("localhost:3000/admin?tab=1") == "http://localhost:3000/admin?tab=1")
    #expect(History.cleaned("http://localhost:3000/app#/route") == "http://localhost:3000/app#/route")
    #expect(History.cleaned("https://user:secret@example.com/") == "https://example.com/")
    #expect(History.cleaned("mailto:a@example.com") == nil)
    #expect(History.cleaned("https://example.com/" + String(repeating: "a", count: 3000)) == nil)
  }

  @Test func putsAPageFirstAndKeepsItsLocalAddress() {
    var list = History.adding("http://localhost:3000/", to: [], at: .distantPast)
    list = History.adding("https://example.com/", to: list, at: .distantPast)
    list = History.adding("http://[::]:3000/", to: list)
    #expect(list.map(\.url) == ["http://localhost:3000/", "https://example.com/"])
    // A wildcard address is as stable as localhost, so the first one stays.
    #expect(History.adding("http://localhost:3000/", to: [Visit(url: "http://[::]:3000/", at: .now)]).map(\.url) == ["http://[::]:3000/"])
    #expect((0..<60).reduce(into: [Visit]()) { $0 = History.adding("https://example.com/\($1)", to: $0) }.count == 50)
  }
}

struct LocalServerTests {
  private func server(_ port: Int, _ url: String? = nil, host: String = "localhost") -> LocalServer {
    LocalServer(["host": .string(host), "port": .number(Double(port)), "url": .string(url ?? "http://localhost:\(port)"), "processName": "vite"])!
  }

  @Test func putsTheProjectsOwnServersFirst() {
    let merged = LocalServer.merge([server(3000), server(8000), server(5173)], configured: ["http://127.0.0.1:5173/dashboard"], isProbing: true)
    #expect(merged.map(\.port) == [5173, 3000, 8000])
    #expect(merged[0].isConfigured && merged[0].url == "http://localhost:5173")
    let settled = LocalServer.merge([server(5173)], configured: ["http://127.0.0.1:5173/dashboard"], isProbing: false)
    #expect(settled[0].url == "http://127.0.0.1:5173/dashboard")
  }

  @Test func readsPreviewAddressesAsActionsResolve() {
    let script = { (url: String) in JSON.object(["id": "dev", "name": "Dev", "command": "x", "previewUrl": .string(url)]) }
    let own = [script("http://localhost:1")]
    let shared: JSON = ["defaultProjectScripts": [script("http://localhost:2")]]
    #expect(PreviewURLs.list(settings: shared, projectId: "p", ownScripts: own) == ["http://localhost:1"])
    #expect(PreviewURLs.list(settings: shared, projectId: "p", ownScripts: []) == ["http://localhost:2"])
    var folded = shared.object!
    folded["projectSettingsFolded"] = true
    #expect(PreviewURLs.list(settings: .object(folded), projectId: "p", ownScripts: own) == ["http://localhost:2"])
    folded["projectSettingsOverrides"] = ["p": ["defaultProjectScripts": [script("http://localhost:3")]]]
    #expect(PreviewURLs.list(settings: .object(folded), projectId: "p", ownScripts: own) == ["http://localhost:3"])
  }
}

struct AnnotationTests {
  private func element(_ tag: String = "BUTTON") -> JSON {
    Annotation.element(
      ["tag": tag, "selector": "#pay", "html": "<button id=\"pay\">Pay</button>\r\n", "component": "Button", "styles": "color: red;"],
      pageURL: "http://localhost:3000/checkout", pageTitle: "Checkout")!
  }

  @Test func recordsT3sFields() {
    let target = Annotation.Target(
      comment: "  Make this   bigger ", pageURL: "http://localhost:3000/checkout", pageTitle: "Checkout", elements: [("el_1", element())], regions: 2)
    let context = Annotation.context(id: "ann_1", of: target, screenshot: "ann_1")
    #expect(context.id == "preview-annotation_ann_1" && context.kind == "preview-annotation" && context.label == "Make this bigger")
    let fields = context.fields
    #expect(
      Set(fields.keys) == [
        "annotationId", "pageUrl", "pageTitle", "comment", "targetSummary", "styleChanges", "styleChangeDetails", "elements", "elementIds",
        "regionCount", "screenshotContextId",
      ])
    #expect(fields["comment"] == "Make this   bigger")
    #expect(fields["targetSummary"] == "1 selected element, 2 marked regions")
    #expect(fields["elementIds"] == ["el_1"])
    #expect(fields["screenshotContextId"] == "image_ann_1")
    #expect(fields["regionCount"] == 2)
    let first = fields["elements"]?.array?.first
    #expect(first?["tagName"] == "button" && first?["htmlPreview"] == "<button id=\"pay\">Pay</button>")
    #expect(first?["componentName"] == "Button" && first?["source"] == .null && first?["pageTitle"] == "Checkout")
  }

  @Test func leavesOutWhatIsNotThere() {
    let target = Annotation.Target(comment: "", pageURL: "http://localhost:3000/", pageTitle: nil, elements: [], regions: 0)
    let context = Annotation.context(id: "a", of: target, screenshot: nil)
    #expect(context.label == "Preview annotation" && context.fields["pageTitle"] == .null && context.fields["targetSummary"] == "")
    #expect(context.fields["elements"] == nil && context.fields["regionCount"] == nil && context.fields["screenshotContextId"] == nil)
    #expect(Annotation.element(["tag": " "], pageURL: "http://localhost/", pageTitle: nil) == nil)
  }

  @Test(arguments: ["\u{1F469}\u{200D}\u{1F4BB}", "e\u{301}\u{302}"])
  func dropsAWholeCharacterAtTheLabelLimit(cluster: String) {
    let prefix = String(repeating: "a", count: 45)
    #expect(Annotation.label(comment: "\(prefix)\(cluster) and make the button bigger", pageTitle: nil) == "\(prefix)…")
  }

  @Test func cleansAndHoldsToLimits() {
    #expect(Annotation.label(comment: "Fix [this]\\ now", pageTitle: nil) == "Fix this now")
    #expect(Annotation.label(comment: "", pageTitle: "Checkout") == "Checkout")
    let many = Annotation.Target(
      comment: String(repeating: "x", count: 9000), pageURL: "http://localhost/", pageTitle: nil,
      elements: (0..<60).map { ("el_\($0)", element(String(repeating: "t", count: 400))) }, regions: 0)
    let context = Annotation.context(id: "a", of: many, screenshot: nil)
    #expect(context.fields["elementIds"]?.array?.count == 50)
    #expect(context.fields["elements"]?.array?.first?["tagName"]?.string?.utf16.count == 255)
    #expect(context.fields["comment"]?.string?.utf16.count == 8000)
    #expect(context.fields["comment"]?.string?.hasSuffix("\n… truncated …") == true)
  }

  @Test func cropsAroundTheMarks() {
    let size = CGSize(width: 400, height: 600)
    #expect(Marking.crop([CGRect(x: 100, y: 100, width: 50, height: 20)], zoom: 1, in: size) == CGRect(x: 80, y: 80, width: 90, height: 60))
    #expect(Marking.crop([CGRect(x: 0, y: 0, width: 10, height: 10), CGRect(x: 100, y: 0, width: 10, height: 10)], zoom: 2, in: size) == CGRect(x: 0, y: 0, width: 260, height: 60))
    #expect(Marking.crop([], zoom: 1, in: size) == nil)
    #expect(Marking.crop([CGRect(x: 900, y: 900, width: 10, height: 10)], zoom: 1, in: size) == nil)
  }
}

struct LinkTests {
  private let web = WebURL("https://example.com/")!
  private let local = WebURL("http://localhost:3000/")!

  @Test func followsT3sSetting() {
    #expect(Links.target(web, opensHere: false, isModified: false, canOpenHere: true, isThisMac: true) == .defaultBrowser)
    #expect(Links.target(web, opensHere: true, isModified: false, canOpenHere: true, isThisMac: true) == .panel)
    #expect(Links.target(web, opensHere: true, isModified: true, canOpenHere: true, isThisMac: true) == .defaultBrowser)
    #expect(Links.target(web, opensHere: true, isModified: false, canOpenHere: false, isThisMac: true) == .defaultBrowser)
  }

  @Test func neverOpensThisMacsLocalhostForAnotherMachine() {
    #expect(Links.target(local, opensHere: false, isModified: false, canOpenHere: true, isThisMac: false) == .carried)
    #expect(Links.target(local, opensHere: true, isModified: true, canOpenHere: true, isThisMac: false) == .carried)
    #expect(Links.target(local, opensHere: true, isModified: false, canOpenHere: true, isThisMac: false) == .panel)
    #expect(Links.target(local, opensHere: false, isModified: false, canOpenHere: true, isThisMac: true) == .defaultBrowser)
    #expect(Links.target(web, opensHere: false, isModified: false, canOpenHere: true, isThisMac: false) == .defaultBrowser)
  }
}

struct SettingsTests {
  @Test func readsT3CodesSettings() {
    let file = """
      {"settings":{"browserLinkTarget":"app","browserSearchEngine":"kagi","browserCustomSearchUrl":"","browserDefaultAppearance":"dark",
      "browserDefaultZoomFactor":1.25,"browserDefaultViewport":{"_tag":"preset","width":390,"height":844,"presetId":"iphone-12-pro"}}}
      """
    let values = BrowserPreferences.fromT3(Data(file.utf8))
    #expect(values.opensLinksHere && values.searchEngine == .kagi && values.appearance == .dark && values.zoom == 1.25)
    #expect(values.viewport == Viewport(width: 390, height: 844, device: "iphone-12-pro"))
  }

  @Test func keepsT3sDefaultsForWhatItDoesNotUnderstand() {
    for file in ["", "[]", "{\"browserSearchEngine\":\"later\",\"browserDefaultZoomFactor\":17,\"browserDefaultViewport\":{\"_tag\":\"fill\"}}"] {
      #expect(BrowserPreferences.fromT3(Data(file.utf8)) == BrowserPreferences())
    }
  }
}

struct FailureTests {
  private func error(_ code: Int, _ domain: String = NSURLErrorDomain) -> NSError { NSError(domain: domain, code: code) }

  @Test func saysWhatWentWrongInT3sWords() {
    #expect(PageFailure.message(for: error(NSURLErrorCannotConnectToHost)) == "Connection refused")
    #expect(PageFailure.message(for: error(NSURLErrorCannotFindHost)) == "DNS address could not be found")
    #expect(PageFailure.message(for: error(NSURLErrorCancelled)) == nil)
    #expect(PageFailure.message(for: error(102, "WebKitErrorDomain")) == nil)
    #expect(PageFailure.certificateReason(for: error(NSURLErrorServerCertificateUntrusted)) != nil)
    #expect(PageFailure.certificateReason(for: error(NSURLErrorCannotConnectToHost)) == nil)
  }

  @Test func neverWritesOverADownload() {
    let folder = URL(filePath: "/downloads")
    let taken: Set = ["report.pdf", "report 2.pdf", "notes"]
    let name = { (wanted: String) in PageDownload.destination(for: wanted, in: folder) { taken.contains($0.lastPathComponent) }.lastPathComponent }
    #expect(name("report.pdf") == "report 3.pdf")
    #expect(name("notes") == "notes 2")
    #expect(name("../../etc/passwd") == "-..-etc-passwd")
    #expect(name("...") == "download")
  }
}
