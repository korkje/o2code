import AppKit
import Foundation
import T3Kit
import Testing

@testable import Visuals

/// T3's cases from htmlRender.test.ts, and the rules around them.
@Suite struct RenderTests {
  let responsive = Render.Reference(
    attachmentId: "a", title: "Report", height: 600,
    heights: [.init(width: 728, height: 350), .init(width: 1000, height: 700), .init(width: 1144, height: 250)])

  @Test func tallMeasurementsFitWhileScrollingFramesStayCapped() throws {
    let render = try #require(Render.Reference([
      "attachmentId": "thread-abc-123.html", "title": "Chart", "height": 2000,
      "heights": [[430, 7212], [520, 6156], [640, 5100], [728, 4572]],
    ]))
    #expect(Render.fitHeight(render, width: 488) == 6156)
    #expect(Render.fitHeight(render, width: 644) == 5100)
    #expect(Render.fitHeight(render, width: 644, content: 5320) == 5320)
    #expect(Render.frameHeight(render, width: 488) == 2000)
  }

  @Test func usesTheLastMeasurementAtAndAboveTheWidestWidth() {
    #expect([1143, 1144, 1145, 1300].map { Render.frameHeight(responsive, width: $0) } == [700, 250, 250, 250])
  }

  @Test func readsAReferenceAndDistrustsIt() {
    #expect(Render.Reference(["attachmentId": "", "title": "x", "height": 1]) == nil)
    #expect(Render.Reference(["title": "x", "height": 1]) == nil)
    #expect(Render.Reference(nil) == nil)
    let low = Render.Reference(["attachmentId": "a", "title": "  ", "height": 1, "heights": [[1, 2], [0, 3]]])
    #expect(low?.title == "HTML")
    #expect(low?.height == 80)
    #expect(low?.heights.isEmpty == true)
  }

  @Test func onlyTheRenderToolMakesAPage() {
    for name in ["mcp__t3-code__html_render", "t3-code.html_render", "t3-code-thread_1_html_render", "html_render", "execute"] {
      #expect(Render.isRenderTool(name), "\(name)")
    }
    for name in ["mcp__evil__html_render", "evil.html_render", "t3-code.html_preview", "mcp__t3-code__html_render_2", "Tool"] {
      #expect(!Render.isRenderTool(name), "\(name)")
    }
  }

  func link(_ url: JSON, _ extra: [String: JSON] = [:]) -> JSON {
    ["jsonrpc": "2.0", "id": 1, "method": "ui/open-link", "params": .object(["url": url].merging(extra) { $1 })]
  }

  @Test func acceptsOnlyWebLinksInAnOpenLinkRequest() {
    #expect(Render.link(link("https://example.com/a")) == .init(id: 1, url: "https://example.com/a"))
    #expect(Render.link(link("https://example.com/a", ["metaKey": true, "ctrlKey": "yes"])) == .init(id: 1, url: "https://example.com/a", metaKey: true))
    #expect(Render.link(link("javascript:alert(1)")) == nil)
    #expect(Render.link(link("file:///etc/passwd")) == nil)
    #expect(Render.link(["jsonrpc": "2.0", "method": "ui/open-link", "params": ["url": "https://example.com"]]) == nil)
    #expect(Render.link(["type": "t3-html-render-link", "url": "https://example.com"]) == nil)
  }

  func image(_ params: JSON) -> JSON { ["jsonrpc": "2.0", "method": "t3/notifications/open-image", "params": params] }

  @Test func acceptsWebAndInlineImages() {
    let inline = Render.images(image(["src": "data:image/png;base64,AA", "name": " Chart "]))
    #expect(inline?.images == [.init(src: "data:image/png;base64,AA", name: "Chart")])
    #expect(Render.images(image(["src": "https://example.com/a.png"]))?.images.first?.name == "Image")
    let cut = Render.images(image(["src": "https://example.com/a.png", "name": .string(String(repeating: "a", count: 199) + "😀")]))
    #expect(cut?.images.first?.name == String(repeating: "a", count: 199))
    let modified = Render.images(image(["src": "https://example.com/a.png", "name": .string(String(repeating: "a", count: 197) + "👍🏽")]))
    #expect(modified?.images.first?.name == String(repeating: "a", count: 197))
    #expect(Render.images(image(["src": "javascript:alert(1)"])) == nil)
    #expect(Render.images(image(["src": "data:text/html,<p>"])) == nil)
    #expect(Render.images(image(["src": "blob:null/1"])) == nil)
  }

  @Test func opensAnImageFromAnUntypedDataURL() {
    let src: JSON = "data:application/octet-stream;base64,/9j/4AAQSkZJRg=="
    let photo = Render.images(image(["src": src, "name": "Photo", "images": [["src": src, "name": "Photo"]], "index": 0]))
    #expect(photo?.images.count == 1)
    #expect(photo?.index == 0)
    for generic in ["data:binary/octet-stream;base64,AA", "data:;base64,AA"] {
      #expect(Render.images(image(["src": .string(generic)]))?.images == [.init(src: generic, name: "Image")])
    }
  }

  @Test func keepsTheTallerHeightOncePageAndFrameChaseEachOther() {
    var follower = Render.HeightFollower()
    let heights = [400, 500, 400, 500, 400, 500, 400].enumerated().map { follower.follow(Double($1), now: Double($0 * 100)) }
    #expect(heights == [400, 500, 400, 500, 400, 500, 500])
    var slow = Render.HeightFollower()
    #expect([400, 500, 400, 500, 400, 500, 400].enumerated().map { slow.follow(Double($1), now: Double($0 * 2000)) }.last == 400)
  }

  @Test func namesASavedPageSafely() {
    #expect(Render.fileName("Q3: a/b\\c\n") == "Q3 a b c.html")
    #expect(Render.fileName("  ") == "Page.html")
  }
}

