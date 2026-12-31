import T3Kit
import Testing

@testable import Usage

// The cases of T3's usagePriceForm, usagePriceTable and usagePriceTargets tests.

private let price = ModelPrice(input: 2, output: 8)

private func target(_ name: String, _ prices: [String: ModelPrice], _ aliases: [String: String]? = [:]) -> PriceTarget {
  PriceTarget(id: name, label: name, prices: prices, aliases: aliases)
}

private func draft(_ values: [PriceField: String], removed: Bool = false) -> PriceDraft {
  PriceDraft(id: "model:example", model: "example", values: values, removed: removed)
}

@Suite struct PriceTests {
  @Test func keepsFreeCacheTokensApartFromBlankOnes() {
    let parsed = PriceRules.parse("example-model", [.input: "2", .output: "8", .cacheRead: "0", .cacheWrite: " "])
    #expect(parsed?.price == ModelPrice(input: 2, output: 8, cacheRead: 0))
  }

  @Test(arguments: ["", "$2"]) func rejectsBadRequiredPrices(_ input: String) {
    #expect(PriceRules.parse("example-model", [.input: input, .output: "8"]) == nil)
  }

  @Test func refusesRatesTooSmallToHold() {
    #expect(PriceRate("1e-400") == .invalid)
    #expect(PriceRate("0,1e-400") == .invalid)
    #expect(PriceRate("0e-324") == .value(0))
    #expect(PriceRate("0.000e-999") == .value(0))
    #expect(PriceRate("5e-324") == .value(5e-324))
    #expect(PriceRate("1,5") == .value(1.5))
    #expect(PriceRate("-1") == .invalid)
  }

  @Test func changesOnlyTheEditedColumns() {
    let edits = [draft([.input: "3"])]
    let a = PriceRules.changes(
      target("a", ["example": ModelPrice(input: 2, output: 8, cacheRead: 0), "untouched": price]), edits)
    let b = PriceRules.changes(target("b", ["example": ModelPrice(input: 2, output: 10)]), edits)
    #expect(a.changes == [.price("example", ModelPrice(input: 3, output: 8, cacheRead: 0))])
    #expect(b.changes == [.price("example", ModelPrice(input: 3, output: 10))])
  }

  @Test func batchesNewRowsAndResets() {
    let new = PriceDraft(
      id: "new:1", model: "  vendor/Model  ", isNew: true, values: [.input: "2", .output: "8", .cacheRead: "0", .cacheWrite: ""])
    let plan = PriceRules.changes(target("a", ["example": price]), [draft([:], removed: true), new])
    #expect(plan.errors.isEmpty)
    #expect(plan.changes == [.price("example", nil), .price("vendor/Model", ModelPrice(input: 2, output: 8, cacheRead: 0))])
  }

  @Test func leavesAutomaticAndMappedModelsAloneWhenASharedCellIsCleared() {
    let edits = [draft([.cacheRead: ""])]
    let custom = PriceRules.changes(target("a", ["example": ModelPrice(input: 2, output: 8, cacheRead: 1)]), edits)
    let automatic = PriceRules.changes(target("b", [:]), edits)
    let mapped = PriceRules.changes(target("c", [:], ["example": "other-model"]), edits)
    #expect(custom.changes == [.price("example", price)] && custom.errors.isEmpty)
    #expect(automatic.changes.isEmpty && automatic.errors.isEmpty)
    #expect(mapped.changes.isEmpty && mapped.errors.isEmpty)
  }

  @Test func refusesPriceEditsOnAMappedModel() {
    let mapped = PriceRules.changes(target("b", [:], ["example": "other-model"]), [draft([.cacheRead: "1"])])
    #expect(mapped.changes.isEmpty)
    #expect(mapped.errors["model:example"] == .mapped)
  }

  @Test func namesServersOnlyWhenAnErrorIsNotOnAll() {
    let new = PriceDraft(id: "new:1", model: "new-model", isNew: true, values: [.input: "0.09"])
    let bad = PriceDraft(id: "new:2", model: "other-model", isNew: true, values: [.input: " ."])
    let errors = PriceRules.errors([target("a", [:]), target("b", [:])], [new, bad])
    #expect(errors["new:1"] == PriceRowError(message: "Output is required.", incomplete: true))
    #expect(errors["new:2"] == PriceRowError(message: "Use non-negative numbers for prices.", incomplete: false))
    let mixed = PriceRules.errors(
      [target("a", [:]), target("b", [:], ["example": "other-model"]), target("c", [:])], [draft([.cacheRead: "1"])])
    #expect(
      mixed["model:example"]
        == PriceRowError(
          message: "Input is required on a and c. b maps this model. Remove it from \"Apply to\" or clear its mapping first.",
          incomplete: false))
  }

  @Test func refusesMappingCycles() {
    let drafts = [PriceDraft(id: "1", model: "b", isNew: true, alias: "a")]
    #expect(PriceRules.changes(target("x", [:], ["a": "b"]), drafts).errors["1"] == .cycle)
  }

  @Test func showsMixedAndAutomaticCells() {
    let both = [target("a", ["m": price]), target("b", ["m": ModelPrice(input: 3, output: 8)])]
    #expect(PriceRules.cell(both, model: "m", field: .input) == ("", "Mixed"))
    #expect(PriceRules.cell(both, model: "m", field: .output) == ("8", "0.00"))
    #expect(PriceRules.cell(both, model: "m", field: .cacheRead) == ("", "Input rate"))
    #expect(PriceRules.cell(both, model: "other", field: .input) == ("", "Automatic"))
    #expect(PriceRules.aliasCell(both, model: "m") == ("", "None"))
    #expect(PriceRules.aliasCell([target("a", [:], nil)], model: "m") == ("", "Unavailable"))
  }

  @Test func sendsAllChangesInOnePatch() {
    let patch = PriceRules.patch([.price("new-model", price), .price("example", nil), .alias("x", "y")])
    #expect(
      patch == [
        "usagePriceOverrides": [
          "new-model": ["inputCostPerMillionTokens": 2, "outputCostPerMillionTokens": 8], "example": .null,
        ],
        "usageModelAliases": ["x": "y"],
      ])
    #expect(PriceRules.patch([]) == nil)
  }
}
