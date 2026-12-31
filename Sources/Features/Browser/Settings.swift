import Foundation
import O2Core
import Observation
import SwiftUI

/// T3's browser settings. Like T3's they belong to this Mac, not to a server.
struct BrowserPreferences: Codable, Equatable {
  enum Appearance: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
  }

  /// Web links in messages and terminals open in the panel rather than the default browser.
  var opensLinksHere = false
  var search = "duckduckgo"
  var customSearch = ""
  var viewport: Viewport?
  var zoom = 1.0
  var appearance = Appearance.system

  var searchEngine: SearchEngine { SearchEngine(rawValue: search) ?? .duckduckgo }
  var searchTemplate: String { searchEngine.template(custom: customSearch) }

  /// What T3 Code on this Mac is set to, from its client-settings.json.
  static func fromT3(_ data: Data) -> BrowserPreferences {
    var values = BrowserPreferences()
    guard let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return values }
    let settings = file["settings"] as? [String: Any] ?? file
    values.opensLinksHere = settings["browserLinkTarget"] as? String == "app"
    values.search = (settings["browserSearchEngine"] as? String).flatMap(SearchEngine.init)?.rawValue ?? values.search
    values.customSearch = settings["browserCustomSearchUrl"] as? String ?? ""
    values.appearance = (settings["browserDefaultAppearance"] as? String).flatMap(Appearance.init) ?? .system
    if let zoom = settings["browserDefaultZoomFactor"] as? Double, Viewport.zooms.contains(zoom) { values.zoom = zoom }
    if let viewport = settings["browserDefaultViewport"] as? [String: Any], let width = viewport["width"] as? Int, let height = viewport["height"] as? Int {
      values.viewport = Viewport(width: width, height: height, device: viewport["presetId"] as? String)
    }
    return values
  }
}

@Observable final class BrowserSettings {
  static let shared = BrowserSettings()
  private static let key = "browser.preferences"

  var values: BrowserPreferences {
    didSet {
      guard !AppModel.isStudio, let data = try? JSONEncoder().encode(values) else { return }
      UserDefaults.standard.set(data, forKey: Self.key)
    }
  }

  /// Until something is changed here, T3 Code's own choices hold.
  private init() {
    if !AppModel.isStudio, let data = UserDefaults.standard.data(forKey: Self.key),
      let saved = try? JSONDecoder().decode(BrowserPreferences.self, from: data)
    {
      values = saved
    } else {
      values = Self.t3() ?? BrowserPreferences()
    }
  }

  private static func t3() -> BrowserPreferences? {
    // A test run reads only the folder it was given, never the person's own.
    let home = ProcessInfo.processInfo.environment["O2_T3_HOME"].map { URL(filePath: $0) }
      ?? (AppModel.isStudio ? nil : URL.homeDirectory.appending(path: ".t3"))
    guard let data = home.flatMap({ try? Data(contentsOf: $0.appending(path: "userdata/client-settings.json")) }) else { return nil }
    return .fromT3(data)
  }
}

struct BrowserSettingsPane: View {
  @Environment(AppModel.self) private var model
  @Bindable private var settings = BrowserSettings.shared
  @State private var confirmsClearing = false

  var body: some View {
    Form {
      Section("Links") {
        Picker("Open web links in", selection: $settings.values.opensLinksHere) {
          Text("Default Browser").tag(false)
          Text("Browser Panel").tag(true)
        }
      }
      Section("Address Field") {
        Picker("Search with", selection: $settings.values.search) {
          ForEach(SearchEngine.allCases) { Text($0.title).tag($0.rawValue) }
        }
        if settings.values.searchEngine == .custom {
          TextField("Search address", text: $settings.values.customSearch, prompt: Text("https://example.com/?q=%s"))
          if !settings.values.customSearch.isEmpty, !SearchEngine.isValid(settings.values.customSearch) {
            Text("Use an http or https address with %s where the search goes. DuckDuckGo is used until then.")
              .font(.callout).foregroundStyle(.secondary)
          }
        }
      }
      Section("New Tabs") {
        Picker("Size", selection: $settings.values.viewport) {
          Text("Fill the Panel").tag(Viewport?.none)
          ForEach(Viewport.devices) { Text("\($0.name), \($0.width) × \($0.height)").tag(Viewport?.some($0.viewport)) }
          if let own = settings.values.viewport, own.device == nil { Text("\(own.width) × \(own.height)").tag(Viewport?.some(own)) }
        }
        Picker("Zoom", selection: $settings.values.zoom) {
          ForEach(Viewport.zooms, id: \.self) { Text($0.formatted(.percent.precision(.fractionLength(0)))).tag($0) }
        }
        Picker("Appearance", selection: $settings.values.appearance) {
          ForEach(BrowserPreferences.Appearance.allCases) { Text($0.title).tag($0) }
        }
      }
      Section {
        LabeledContent("Cookies, sign-ins and cache") {
          Button("Clear Data…") { confirmsClearing = true }
        }
        LabeledContent("Recent pages") {
          Button("Clear History") { History.shared.clear() }
        }
      } header: {
        Text("Website Data")
      } footer: {
        Text("Kept apart from Safari’s.").foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .confirmationDialog("Clear website data?", isPresented: $confirmsClearing) {
      Button("Clear Data", role: .destructive) { Task { await WebData.clear(.all) } }
    } message: {
      Text("Sites you signed in to in this browser will ask you to sign in again.")
    }
  }
}