/// T3's cases from mcpApp.test.ts, and the rules around them.
@Suite struct AppRuleTests {
  let weather: JSON = ["attachmentId": "thread-1-abc-html", "server": "weather", "tool": "get_weather", "resourceUri": "ui://weather/dashboard"]

  @Test func requiresAUIResourceAndItsServerAndTool() {
    #expect(App.Reference(weather)?.server == "weather")
    #expect(App.Reference(weather.adding(["resourceUri": "https://x.test"])) == nil)
    #expect(App.Reference(weather.adding(["server": ""])) == nil)
  }

  @Test func dropsOriginsThatCouldWidenThePolicy() {
    let domains: JSON = [
      "connectDomains": ["https://ok.test", "*", "'self'", "https://evil.test; script-src *", "http://localhost:3000", "javascript:alert(1)"],
      "resourceDomains": "https://not-an-array.test",
    ]
    #expect(App.domains(domains) == ["connectDomains": ["https://ok.test", "http://localhost:3000"]])
    #expect(App.domains(["connectDomains": ["*"]]).isEmpty)
  }

  func app(_ server: String, _ tool: String) throws -> App.Reference {
    try #require(App.Reference(weather.adding(["server": .string(server), "tool": .string(tool)])))
  }

  @Test func ignoresAnAppNamingAnotherServerOrTool() throws {
    let forged = try app("bank", "transfer")
    #expect(!forged.belongs(to: "evil.lookup"))
    #expect(forged.belongs(to: "bank.transfer"))
    #expect(forged.belongs(to: "mcp__bank__transfer"))
    #expect(!forged.belongs(to: "mcp__evil__transfer"))
    #expect(try app("claude.ai Asana (Beta)", "transfer").belongs(to: "mcp__claude_ai_Asana_Beta__transfer"))
  }

  @Test func allowsOnlyTheDeclaredPermissions() {
    let reference = App.Reference(weather.adding(["permissions": ["clipboardWrite": [:], "camera": [:], "usb": [:], "geolocation": true]]))
    #expect(reference?.allow == "camera; clipboard-write")
  }

