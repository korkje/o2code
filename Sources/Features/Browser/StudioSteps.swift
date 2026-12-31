import AppKit
import O2Core
import T3Kit
import WebKit

extension BrowserFeature {
  /// `browser:<what> <value>` for dev/studio.sh.
  static func addStudioSteps(to app: inout Extensions) {
    app.studioSteps["browser"] = { step, window, model in
      let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
      let what = parts.first ?? ""
      let value = parts.count > 1 ? parts[1] : ""
      let store = BrowserStore.shared
      let tab = store.current(model)
      let numbers = value.split { ", x".contains($0) }.compactMap { Double($0) }
      @MainActor func settle() async {
        try? await Task.sleep(for: .milliseconds(150))
        for _ in 0..<200 where store.current(model)?.isLoading == true { try? await Task.sleep(for: .milliseconds(50)) }
        try? await Task.sleep(for: .milliseconds(250))
      }
      @MainActor func script(_ body: String, in world: WKContentWorld) async {
        do {
          let answer = try await tab?.view?.callAsyncJavaScript(body, contentWorld: world)
          print("browser eval:", answer.map { "\($0)" } ?? "nothing")
        } catch {
          print("browser eval failed:", (error as NSError).userInfo["WKJavaScriptExceptionMessage"] ?? error.localizedDescription)
        }
      }
      switch what {
      case "open": Actions.open((try? Address.normalize(value)) ?? value, on: model); await settle()
      case "type":
        if let url = try? Address.resolve(value) { store.ensureTab(model)?.open(url); await settle() } else { print("browser: not an address") }
      case "back": tab?.goBack(); await settle()
      case "forward": tab?.goForward(); await settle()
      case "reload": tab?.reload(); await settle()
      case "stop": tab?.stop(); try? await Task.sleep(for: .milliseconds(300))
      case "wait": await settle()
      case "newtab": store.newTab(model)
      case "close": if let tab { store.close(tab) }
      case "panel-close":
        if let panel = model.panels.selected { model.askToClose(panel) }
        try? await Task.sleep(for: .seconds(1))
      case "select":
        let tabs = store.tabs(at: model.destination)
        if let index = Int(value), tabs.indices.contains(index) { store.select(tabs[index]); tabs[index].restore(); await settle() }
      case "eval": await script(value, in: .page)
      case "eval-ours": await script(value, in: PageScript.world)
      case "accept", "dismiss":
        guard let tab, let prompt = tab.prompts.first else { return print("browser: nothing asked") }
        let answers = value.split(separator: ",").map(String.init)
        tab.answer(prompt, what == "accept", answers.first ?? "", answers.count > 1 ? answers[1] : "")
        await settle()
      case "find":
        Actions.find(model)
        tab?.query = value
        await tab?.find()
      case "find-next": await tab?.find(backwards: value == "back")
      case "viewport":
        if value == "fill" {
          tab?.viewport = nil
        } else if let device = Viewport.devices.first(where: { $0.id == value }) {
          tab?.viewport = device.viewport
        } else if numbers.count == 2 {
          tab?.viewport = Viewport(width: Int(numbers[0]), height: Int(numbers[1]))
        }
      case "rotate": tab?.viewport = tab?.viewport?.rotated
      case "appearance": tab?.appearance = BrowserPreferences.Appearance(rawValue: value) ?? .system
      case "zoom": Actions.zoom(model, by: Int(value) ?? 0)
      case "mark": Actions.annotate(model); try? await Task.sleep(for: .milliseconds(300))
      case "tool": tab?.marking?.tool = Marking.Tool(rawValue: value) ?? .select
      case "hover": if numbers.count == 2 { tab?.marking?.hover(CGPoint(x: numbers[0], y: numbers[1])) }
      case "point", "shift-point":
        if numbers.count == 2 { tab?.marking?.click(CGPoint(x: numbers[0], y: numbers[1]), adding: what == "shift-point") }
      case "drag":
        if numbers.count == 4 { tab?.marking?.region(from: CGPoint(x: numbers[0], y: numbers[1]), to: CGPoint(x: numbers[2], y: numbers[3])) }
      case "walk": tab?.marking?.walk(value)
      case "choose": tab?.marking?.choose(adding: value == "add")
      case "note": tab?.marking?.comment = value
      case "attach": await tab?.marking?.attach(to: model)
      case "picture":
        Actions.attachPicture(model)
        try? await Task.sleep(for: .seconds(1.5))
      case "contexts":
        for context in model.contexts {
          print("browser context:", context.id, context.kind, "|", context.label, "|", JSON.object(context.fields).serialized())
        }
      case "crash":
        let kill = NSSelectorFromString("_killWebContentProcessAndResetState")
        if tab?.view?.responds(to: kill) == true { tab?.view?.perform(kill) }
        try? await Task.sleep(for: .seconds(1))
      case "trust": tab?.trustCertificate(); await settle()
      case "remote": Forwards.shared.treatsAllAsRemote = true
      case "links": BrowserSettings.shared.values.opensLinksHere = value == "here"
      case "link":
        if let url = URL(string: value), !Links.handle(url, model) { print("browser: left to the default browser") }
        await settle()
      case "external": if let tab { Actions.openExternally(tab) }; try? await Task.sleep(for: .seconds(1))
      case "inspector": if let tab { Actions.inspect(tab) }
      case "state":
        let tabs = store.tabs(at: model.destination)
        let asked = tab?.prompts.map { "\($0.host) \($0.kind)" }.joined(separator: ", ") ?? ""
        print(
          "[\(value)] browser:", tab?.url ?? "no address", "|", tab?.title ?? "no title", "| loading", tab?.isLoading == true,
          "| failure", tab?.failure.map { "\($0.kind)" } ?? "none", "| asked", asked.isEmpty ? "none" : asked, "| back", tab?.canGoBack == true,
          "forward", tab?.canGoForward == true, "| tabs", tabs.count, "| zoom", tab?.zoom ?? 0, "| live", tabs.filter { $0.view != nil }.count,
          "| viewport", tab?.viewport.map { "\($0.width)x\($0.height) \($0.device ?? "")" } ?? "fill",
          "| find", tab?.matches.map { "\($0.index)/\($0.count)" } ?? "-", "| marking", tab?.marking?.summary ?? "-",
          "| downloads", tab?.downloads.map { "\($0.name) \($0.state)" } ?? [], "| notice", tab?.notice ?? "none",
          "| carried", tab?.server.map { Forwards.shared.carried($0.id).map { "\($0.there)>\($0.here)" } } ?? [])
      case "history": print("browser history:", History.shared.projects.values.flatMap { $0.map { "\($0.url) \($0.title ?? "-")" } })
      default: print("browser: unknown step \(what)")
      }
    }
  }
}
