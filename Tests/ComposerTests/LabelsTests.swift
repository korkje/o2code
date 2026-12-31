import AppKit
import O2Core
import SwiftUI
import T3Kit
import Testing

@testable import Composer

/// What VoiceOver reads, from views hosted in a window that is never ordered in.
private func labels(_ view: some View) async throws -> [String] {
  // SwiftUI only builds its elements once something asks as an assistive app does.
  NSApplication.shared.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
  let host = NSHostingView(rootView: view)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: .borderless, backing: .buffered, defer: true)
  window.contentView = host
  host.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(300))
  var found: [String] = []
  func walk(_ element: AnyObject, _ depth: Int) {
    guard depth < 60 else { return }
    let role = (element.accessibilityRole?() ?? nil)?.rawValue ?? ""
    if ["AXButton", "AXTextArea", "AXTextField", "AXCheckBox", "AXPopUpButton"].contains(role) {
      found.append((element.accessibilityLabel?() ?? nil) ?? (element.accessibilityTitle?() ?? nil) ?? "")
    }
    for child in (element.accessibilityChildren?() ?? nil) ?? [] { walk(child as AnyObject, depth + 1) }
  }
  walk(host, 0)
  return found
}

@Suite(.serialized) struct LabelsTests {
  @Test func everyControlOfTheBoxHasAName() async throws {
    let model = AppModel(store: .init(url: URL(filePath: "/tmp/o2code-tests-no-session.json")))
    model.contexts = [DraftContext(kind: "quote", label: "Edits replay", fields: ["link": "x"])]
    defer { model.contexts = [] }
    let found = try await labels(ComposerView(isRunning: false).environment(model))
    for name in ["Message", "Attach Files", "Plan", "Send", "Quote, Edits replay", "Remove Edits replay"] {
      #expect(found.contains(name), "\(name) in \(found)")
    }
    #expect(!found.contains(""))
  }

  @Test func theControlsForSecretsHaveNames() async throws {
    let model = AppModel(store: .init(url: URL(filePath: "/tmp/o2code-tests-no-session.json")))
    let draft = Draft(key: model.composerKey)
    draft.catchKeys([.init(name: "API_KEY", value: "made-up", text: "made-up")])
    let row = try await labels(PendingKeys(draft: draft).environment(model))
    for name in ["Pending key, API_KEY", "Secure Key"] { #expect(row.contains(name), "\(name) in \(row)") }
    let sheet = try await labels(AddSecretSheet(taken: []) { _, _ in })
    for name in ["Value", "Name", "Show Value", "Cancel", "Add to Message"] { #expect(sheet.contains(name), "\(name) in \(sheet)") }
    #expect(!row.contains(""), "\(row)")
    #expect(!sheet.contains(""), "\(sheet)")
  }

  @Test func menuRowsSayTheirDetail() async throws {
    let menu = Suggestions()
    menu.items = [Completion(id: "a", title: "/model", detail: "Switch response model", icon: "cpu", action: .model)]
    #expect(try await labels(CompletionList(menu: menu)).contains("/model, Switch response model"))
  }
}
