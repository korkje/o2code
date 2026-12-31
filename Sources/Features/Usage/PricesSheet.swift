import O2Core
import SwiftUI
import T3Kit

/// Custom prices per model, and models that count as another, for the machines chosen.
struct PricesSheet: View {
  @Environment(AppModel.self) private var model
  /// A model to start a row for, from the model table.
  let adding: String?
  private let store = UsageStore.shared
  @State private var chosen: Set<String>?
  @State private var drafts: [PriceDraft] = []
  /// What each machine answered to the last save: nil while saving, empty when saved.
  @State private var status: [String: String?] = [:]
  @State private var saving = false
  @State private var started = false

  private func target(_ server: Server) -> PriceTarget {
    let fact = store.facts[server.id]
    let loaded = fact?.loaded == true
    let unavailable: String? =
      server.status != .online
      ? "Offline" : !loaded ? "Prices not loaded" : fact?.capabilities["usagePriceOverrides"]?.bool != true ? "Update server to set prices" : nil
    let canMap = fact?.capabilities["usageModelAliases"]?.bool == true
    return PriceTarget(
      id: server.id, label: server.name,
      prices: loaded ? ModelPrice.table(fact?.settings["usagePriceOverrides"]) : nil,
      aliases: loaded && canMap ? (fact?.settings["usageModelAliases"]?.object ?? [:]).compactMapValues(\.string) : nil,
      unavailable: unavailable)
  }

  private var all: [PriceTarget] { model.servers.map(target) }
  private var targets: [PriceTarget] { all.filter { (chosen?.contains($0.id) ?? true) && $0.unavailable == nil } }

  /// Rows for every model the chosen machines price or map, then the new ones.
  private var rows: [PriceDraft] {
    let known = Set(targets.flatMap { Array(($0.prices ?? [:]).keys) + Array(($0.aliases ?? [:]).keys) }).sorted()
    let existing = known.map { name in drafts.first { $0.id == "model:\(name)" } ?? PriceDraft(id: "model:\(name)", model: name) }
    return existing + drafts.filter(\.isNew)
  }

