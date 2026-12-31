import Foundation
import T3Kit

/// The models of a provider as its page lists them: favourites, then shown, then hidden.
enum Models {
  enum Group: Int { case favorite, visible, hidden }
  struct Row: Identifiable, Equatable {
    var model: ProviderModel
    var group: Group
    var id: String { model.slug }
  }

  struct Lists: Equatable {
    var models: [ProviderModel]
    var hidden: [String] = []
    var favorites: [String] = []
    var order: [String] = []
  }

  /// What the server reports, plus saved custom models it hasn't listed yet.
  static func forDisplay(_ reported: [ProviderModel], config: JSON?) -> [ProviderModel] {
    let server = reported.filter { !$0.isCustom }
    var seen = Set(server.map(\.slug))
    let custom = Custom.entries(config?["customModels"]).filter { seen.insert($0.slug).inserted }.map { entry in
      var model = ProviderModel(slug: entry.slug, name: entry.name, isCustom: true)
      model.options = entry.options
      return model
    }
    return server + custom
  }

  static func lists(provider: String, models: [ProviderModel], settings: JSON?) -> Lists {
    let preferences = settings?["providerModelPreferences"]?[provider]
    return Lists(
      models: models,
      hidden: (preferences?["hiddenModels"]?.array ?? []).compactMap(\.string),
      favorites: (settings?["favorites"]?.array ?? []).filter { $0["provider"]?.string == provider }.compactMap { $0["model"]?.string },
      order: (preferences?["modelOrder"]?.array ?? []).compactMap(\.string))
  }

  static func canFilter(_ lists: Lists) -> Bool { lists.models.count > 8 }

  static func rows(_ lists: Lists, query: String = "") -> [Row] {
    let known = Set(lists.models.map(\.slug))
    // A favourite the provider no longer reports keeps a row, so its star can be taken off.
    let all = lists.models + lists.favorites.filter { !known.contains($0) }.map { ProviderModel(slug: $0) }
    let favorites = Set(lists.favorites)
    let hidden = Set(lists.hidden)
    let saved = Dictionary(lists.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    let query = canFilter(lists) ? query.trimmingCharacters(in: .whitespaces).lowercased() : ""
    return all.enumerated().map { index, model in
      let group: Group = favorites.contains(model.slug) ? .favorite : hidden.contains(model.slug) && !model.isCustom ? .hidden : .visible
      return (row: Row(model: model, group: group), rank: saved[model.slug] ?? Int.max, index: index)
    }
    .sorted { ($0.row.group.rawValue, $0.rank, $0.index) < ($1.row.group.rawValue, $1.rank, $1.index) }
    .map(\.row)
    .filter { query.isEmpty || $0.model.slug.lowercased().contains(query) || $0.model.name.lowercased().contains(query) }
  }

  /// A long list folds, but never its favourites or custom models.
  static func folded(_ rows: [Row], keeping: Set<String> = []) -> [Row] {
    guard rows.count > 25 else { return rows }
    return rows.enumerated().filter { index, row in
      index < 20 || row.group == .favorite || row.model.isCustom || keeping.contains(row.id)
    }.map(\.element)
  }

  /// What Hide All or Show All would change among the rows in view.
  static func bulkHide(_ rows: [Row]) -> (hidden: Bool, slugs: [String]) {
    let changeable = rows.filter { !$0.model.isCustom }
    let showing = changeable.filter { $0.group != .hidden }
    return showing.isEmpty ? (false, changeable.map(\.id)) : (true, showing.map(\.id))
  }

  /// The order to save after moving a model to another place in its own group, or nil when it can't go.
  static func moving(_ rows: [Row], _ slug: String, to place: Int) -> [String]? {
    guard let from = rows.firstIndex(where: { $0.id == slug }) else { return nil }
    let group = rows.indices.filter { rows[$0].group == rows[from].group }
    guard group.indices.contains(place), group[place] != from else { return nil }
    var order = rows.map(\.id)
    order.insert(order.remove(at: from), at: group[place])
    return order
  }

  static func moving(_ rows: [Row], _ slug: String, by step: Int) -> [String]? {
    let group = rows.first { $0.id == slug }?.group
    return rows.filter { $0.group == group }.firstIndex { $0.id == slug }.flatMap { moving(rows, slug, to: $0 + step) }
  }

  static func counts(_ lists: Lists) -> String {
    let rows = rows(lists)
    let favorites = rows.count { $0.group == .favorite }
    let hidden = rows.count { $0.group == .hidden }
    var parts = [rows.count == 1 ? "1 model" : "\(rows.count) models"]
    if favorites > 0 { parts.append(favorites == 1 ? "1 favorite" : "\(favorites) favorites") }
    if hidden > 0 { parts.append("\(hidden) hidden") }
    return parts.joined(separator: " · ")
  }

  /// Stars or unstars a model. Unstarring also names each saved alias of it.
  static func favoritePatch(provider: String, slug: String, favorite: Bool) -> JSON {
    ["setModelFavorites": [["provider": .string(provider), "model": .string(slug), "favorite": .bool(favorite)]]]
  }

  static func hidePatch(provider: String, slugs: [String], hidden: Bool) -> JSON {
    ["setModelsHidden": .array(slugs.map { ["provider": .string(provider), "model": .string($0), "hidden": .bool(hidden)] })]
  }

  static func orderPatch(provider: String, order: [String]) -> JSON {
    ["setProviderModelOrder": ["provider": .string(provider), "modelOrder": .array(order.map(JSON.string))]]
  }

  /// What removing a custom model also forgets.
  static func forgetPatch(provider: String, slug: String, settings: JSON?) -> JSON {
    var patch: JSON = [:]
    let lists = lists(provider: provider, models: [], settings: settings)
    if lists.favorites.contains(slug) { patch = patch.patched(set: favoritePatch(provider: provider, slug: slug, favorite: false), reset: nil) }
    if lists.hidden.contains(slug) { patch = patch.patched(set: hidePatch(provider: provider, slugs: [slug], hidden: false), reset: nil) }
    if lists.order.contains(slug) {
      patch = patch.patched(set: orderPatch(provider: provider, order: lists.order.filter { $0 != slug }), reset: nil)
    }
    return patch
  }
}

/// Models a person adds by ID, kept in the provider's config.
enum Custom {
  struct Choice: Equatable, Identifiable {
    var id = UUID()
    var value = ""
    var label = ""
    var isDefault = false
  }

