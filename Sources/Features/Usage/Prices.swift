import Foundation
import T3Kit

// T3's custom model prices and mappings: what a table of edits changes on each server.

struct ModelPrice: Equatable {
  var input: Double
  var output: Double
  /// Blank cache rates use the input price; zero is free.
  var cacheRead: Double?
  var cacheWrite: Double?

  var json: JSON {
    var fields: [String: JSON] = ["inputCostPerMillionTokens": .number(input), "outputCostPerMillionTokens": .number(output)]
    if let cacheRead { fields["cacheReadCostPerMillionTokens"] = .number(cacheRead) }
    if let cacheWrite { fields["cacheWriteCostPerMillionTokens"] = .number(cacheWrite) }
    return .object(fields)
  }

  static func table(_ json: JSON?) -> [String: ModelPrice] {
    (json?.object ?? [:]).compactMapValues { price in
      guard let input = price["inputCostPerMillionTokens"]?.number, let output = price["outputCostPerMillionTokens"]?.number
      else { return nil }
      return ModelPrice(
        input: input, output: output, cacheRead: price["cacheReadCostPerMillionTokens"]?.number,
        cacheWrite: price["cacheWriteCostPerMillionTokens"]?.number)
    }
  }
}

enum PriceField: CaseIterable {
  case input, output, cacheRead, cacheWrite

  var label: String {
    switch self {
    case .input: "Input"
    case .output: "Output"
    case .cacheRead: "Cache read"
    case .cacheWrite: "Cache write"
    }
  }

  var isOptional: Bool { self == .cacheRead || self == .cacheWrite }

  func text(of price: ModelPrice) -> String {
    let value: Double? =
      switch self {
      case .input: price.input
      case .output: price.output
      case .cacheRead: price.cacheRead
      case .cacheWrite: price.cacheWrite
      }
    guard let value else { return "" }
    return Int(exactly: value).map(String.init) ?? String(value)
  }
}

struct PriceDraft: Equatable, Identifiable {
  var id: String
  var model: String
  var isNew = false
  /// Only the cells that were edited.
  var values: [PriceField: String] = [:]
  /// The edited "Map to". Nil keeps each server's mapping; blank removes it.
  var alias: String?
  var removed = false

  var isEmpty: Bool {
    let blank = { (text: String) in text.trimmingCharacters(in: .whitespaces).isEmpty }
    return isNew && blank(model) && blank(alias ?? "") && values.values.allSatisfy(blank)
  }
}

struct PriceTarget: Equatable, Identifiable {
  var id: String
  var label: String
  var prices: [String: ModelPrice]?
  /// Nil when the server is too old to map models.
  var aliases: [String: String]?
  var unavailable: String?
}

enum PriceChange: Equatable {
  /// Nil removes the custom price or the mapping.
  case price(String, ModelPrice?)
  case alias(String, String?)
}

enum PriceIssue: Equatable {
  case modelId, sameModel, invalid, mapped, cycle
  case required(PriceField)

  func message(_ targets: [String]) -> String {
    let names = targets.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    switch self {
    case .modelId: return "Enter a model ID."
    case .sameModel: return "Map to a different model."
    case .invalid: return "Use non-negative numbers for prices."
    case .required(let field): return targets.isEmpty ? "\(field.label) is required." : "\(field.label) is required on \(names)."
    case .cycle: return targets.isEmpty ? "Model mappings cannot form a cycle." : "Model mappings cannot form a cycle on \(names)."
    case .mapped:
      return targets.count == 1
        ? "\(names) maps this model. Remove it from \"Apply to\" or clear its mapping first."
        : "\(names) map this model. Remove them from \"Apply to\" or clear their mappings first."
    }
  }
}

enum PriceRate: Equatable {
  case blank, invalid
  case value(Double)

  /// Takes a comma as a decimal mark. A rate too small to hold is refused rather than saved as free.
  init(_ text: String) {
    var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let comma = raw.firstIndex(of: ",") { raw.replaceSubrange(comma...comma, with: ".") }
    if raw.isEmpty {
      self = .blank
      return
    }
    guard raw.wholeMatch(of: /(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?/) != nil else {
      self = .invalid
      return
    }
    let mantissa = raw.split(whereSeparator: { $0 == "e" || $0 == "E" }).first ?? ""
    let isZero = !mantissa.contains { "123456789".contains($0) }
    let value = strtod(raw, nil)
    self = !value.isFinite || value < 0 || (value == 0 && !isZero) ? .invalid : .value(value)
  }
}

struct PriceRowError: Equatable {
  var message: String
  /// Only required prices are missing, as while the row is being filled in.
  var incomplete: Bool
}

enum PriceRules {
  /// Blank required prices and bad numbers give nil.
  static func parse(_ model: String, _ values: [PriceField: String]) -> (model: String, price: ModelPrice)? {
    let model = model.trimmingCharacters(in: .whitespaces)
    if model.isEmpty { return nil }
    var rates: [PriceField: Double] = [:]
    for field in PriceField.allCases {
      switch PriceRate(values[field] ?? "") {
      case .invalid: return nil
      case .blank: if !field.isOptional { return nil }
      case .value(let value): rates[field] = value
      }
    }
    return (model, ModelPrice(input: rates[.input]!, output: rates[.output]!, cacheRead: rates[.cacheRead], cacheWrite: rates[.cacheWrite]))
  }

