import AppKit
import Foundation
import O2Core
import T3Kit
import Testing

@testable import Composer

/// Cases from T3's secretRequest.test.ts. The keys are made up and put together here, so that no
/// scanner takes a line of this file for a real one.
private let letters = String(repeating: "aB3dEF5gH7jK9mN1pQ2rS4tU6vW8xY0zA", count: 8)
private func base62(_ length: Int) -> String { String(letters.prefix(length)) }
private func hex(_ length: Int) -> String { String(String(repeating: "0123456789abcdef", count: 8).prefix(length)) }
private let github = "gh" + "p_" + base62(36)
private let google = "AI" + "za" + base62(35)
private let saved = Secrets.reference("API_KEY", file: "/x/secrets/files/" + hex(32))

@Suite struct SecretRuleTests {
  @Test func namesAKnownShape() {
    let router = "sk-or-" + "v1-" + hex(64)
    #expect(Secrets.detect(router + "\n") == .init(name: "OPENROUTER_API_KEY", value: router))
    #expect(Secrets.detect(github)?.name == "GITHUB_TOKEN")
    #expect(Secrets.detect("sk-ant-" + "api03-" + base62(93) + "AA")?.name == "ANTHROPIC_API_KEY")
    #expect(Secrets.detect("sk-" + "proj-" + base62(74) + "T3Blbk" + "FJ" + base62(74))?.name == "OPENAI_API_KEY")
    #expect(Secrets.detect("h" + "f_" + String(String(repeating: "aBCdefGH", count: 5).prefix(34)))?.name == "HF_TOKEN")
    #expect(Secrets.detect(google)?.name == "GOOGLE_API_KEY")
  }

  @Test func keepsTheNameOfOneAssignment() {
    let key = "gs" + "k_" + base62(52)
    #expect(Secrets.detect("MY_GROQ=\"\(key)\"") == .init(name: "MY_GROQ", value: key))
    #expect(Secrets.detect("GOOGLE_API_KEY=" + google)?.name == "GOOGLE_API_KEY")
  }

  @Test func takesOnlyTheKeyLinesOutOfAPaste() {
    let assignment = "export GITHUB_TOKEN = \"\(github)\" # primary"
    let second = "gh" + "p_9" + base62(35)
    let published = "VITE_KEY=" + google
    let paste = Secrets.detectAll("# config\r\n\(assignment)\r\n\(published)\r\n\(second)\r\nPORT=3000")
    #expect(paste?.secrets == [
      .init(name: "GITHUB_TOKEN", value: github, text: assignment), .init(name: "GITHUB_TOKEN", value: second, text: second),
    ])
    #expect(paste?.text == "# config\r\n\(published)\r\nPORT=3000")
    #expect(Secrets.detectAll(github + "\n\n")?.text == "")
    #expect(Secrets.detectAll("nothing here") == nil)
  }

  @Test func leavesPublishedNamesAlone() {
    for name in ["NEXT_PUBLIC_FIREBASE_API_KEY", "VITE_GOOGLE_MAPS_KEY", "EXPO_PUBLIC_KEY"] {
      #expect(Secrets.detect(name + "=" + google) == nil, "\(name)")
    }
  }

  @Test func leavesEverythingElseAlone() {
    let router = "sk-or-" + "v1-" + hex(64)
    let texts = [
      "a7f3c9e1b2d4f6a8c0e2b4d6f8a0c2e4b6d8f0a2", "3f2b8c1e-9d4a-4b7e-8f6c-2a1d0e9b7c5f", "https://openrouter.ai/keys",
      "Here is my key: " + router, router + " " + router, "const key = process.env.OPENROUTER_API_KEY;",
      "sk-" + "proj-this-is-the-name-of-a-very-long-project-slug", "sk-" + "proj-My-Project-2024-backend-service-deployment-config",
      "sk-ant-" + "api03-" + String(String(repeating: "My-Readable-Project-Name-2024-", count: 4).prefix(93)) + "AA",
      "sk_" + "test_RunIntegrationSuiteV2Final", "h" + "f_DownloadPretrainedWeightsV2Local12",
      "gh" + "p_" + String(repeating: "a", count: 36), "API_KEY=" + hex(40), base62(48),
    ]
    for text in texts { #expect(Secrets.detect(text) == nil, "\(text)") }
  }

  @Test func checksNames() {
    #expect(Secrets.problem(name: "API_KEY", taken: []) == nil)
    #expect(Secrets.problem(name: "API_KEY", taken: ["API_KEY"]) == .taken)
    #expect(Secrets.problem(name: "1KEY", taken: []) == .invalid)
    #expect(Secrets.problem(name: String(repeating: "a", count: 65), taken: []) == .invalid)
    #expect(Secrets.problem(name: github, taken: []) == .invalid)
  }

  @Test func findsSavedReferences() {
    let text = "use \(saved) here"
    #expect(Secrets.saved(in: text) == [.init(name: "API_KEY", range: NSRange(location: 4, length: saved.utf16.count))])
    #expect(Secrets.readable(text) == "use API_KEY here")
    #expect(Message.readable(text) == "use API_KEY here")
    #expect(Secrets.saved(in: "API_KEY (saved in `/tmp/elsewhere`; read it inside commands and never print it)").isEmpty)
    let links = Links.find(text as NSString)
    #expect(links.map(\.isSecret) == [true])
    #expect(links.first?.lock == 11)
  }

  @Test func offersTheCommandWhereAKeyCanBeKept() {
    let without = Menus.slashRows(nil, query: "", .init()).map(\.title)
    #expect(!without.contains("/secret"))
    let with = Menus.slashRows(nil, query: "", .init(secret: true, fork: true)).map(\.title)
    #expect(with == ["/model", "/secret", "/fork"])
    // Like /model, it is offered inside a message too.
    #expect(Menus.slashRows(nil, query: "", .init(secret: true, atStart: false)).map(\.title) == ["/model", "/secret"])
  }
}

