import AppKit
import O2Core
import T3Kit

/// A key that was caught or typed in and is not stored yet. It is only in memory, never in the
/// text, the saved draft or the stash.
struct PastedKey: Identifiable {
  let id: Int
  var name: String
  let value: String
  /// The pasted line, for pasting it as it is after all.
  let text: String
}

/// Where the key from the sheet goes in the message, and the names it may not have.
struct AddingSecret: Identifiable {
  let id = UUID()
  var text: String
  var offset: Int
  var taken: [String]
}

extension Draft {
  /// What the machines said about keeping pasted keys out of chat.
  static var storesSecrets: [String: Bool] = [:]

  func canStoreSecrets(_ model: AppModel) -> Bool {
    // Reading the config makes views look again once it has arrived.
    _ = config
    return model.server.map { Self.storesSecrets[$0.id] == true } ?? false
  }

  private func savedNames(_ model: AppModel) -> [String] { Secrets.saved(in: model.draft).map(\.name) }

  /// Whether a pending key has the name of one before it.
  func isDuplicate(_ item: PastedKey, _ model: AppModel) -> Bool {
    savedNames(model).contains(item.name) || keys.prefix { $0.id != item.id }.contains { $0.name == item.name }
  }

  func hasDuplicates(_ model: AppModel) -> Bool { !keys.isEmpty && keys.contains { isDuplicate($0, model) } }

  /// A saved key's file is on the machine that stored it.
  func secretsAreElsewhere(_ model: AppModel) -> Bool {
    secretServer != nil && secretServer != model.server?.id && !savedNames(model).isEmpty
  }

  /// Why the message cannot be sent, for its keys.
  func secretBlock(_ model: AppModel) -> String? {
    if !keys.isEmpty {
      return hasDuplicates(model) ? "Resolve duplicate key names before sending." : "Secure or remove pending keys before sending."
    }
    return secretsAreElsewhere(model) ? "This message has keys saved on another machine." : nil
  }

  func catchKeys(_ found: [Secrets.Found]) {
    for item in found {
      keys.append(PastedKey(id: (keys.last?.id ?? 0) + 1, name: item.name, value: item.value, text: item.text))
    }
  }

  func startAddingSecret(_ model: AppModel, at offset: Int? = nil) {
    guard canStoreSecrets(model), !sending else { return }
    let text = field?.draft === self ? field?.string ?? model.draft : model.draft
    adding = AddingSecret(
      text: text, offset: offset ?? min(cursor, text.utf16.count), taken: savedNames(model) + keys.map(\.name))
  }

  /// A key from the sheet is stored at once, with any that wait beside it.
  func add(_ name: String, value: String, from sheet: AddingSecret, _ model: AppModel) async {
    // A pasted `NAME=value` line saves only the key.
    let key = Secrets.detect(value)?.value ?? value
    catchKeys([.init(name: name, value: key, text: key)])
    await secureKeys(model, at: sheet)
  }

  /// Stores the waiting keys on the server and puts their references in the message.
  func secureKeys(_ model: AppModel, at place: AddingSecret? = nil) async {
    guard model.composerKey == key, canStoreSecrets(model), !hasDuplicates(model) else { return }
    if securing { secureAgain = true; return }
    guard let server = model.server, let connection = server.connection else { model.problem = Secrets.failed; return }
    securing = true
    // The server only uses the thread's id to tell the files apart, so a new thread has any.
    let thread = model.selectedThread?.id ?? UUID().uuidString.lowercased()
    var stored: [(id: Int, name: String, reference: String)] = []
    for item in keys {
      // The error is not shown or kept, since it could hold what was sent.
      let reply = try? await connection.call("secrets.storePasted", ["threadId": JSON(thread), "value": JSON(item.value)])
      // The keys keep waiting if the person has left.
      guard model.composerKey == key, model.server === server else { (securing, secureAgain) = (false, false); return }
      guard let file = reply?["file"]?.string else { model.problem = Secrets.failed; break }
      stored.append((item.id, item.name, Secrets.reference(item.name, file: file)))
    }
    var taken = Set(savedNames(model))
    let ready = stored.filter { item in keys.contains { $0.id == item.id } && taken.insert(item.name).inserted }
    if !ready.isEmpty {
      let text = field?.draft === self ? field?.string : model.draft
      // Where the sheet was opened from, unless the message has changed since.
      insert(ready.map(\.reference).joined(separator: " ") + " ", at: place?.text == text ? place?.offset : nil, model)
      let done = Set(ready.map(\.id))
      keys.removeAll { done.contains($0.id) }
      secretServer = server.id
      save(model)
    }
    securing = false
    if secureAgain {
      secureAgain = false
      await secureKeys(model)
    }
  }

  /// Puts words in the message with a space before them: at `offset`, or at the end.
  private func insert(_ words: String, at offset: Int?, _ model: AppModel) {
    let field = field.flatMap { $0.draft === self && $0.window != nil ? $0 : nil }
    let value = (field?.string ?? model.draft) as NSString
    let at = offset ?? value.length
    let space = at > 0 && !(UnicodeScalar(value.character(at: at - 1)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false)
    let text = (space ? " " : "") + words
    let range = NSRange(location: at, length: 0)
    if let field { field.insertText(text, replacementRange: range) }
    else { model.draft = value.replacingCharacters(in: range, with: text) }
  }

  func removeKey(_ id: Int) {
    keys.removeAll { $0.id == id }
    popup = nil
  }

  func canRename(_ item: PastedKey, to name: String, _ model: AppModel) -> Bool {
    name != item.name && Secrets.problem(name: name, taken: savedNames(model) + keys.map(\.name)) == nil
  }

  func rename(_ id: Int, to name: String, _ model: AppModel) {
    guard let index = keys.firstIndex(where: { $0.id == id }), canRename(keys[index], to: name, model) else { return }
    keys[index].name = name
  }

  func pasteAsIs(_ id: Int, _ model: AppModel) {
    guard let item = keys.first(where: { $0.id == id }) else { return }
    removeKey(id)
    insert(item.text, at: nil, model)
  }

  /// Takes out the earlier key that has this one's name.
  func replaceExisting(_ id: Int, _ model: AppModel) {
    guard let item = keys.first(where: { $0.id == id }) else { return }
    if let saved = Secrets.saved(in: model.draft).first(where: { $0.name == item.name }) {
      if let field, field.draft === self { field.insertText("", replacementRange: saved.range) }
      else { model.draft = (model.draft as NSString).replacingCharacters(in: saved.range, with: "") }
    } else if let first = keys.first(where: { $0.name == item.name }), first.id != id {
      removeKey(first.id)
    }
  }
}