  struct Option: Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var label = ""
    var isSwitch = false
    var choices: [Choice] = []
  }

  struct Entry: Equatable {
    var slug: String
    var name: String
    var options: [JSON] = []

    /// Short when there is nothing but the ID.
    var setting: JSON {
      let name = name == slug ? nil : name
      if name == nil, options.isEmpty { return .string(slug) }
      var entry: JSON = ["slug": .string(slug)]
      if let name { entry = entry.with("name", .string(name)) }
      if !options.isEmpty { entry = entry.with("capabilities", ["optionDescriptors": .array(options)]) }
      return entry
    }
  }

  static let longestSlug = 256

  static func entries(_ json: JSON?) -> [Entry] {
    var seen: Set<String> = []
    return (json?.array ?? []).compactMap { raw in
      let slug = (raw.string ?? raw["slug"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !slug.isEmpty, seen.insert(slug).inserted else { return nil }
      let name = raw["name"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return Entry(slug: slug, name: name.isEmpty ? slug : name, options: raw["capabilities"]?["optionDescriptors"]?.array ?? [])
    }
  }

  static func problem(slug: String, models: [ProviderModel], saved: [Entry]) -> String? {
    let slug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
    if slug.isEmpty { return "Enter a model ID." }
    if models.contains(where: { !$0.isCustom && $0.slug == slug }) { return "That model is already built in." }
    if slug.count > longestSlug { return "Model IDs must be \(longestSlug) characters or fewer." }
    return saved.contains { $0.slug == slug } ? "That custom model is already saved." : nil
  }

  static func problem(options: [Option]) -> String? {
    var seen: Set<String> = []
    for (index, option) in options.enumerated() {
      let position = index + 1
      let id = option.name.trimmingCharacters(in: .whitespaces)
      if id.isEmpty { return "Option \(position) needs an id." }
      if !seen.insert(id).inserted { return "Option \(position): id \"\(id)\" is used twice." }
      if option.label.trimmingCharacters(in: .whitespaces).isEmpty { return "Option \(position) needs a label." }
      if option.isSwitch { continue }
      if option.choices.isEmpty { return "Option \(position) needs at least one choice." }
      var values: Set<String> = []
      for choice in option.choices {
        let value = choice.value.trimmingCharacters(in: .whitespaces)
        if value.isEmpty { return "Option \(position) has a choice without a value." }
        if !values.insert(value).inserted { return "Option \(position): choice \"\(value)\" is used twice." }
      }
    }
    return nil
  }

  static func entry(slug: String, name: String, options: [Option]) -> Entry {
    let slug = slug.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return Entry(slug: slug, name: name.isEmpty ? slug : name, options: options.map(descriptor))
  }

  private static func descriptor(_ option: Option) -> JSON {
    let id = option.name.trimmingCharacters(in: .whitespaces)
    let label = option.label.trimmingCharacters(in: .whitespaces)
    if option.isSwitch { return ["id": .string(id), "label": .string(label), "type": "boolean"] }
    let choices = option.choices.map { choice -> JSON in
      let value = choice.value.trimmingCharacters(in: .whitespaces)
      let label = choice.label.trimmingCharacters(in: .whitespaces)
      let json: JSON = ["id": .string(value), "label": .string(label.isEmpty ? value : label)]
      return choice.isDefault ? json.with("isDefault", true) : json
    }
    var json: JSON = ["id": .string(id), "label": .string(label), "type": "select", "options": .array(choices)]
    if let current = choices.first(where: { $0["isDefault"]?.bool == true })?["id"] { json = json.with("currentValue", current) }
    return json
  }

  static func options(_ descriptors: [JSON]) -> [Option] {
    descriptors.map { descriptor in
      let choices = descriptor["options"]?.array ?? []
      let chosen = descriptor["currentValue"]?.string
      let fallback = choices.first { $0["id"]?.string == chosen } ?? choices.first { $0["isDefault"]?.bool == true }
      return Option(
        name: descriptor["id"]?.string ?? "", label: descriptor["label"]?.string ?? "",
        isSwitch: descriptor["type"]?.string == "boolean",
        choices: choices.map {
          Choice(value: $0["id"]?.string ?? "", label: $0["label"]?.string ?? "", isDefault: $0 == fallback)
        })
    }
  }

  /// The options T3 Code knows how to pass to a kind of agent.
  static func presets(_ driver: String) -> [Option] {
    func select(_ name: String, _ label: String, _ values: [String], standard: String, labels: [String: String] = [:]) -> Option {
      Option(name: name, label: label, choices: values.map {
        Choice(value: $0, label: labels[$0] ?? $0.capitalized, isDefault: $0 == standard)
      })
    }
    func toggle(_ name: String, _ label: String) -> Option { Option(name: name, label: label, isSwitch: true) }
    let extra = ["xhigh": "Extra High"]
    let efforts = ["low", "medium", "high", "xhigh", "max"]
    return switch driver {
    case "codex": [
      select("reasoningEffort", "Reasoning", ["low", "medium", "high", "xhigh"], standard: "medium", labels: extra),
      select("serviceTier", "Speed", ["default", "fast"], standard: "default", labels: ["default": "Standard"]),
    ]
    case "claudeAgent": [
      select("effort", "Effort", efforts, standard: "high", labels: extra), toggle("fastMode", "Fast Mode"), toggle("thinking", "Thinking"),
    ]
    case "cursor": [
      select("reasoning", "Reasoning", ["low", "medium", "high", "xhigh"], standard: "medium", labels: extra),
      toggle("fastMode", "Fast Mode"), toggle("thinking", "Thinking"),
    ]
    case "githubCopilot": [select("reasoningEffort", "Reasoning", ["low", "medium", "high", "xhigh"], standard: "medium", labels: extra)]
    case "pi": [select("thinking", "Thinking", ["off", "minimal", "low", "medium", "high", "xhigh", "max"], standard: "medium", labels: extra)]
    case "opencode": [
      select("variant", "Reasoning", ["low", "medium", "high"], standard: "medium"),
      select("agent", "Agent", ["build", "plan"], standard: "build"),
    ]
    default: []
    }
  }

  static func instance(_ instance: JSON, with entries: [Entry]) -> JSON {
    // An empty list is kept: clearing it differs from never having had one.
    instance.with("config", (instance["config"] ?? [:]).with("customModels", .array(entries.map(\.setting))))
  }
}