private func model() -> AppModel { AppModel(store: .init(url: URL(filePath: "/tmp/o2code-tests-no-session.json"))) }

@Suite(.serialized) struct SecretDraftTests {
  @Test func aWaitingKeyStopsSendingAndIsNeverSaved() async {
    let model = model()
    let draft = Draft(key: model.composerKey)
    model.draft = "look at this"
    draft.catchKeys([.init(name: "GITHUB_TOKEN", value: github, text: github)])
    #expect(draft.secretBlock(model) == "Secure or remove pending keys before sending.")
    #expect(!draft.canSend(model))
    #expect(!draft.snapshot(model).serialized().contains(github))
    await draft.send(model)
    #expect(model.problem == "Secure or remove pending keys before sending.")
    #expect(model.draft == "look at this")
    draft.stash(model)
    #expect(draft.keys.count == 1 && model.draft == "look at this")
    draft.clear(model)
    #expect(draft.keys.isEmpty)
  }

  @Test func aSavedKeyStaysOnItsMachine() {
    let model = model()
    let draft = Draft(key: model.composerKey)
    model.draft = saved
    draft.secretServer = "another machine"
    #expect(draft.secretBlock(model) == "This message has keys saved on another machine.")
    #expect(draft.snapshot(model)["secretServer"]?.string == "another machine")
    draft.clear(model)
    #expect(draft.secretServer == nil && draft.secretBlock(model) == nil)
  }

  @Test func sameNamesMustBeResolved() {
    let model = model()
    let draft = Draft(key: model.composerKey)
    model.draft = saved
    draft.catchKeys([.init(name: "API_KEY", value: github, text: github), .init(name: "OTHER", value: google, text: google)])
    #expect(draft.keys.map { draft.isDuplicate($0, model) } == [true, false])
    #expect(draft.secretBlock(model) == "Resolve duplicate key names before sending.")
    draft.rename(2, to: "API_KEY", model)
    #expect(draft.keys[1].name == "OTHER")
    draft.replaceExisting(1, model)
    #expect(model.draft.isEmpty && !draft.hasDuplicates(model))
    draft.pasteAsIs(2, model)
    #expect(model.draft == google)
    draft.removeKey(1)
    #expect(draft.keys.isEmpty && draft.secretBlock(model) == nil)
    draft.clear(model)
  }
}