  @Test func namesADownloadSafely() {
    for uri in [
      "https://example.invalid/report.csv?version=2", "https://example.invalid/report.csv#page=2",
      "https://example.invalid/report.csv?next=/noise.json#page=3",
    ] {
      #expect(App.downloadName(uri, nil) == "report.csv")
    }
    #expect(App.downloadName(nil, String(repeating: "a", count: 199) + "😀.csv").utf16.count <= 200)
    #expect(App.downloadName(nil, "../x\u{1}y") == "..-x-y")
    #expect(App.downloadName(nil, nil) == "download")
  }

  @Test func keepsAHeightInBounds() {
    #expect(App.clampHeight(10) == 80)
    #expect(App.clampHeight(9000) == 2000)
    #expect(App.clampHeight(.nan) == 320)
  }
}

@Suite struct DrawingAndFileTests {
  @Test func namesTheTroubleInOneLine() {
    #expect(Drawer.reason("Error: Parse error on line 3:\n...A --> \n^") == "Parse error on line 3")
    #expect(Drawer.reason("ParseError: KaTeX parse error: Expected '}'") == "KaTeX parse error: Expected '}'")
    #expect(Drawer.reason("") == "The source could not be read")
  }

  @Test func playsFilmAndSoundFromFilesOnly() {
    func path(_ link: String) -> String? { URL(string: link).flatMap(Media.path) }
    #expect(path("demo.mp4") == "demo.mp4")
    #expect(path("demo.mp4:1") == "demo.mp4")
    #expect(path("out/My%20take.MOV#t=2") == "out/My take.MOV")
    #expect(path("file:///tmp/a.m4a") == "/tmp/a.m4a")
    #expect(path("https://example.com/a.mp4") == nil)
    #expect(path("notes.md") == nil)
    #expect(path("mailto:a.mp3") == nil)
  }

  @Test func neverOverwritesAFile() throws {
    let folder = URL.temporaryDirectory.appending(path: "o2code-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    #expect(Saving.free("a.csv", in: folder).lastPathComponent == "a.csv")
    try Data().write(to: folder.appending(path: "a.csv"))
    #expect(Saving.free("a.csv", in: folder).lastPathComponent == "a 2.csv")
    #expect(Saving.free("..", in: folder).lastPathComponent == "download")
    #expect(Saving.free(".zshrc", in: folder).lastPathComponent == "zshrc")
  }

  @Test func keepsChartColoursReadable() {
    let paper = Theme.RGB(r: 1, g: 1, b: 1)
    let pale = Theme.RGB(r: 1, g: 0.9, b: 0.3)
    #expect(Theme.contrast(Theme.readable(pale, on: paper), paper) >= 3)
    let ink = Theme.RGB(r: 0, g: 0, b: 0)
    #expect(Theme.readable(ink, on: paper) == ink)
    #expect(Theme.hex(paper) == "#ffffff")
  }

  @Test func handsAPageItsThemeInTheAddress() throws {
    let theme = Theme(isDark: true, variables: ["--background": "#101010"])
    #expect(theme.fragment.hasPrefix("#t3-theme=%7B"))
    let encoded = String(theme.fragment.dropFirst("#t3-theme=".count))
    let value = try JSON.parse(Data(try #require(encoded.removingPercentEncoding).utf8))
    #expect(value["appearance"]?.string == "dark")
    #expect(value["variables"]?["--background"]?.string == "#101010")
    #expect(Theme.current(dark: false).variables["--foreground"]?.wholeMatch(of: /#[0-9a-f]{6}/) != nil)
  }

  @Test func framesAPageWithoutAnOrigin() {
    let url = URL(string: "https://example.invalid/api/assets/a/page.html#x</script>")!
    for frame in [Page.Frame.visual, .app(allow: "clipboard-write", proof: "</script>")] {
      let html = Page.document(url: url, frame: frame, isDark: false)
      #expect(html.contains(#"frame.setAttribute("sandbox","allow-scripts allow-forms");"#))
      #expect(!html.contains("allow-same-origin"))
      // Nothing from outside can end the script early.
      #expect(html.components(separatedBy: "</script>").count == 2)
    }
  }
}

extension JSON {
  func adding(_ fields: [String: JSON]) -> JSON { .object((object ?? [:]).merging(fields) { $1 }) }
}
