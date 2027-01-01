import O2Core
import SwiftUI
import T3Kit

/// A provider's models: which are favourites, which the picker leaves out, their order, and added ones.
struct ModelsSection: View {
  let server: Server
  let row: Row
  let provider: Provider
  @State private var query = ""
  @State private var showsAll = false
  private var store: Store { .shared }

  var body: some View {
    let settings = store.settings(of: server)
    let lists = Models.lists(
      provider: row.id, models: Models.forDisplay(provider.models, config: row.instance["config"]), settings: settings)
    let rows = Models.rows(lists, query: query)
    let shown = showsAll || !query.isEmpty ? rows : Models.folded(rows)
    let bulk = Models.bulkHide(rows)
    Section {
      if Models.canFilter(lists) {
        SearchField("Filter Models", text: $query)
      }
      ForEach(shown) { item in
        ModelRow(server: server, row: row, item: item, rows: rows)
      }
      if shown.count < rows.count {
        Button("Show All \(rows.count) Models") { withAnimation(Motion.fold) { showsAll = true } }
      }
      HStack {
        if Driver.takesCustomModels(row.driver), Driver.named(row.driver) != nil {
          Button("Add Model…", systemImage: "plus") { store.sheet = .model(provider: row.id, slug: nil) }
        }
        Spacer()
        if !bulk.slugs.isEmpty {
          Button(bulk.hidden ? "Hide All" : "Show All") { hideAll(bulk) }
        }
      }
      .disabled(server.status != .online)
    } header: {
      Text("Models")
    } footer: {
      Text("\(Models.counts(lists)). Saved on \(server.name) for all your devices.").foregroundStyle(.secondary)
    }
  }

  private func hideAll(_ bulk: (hidden: Bool, slugs: [String])) {
    let patch = Models.hidePatch(provider: row.id, slugs: bulk.slugs, hidden: bulk.hidden)
    let run = { _ = await store.update(server) { _ in .init(patch: patch) } }
    guard bulk.hidden, bulk.slugs.count > 1 else {
      Task { await run() }
      return
    }
    store.confirmation = Confirmation(
      title: "Hide all \(bulk.slugs.count) models?",
      message: "They leave the model picker on \(server.name). Which ones you had hidden before isn't kept.", action: "Hide All", run: run)
  }
}

private struct ModelRow: View {
  let server: Server
  let row: Row
  let item: Models.Row
  let rows: [Models.Row]
  private var store: Store { .shared }