  private static func form(_ price: ModelPrice?) -> [PriceField: String] {
    Dictionary(uniqueKeysWithValues: PriceField.allCases.map { ($0, price.map($0.text(of:)) ?? "") })
  }

  /// What a cell shows when it is not being edited, for all chosen servers together.
  static func cell(_ targets: [PriceTarget], model: String, field: PriceField) -> (value: String, placeholder: String) {
    if targets.contains(where: { $0.prices == nil }) { return ("", "Unavailable") }
    let values = targets.map { $0.prices?[model].map(field.text(of:)) }
    if values.contains(where: { $0 != values[0] }) { return ("", "Mixed") }
    let value = values.first ?? nil
    return (value ?? "", value == nil ? "Automatic" : field.isOptional ? "Input rate" : "0.00")
  }

  static func aliasCell(_ targets: [PriceTarget], model: String) -> (value: String, placeholder: String) {
    if targets.contains(where: { $0.aliases == nil }) { return ("", "Unavailable") }
    let values = targets.map { $0.aliases?[model] ?? "" }
    if values.contains(where: { $0 != values[0] }) { return ("", "Mixed") }
    return (values.first ?? "", "None")
  }

  static func changes(_ target: PriceTarget, _ drafts: [PriceDraft]) -> (changes: [PriceChange], errors: [String: PriceIssue]) {
    var changes: [PriceChange] = []
    var errors: [String: PriceIssue] = [:]
    let blank = { (text: String) in text.trimmingCharacters(in: .whitespaces).isEmpty }
    for draft in drafts where !draft.isEmpty {
      let model = draft.model.trimmingCharacters(in: .whitespaces)
      let currentAlias = target.aliases?[model]
      let currentPrice = target.prices?[model]
      if draft.removed {
        if currentPrice != nil { changes.append(.price(model, nil)) }
        if currentAlias != nil { changes.append(.alias(model, nil)) }
        continue
      }
      let alias = (draft.alias ?? currentAlias ?? "").trimmingCharacters(in: .whitespaces)
      if !alias.isEmpty {
        if draft.alias == nil, draft.values.values.contains(where: { !blank($0) }) {
          errors[draft.id] = .mapped
        } else if model.isEmpty {
          errors[draft.id] = .modelId
        } else if alias == model {
          errors[draft.id] = .sameModel
        } else {
          if alias != currentAlias { changes.append(.alias(model, alias)) }
          if currentPrice != nil { changes.append(.price(model, nil)) }
        }
        continue
      }
      if currentAlias != nil { changes.append(.alias(model, nil)) }
      if currentAlias != nil || !draft.isNew, currentPrice == nil, draft.values.values.allSatisfy(blank) { continue }
      let original = form(currentPrice)
      let edited = original.merging(draft.values) { $1 }
      guard let parsed = parse(model, edited) else {
        let missing = PriceField.allCases.first { !$0.isOptional && blank(edited[$0] ?? "") }
        // A typed non-number is reported even while another price is blank.
        let allRead = PriceField.allCases.allSatisfy { PriceRate(edited[$0] ?? "") != .invalid }
        errors[draft.id] = model.isEmpty ? .modelId : allRead && missing != nil ? .required(missing!) : .invalid
        continue
      }
      if form(parsed.price) != original { changes.append(.price(parsed.model, parsed.price)) }
    }
    // Checked on the final batch, so clearing a mapping and reversing it in one save stays valid.
    var aliases = target.aliases ?? [:]
    for case .alias(let model, let alias) in changes { aliases[model] = alias }
    for draft in drafts where !draft.removed && errors[draft.id] == nil {
      var model = draft.model.trimmingCharacters(in: .whitespaces)
      var seen: Set<String> = []
      while let next = aliases[model] {
        if !seen.insert(model).inserted {
          errors[draft.id] = .cycle
          break
        }
        model = next
      }
    }
    return (changes, errors)
  }

  /// One message per row covering every chosen server.
  static func errors(_ targets: [PriceTarget], _ drafts: [PriceDraft]) -> [String: PriceRowError] {
    let checked = targets.filter { $0.unavailable == nil && $0.prices != nil }
    var found: [String: [(issue: PriceIssue, labels: [String])]] = [:]
    for target in checked {
      for (id, issue) in changes(target, drafts).errors {
        if let index = found[id]?.firstIndex(where: { $0.issue == issue }) {
          found[id]![index].labels.append(target.label)
        } else {
          found[id, default: []].append((issue, [target.label]))
        }
      }
    }
    return found.mapValues { issues in
      PriceRowError(
        message: issues.map { issue, labels in
          // A mapping lives on particular servers, so its message always says which.
          issue.message(issue != .mapped && labels.count == checked.count ? [] : labels)
        }.joined(separator: " "),
        incomplete: issues.allSatisfy { if case .required = $0.issue { true } else { false } })
    }
  }

  /// The settings patch for one server's changes, or nil when there is nothing to send.
  static func patch(_ changes: [PriceChange]) -> JSON? {
    var prices: [String: JSON] = [:]
    var aliases: [String: JSON] = [:]
    for change in changes {
      switch change {
      case .price(let model, let price): prices[model] = price?.json ?? .null
      case .alias(let model, let alias): aliases[model] = JSON(alias)
      }
    }
    var patch: [String: JSON] = [:]
    if !prices.isEmpty { patch["usagePriceOverrides"] = .object(prices) }
    if !aliases.isEmpty { patch["usageModelAliases"] = .object(aliases) }
    return patch.isEmpty ? nil : .object(patch)
  }
}