  var body: some View {
    let targets = targets
    let rows = rows
    let errors = PriceRules.errors(targets, rows)
    let changes = targets.map { (target: $0, patch: PriceRules.patch(PriceRules.changes($0, rows).changes)) }
    let pending = changes.filter { $0.patch != nil }
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Custom Model Prices").font(.headline)
        Text("Prices and mappings apply to all past and future usage on the machines you select.").foregroundStyle(.secondary)
        HStack {
          if model.servers.count > 1 { applyMenu }
          Spacer()
          Text("USD / million tokens").font(.callout).foregroundStyle(.secondary)
        }
      }
      .padding([.horizontal, .top], 20).padding(.bottom, 10)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          if targets.isEmpty {
            Text(all.compactMap { t in t.unavailable.map { "\(t.label): \($0)" } }.joined(separator: "\n")).foregroundStyle(.secondary)
          }
          Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
            if !rows.isEmpty { GridRow {
              Text("Model ID")
              Text("Map to")
              ForEach(PriceField.allCases, id: \.self) { Text($0.label).frame(width: 82, alignment: .leading) }
              Color.clear.frame(width: 20, height: 1)
            }
            .font(.callout).foregroundStyle(.secondary) }
            ForEach(rows) { draft in
              row(draft, targets)
              if let error = errors[draft.id], !error.incomplete || !draft.isNew {
                Label(error.message, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red).gridCellColumns(7)
              }
            }
          }
          Button("Add Model", systemImage: "plus") { add("") }.disabled(targets.isEmpty)
          Text(
            "Blank cache rates use the input price. Enter 0 for free tokens. A mapped model’s usage counts as the model it maps to."
              + (targets.count > 1 ? " Mixed cells keep each machine’s rate until you edit them." : "")
          )
          .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(20)
      }
      Divider()
      VStack(alignment: .leading, spacing: 4) {
        ForEach(all.filter { status[$0.id] != nil }) { target in
          let answer = status[target.id] ?? nil
          Label(
            "\(target.label): \(answer == nil ? "Saving…" : answer!.isEmpty ? "Saved" : "Not saved · \(answer!)")",
            systemImage: answer == nil ? "hourglass" : answer!.isEmpty ? "checkmark" : "xmark")
          .font(.callout).foregroundStyle(.secondary)
        }
        HStack {
          if !pending.isEmpty {
            Text("Changes apply to \(pending.map(\.target.label).formatted(.list(type: .and)))").font(.callout).foregroundStyle(.secondary)
          }
          Spacer()
          Button(pending.isEmpty ? "Done" : "Discard Changes", role: pending.isEmpty ? nil : .destructive) { store.sheet = nil }
            .keyboardShortcut(.cancelAction)
          Button(status.values.contains { $0?.isEmpty == false } ? "Retry Failed Saves" : "Save Changes") { save(pending) }
            .keyboardShortcut(.defaultAction).disabled(pending.isEmpty || !errors.isEmpty || saving)
        }
      }
      .padding(12)
    }
    .frame(width: 720, height: 480)
    .onAppear {
      if started { return }
      started = true
      if let adding, !self.rows.contains(where: { $0.model == adding }) { add(adding) }
    }
    .onChange(of: store.anchor) { drive(store.anchor) }
  }

  /// A studio run cannot type, so it gives the first row's rates as `price-save=<input>,<output>`,
  /// or takes its price away with `price-reset`, and saves as the button does.
  private func drive(_ step: String?) {
    guard AppModel.isStudio, let step, step.hasPrefix("price-"), let first = rows.first else { return }
    let rates = step.split(separator: "=").last?.split(separator: ",").map(String.init) ?? []
    edit(first) { draft in
      if step == "price-reset" { draft.removed = true } else { for (field, rate) in zip(PriceField.allCases, rates) { draft.values[field] = rate } }
    }
    let targets = targets
    let rows = rows
    for (id, error) in PriceRules.errors(targets, rows) { print("price error:", id, error.message) }
    save(targets.map { (target: $0, patch: PriceRules.patch(PriceRules.changes($0, rows).changes)) }.filter { $0.patch != nil })
  }

  private var applyMenu: some View {
    let available = all.filter { $0.unavailable == nil }
    let title = chosen == nil ? "All Machines" : "\(targets.count) Machine\(targets.count == 1 ? "" : "s")"
    return Menu("Apply to: \(title)") {
      ForEach(all) { target in
        Toggle(
          target.unavailable.map { "\(target.label) (\($0))" } ?? target.label,
          isOn: Binding(
            get: { target.unavailable == nil && (chosen?.contains(target.id) ?? true) },
            set: { on in
              var next = chosen ?? Set(available.map(\.id))
              if on { next.insert(target.id) } else { next.remove(target.id) }
              chosen = next.count == available.count ? nil : next
              status = [:]
            })
        )
        .disabled(target.unavailable != nil)
      }
    }
    .fixedSize()
  }

  private func add(_ name: String) {
    drafts.append(PriceDraft(id: "new:\(UUID().uuidString)", model: name, isNew: true))
  }

  private func edit(_ draft: PriceDraft, _ change: (inout PriceDraft) -> Void) {
    status = [:]
    if let index = drafts.firstIndex(where: { $0.id == draft.id }) {
      change(&drafts[index])
    } else {
      var copy = draft
      change(&copy)
      drafts.append(copy)
    }
  }

  private func row(_ draft: PriceDraft, _ targets: [PriceTarget]) -> some View {
    let name = draft.model.trimmingCharacters(in: .whitespaces)
    let alias = PriceRules.aliasCell(targets, model: name)
    let mapped = !(draft.alias ?? alias.value).trimmingCharacters(in: .whitespaces).isEmpty
    return GridRow {
      if draft.isNew {
        field("Model ID", draft.model, "Model ID") { text in edit(draft) { $0.model = text } }
      } else {
        Text(draft.model).lineLimit(1).truncationMode(.middle).help(draft.model).strikethrough(draft.removed)
      }
      if targets.contains(where: { $0.aliases == nil }) {
        Text("Update server to map models").font(.callout).foregroundStyle(.secondary).lineLimit(1)
      } else {
        field("Map to for \(name)", draft.alias ?? alias.value, alias.placeholder) { text in edit(draft) { $0.alias = text } }
          .disabled(draft.removed)
      }
      if draft.removed {
        Text("Automatic pricing after saving").font(.callout).foregroundStyle(.secondary).gridCellColumns(4)
      } else if mapped {
        Text("Counted as \(draft.alias ?? alias.value)").font(.callout).foregroundStyle(.secondary).lineLimit(1).gridCellColumns(4)
      } else {
        ForEach(PriceField.allCases, id: \.self) { key in
          let cell = PriceRules.cell(targets, model: name, field: key)
          field("\(key.label) price for \(name)", draft.values[key] ?? cell.value, cell.placeholder) { text in
            edit(draft) { $0.values[key] = text }
          }
          .frame(width: 82).monospacedDigit()
        }
      }
      Button(
        draft.isNew ? "Remove row" : draft.removed ? "Keep price" : "Reset to automatic price",
        systemImage: draft.isNew ? "minus.circle" : draft.removed ? "arrow.uturn.backward" : "arrow.counterclockwise"
      ) {
        if draft.isNew { drafts.removeAll { $0.id == draft.id } } else { edit(draft) { $0.removed.toggle() } }
      }
      .labelStyle(.iconOnly).buttonStyle(.borderless)
      .help(draft.isNew ? "Remove row" : draft.removed ? "Keep price" : "Reset to automatic price")
    }
  }

  private func field(_ label: String, _ value: String, _ placeholder: String, _ set: @escaping (String) -> Void) -> some View {
    TextField(label, text: Binding(get: { value }, set: { if $0 != value { set($0) } }), prompt: Text(placeholder))
      .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled()
  }

  private func save(_ pending: [(target: PriceTarget, patch: JSON?)]) {
    saving = true
    status = [:]
    for item in pending { status[item.target.id] = .some(nil) }
    Task {
      // Each machine settles by itself, so a slow one does not hold the others.
      let writes = pending.compactMap { item -> Task<Void, Never>? in
        guard let server = model.server(item.target.id), let patch = item.patch else { return nil }
        return Task { status[server.id] = .some(await store.savePrices(patch, to: server) ?? "") }
      }
      for write in writes { await write.value }
      saving = false
      // Saved edits now show as what the machines hold.
      if status.values.allSatisfy({ $0 == "" }) { drafts = [] }
    }
  }
}