  var body: some View {
    let model = item.model
    let favorite = item.group == .favorite
    HStack(spacing: 8) {
      Button {
        patch(Models.favoritePatch(provider: row.id, slug: model.slug, favorite: !favorite))
      } label: {
        Image(systemName: favorite ? "star.fill" : "star")
      }
      .buttonStyle(.borderless).help(favorite ? "Remove from favorites" : "Add to favorites")
      .accessibilityLabel(favorite ? "Favorite, \(model.name)" : "Not a favorite, \(model.name)")
      VStack(alignment: .leading, spacing: 1) {
        Text(model.name).foregroundStyle(item.group == .hidden ? .secondary : .primary)
        let detail = [model.name == model.slug ? nil : model.slug, model.isCustom ? "Custom" : nil, model.isLegacy ? "Legacy" : nil]
          .compactMap(\.self) + model.capabilities
        if !detail.isEmpty { Text(detail.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
      }
      Spacer(minLength: 8)
      if model.isCustom {
        Button("Edit…") { store.sheet = .model(provider: row.id, slug: model.slug) }
        Button("Remove", systemImage: "trash") { remove() }.labelStyle(.iconOnly).help("Remove \(model.name)")
      } else {
        Button {
          patch(Models.hidePatch(provider: row.id, slugs: [model.slug], hidden: item.group != .hidden))
        } label: {
          Image(systemName: item.group == .hidden ? "eye.slash" : "eye")
        }
        .buttonStyle(.borderless)
        // Favourites are always in the picker.
        .disabled(favorite)
        .help(item.group == .hidden ? "Show in the model picker" : "Hide from the model picker")
        .accessibilityLabel(item.group == .hidden ? "Show \(model.name)" : "Hide \(model.name)")
      }
      Menu {
        move("Move Up", by: -1)
        move("Move Down", by: 1)
      } label: {
        Image(systemName: "line.3.horizontal")
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Change the order")
      .accessibilityLabel("Order of \(model.name)")
    }
    .disabled(server.status != .online)
    .draggable(model.slug)
    .dropDestination(for: String.self) { slugs, _ in
      let group = rows.filter { $0.group == item.group }
      guard let slug = slugs.first, let place = group.firstIndex(of: item), let order = Models.moving(rows, slug, to: place)
      else { return false }
      patch(Models.orderPatch(provider: row.id, order: order))
      return true
    }
  }

  private func move(_ title: String, by step: Int) -> some View {
    let order = Models.moving(rows, item.id, by: step)
    return Button(title) { if let order { patch(Models.orderPatch(provider: row.id, order: order)) } }.disabled(order == nil)
  }

  private func patch(_ patch: JSON) {
    Task { await store.update(server) { _ in .init(patch: patch) } }
  }

  private func remove() {
    let slug = item.id
    let provider = row.id
    Task {
      let done = await store.change(server, provider) { instance in
        Custom.instance(instance, with: Custom.entries(instance["config"]?["customModels"]).filter { $0.slug != slug })
      }
      if done { await store.update(server) { .init(patch: Models.forgetPatch(provider: provider, slug: slug, settings: $0)) } }
    }
  }
}

/// Adds a model by ID, or changes one that was added.
struct CustomModelSheet: View {
  let server: Server
  let provider: String
  let slug: String?
  @State private var id = ""
  @State private var name = ""
  @State private var options: [Custom.Option] = []

  private var row: Row? { Store.shared.row(provider, of: server) }
  private var saved: [Custom.Entry] { Custom.entries(row?.instance["config"]?["customModels"]) }

  var body: some View {
    let driver = row?.driver ?? ""
    let problem =
      (slug == nil ? Custom.problem(slug: id, models: Store.shared.provider(provider, of: server)?.models ?? [], saved: saved) : nil)
      ?? Custom.problem(options: options)
    SheetForm(
      title: slug == nil ? "Add Model" : "Edit Model", action: slug == nil ? "Add" : "Save", canSave: problem == nil,
      problem: id.isEmpty ? nil : problem, save: save
    ) {
      Section {
        TextField("Model ID", text: $id, prompt: Text(Driver.named(driver)?.modelPlaceholder ?? "model-slug")).disabled(slug != nil)
        TextField("Name", text: $name, prompt: Text("Same as the ID"))
      }
      ForEach($options) { $option in
        OptionSection(option: $option) { options.removeAll { $0.id == option.id } }
      }
      Section {
        Menu("Add Option") {
          ForEach(Custom.presets(driver).filter { preset in !options.contains { $0.name == preset.name } }) { preset in
            Button(preset.label) { options.append(preset) }
          }
          Button("Other…") { options.append(Custom.Option(choices: [Custom.Choice()])) }
        }
        .fixedSize()
        let sources = (Store.shared.provider(provider, of: server)?.models ?? []).filter { !$0.isCustom && !$0.options.isEmpty }
        if !sources.isEmpty {
          Menu("Copy Options From") {
            ForEach(sources) { model in
              Button(model.name) {
                // A context window choice needs a mapping that added models don't carry.
                options = Custom.options(model.options.filter { driver != "claudeAgent" || $0["id"]?.string != "contextWindow" })
              }
            }
          }
          .fixedSize()
        }
      }
    }
    .onAppear {
      guard let slug, let entry = saved.first(where: { $0.slug == slug }) else { return }
      id = entry.slug
      name = entry.name == entry.slug ? "" : entry.name
      options = Custom.options(entry.options)
    }
  }

  private func save() async {
    let entry = Custom.entry(slug: id, name: name, options: options)
    let done = await Store.shared.change(server, provider) { instance in
      var list = Custom.entries(instance["config"]?["customModels"])
      if let index = list.firstIndex(where: { $0.slug == entry.slug }) { list[index] = entry } else { list.append(entry) }
      return Custom.instance(instance, with: list)
    }
    if done { Store.shared.sheet = nil }
  }
}

private struct OptionSection: View {
  @Binding var option: Custom.Option
  let remove: () -> Void

  var body: some View {
    Section(option.label.isEmpty ? "Option" : option.label) {
      TextField("Option ID", text: $option.name)
      TextField("Label", text: $option.label)
      Picker("Kind", selection: $option.isSwitch) {
        Text("Choices").tag(false)
        Text("On or Off").tag(true)
      }
      if !option.isSwitch {
        ForEach($option.choices) { $choice in
          HStack {
            TextField("Value", text: $choice.value, prompt: Text("Value"))
            TextField("Label", text: $choice.label, prompt: Text("Label"))
            Toggle("Default", isOn: Binding(get: { choice.isDefault }, set: { on in
              for index in option.choices.indices { option.choices[index].isDefault = on && option.choices[index].id == choice.id }
            }))
            .toggleStyle(.checkbox)
            Button("Remove Choice", systemImage: "minus.circle") { option.choices.removeAll { $0.id == choice.id } }
              .labelStyle(.iconOnly).buttonStyle(.borderless)
          }
          .labelsHidden()
        }
        Button("Add Choice", systemImage: "plus") { option.choices.append(Custom.Choice()) }
      }
      Button("Remove Option", role: .destructive, action: remove)
    }
  }
}
