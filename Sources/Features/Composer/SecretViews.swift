import O2Core
import SwiftUI

/// The keys that were caught in a paste and wait to be secured or removed.
struct PendingKeys: View {
  @Environment(AppModel.self) private var model
  let draft: Draft

  var body: some View {
    if !draft.keys.isEmpty {
      HStack(spacing: 10) {
        ScrollView(.horizontal) {
          HStack(spacing: 10) {
            ForEach(draft.keys) { item in
              let duplicate = draft.isDuplicate(item, model)
              let popup = "secret.\(item.id)"
              Button(item.name, systemImage: duplicate ? "exclamationmark.triangle.fill" : "key.fill") { draft.popup = popup }
                .symbolRenderingMode(.multicolor)
                .help(duplicate ? "Duplicate key name" : "Not secured yet")
                .accessibilityLabel(duplicate ? "Duplicate key, \(item.name)" : "Pending key, \(item.name)")
                .popover(isPresented: draft.popover(popup, popup + ".confirm"), arrowEdge: .top) {
                  KeyDetails(draft: draft, item: item).environment(model)
                }
            }
          }.lineLimit(1).truncationMode(.middle).buttonStyle(.borderless)
        }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
        if draft.securing { ProgressView().controlSize(.mini).accessibilityLabel("Securing") }
        Button(draft.keys.count == 1 ? "Secure Key" : "Secure All (\(draft.keys.count))") { Task { await draft.secureKeys(model) } }
          .buttonStyle(.borderedProminent).controlSize(.small).fixedSize()
          .disabled(draft.securing || draft.hasDuplicates(model) || !draft.canStoreSecrets(model))
      }
      .font(.callout).disabled(draft.sending).padding(.horizontal, 14).padding(.top, 12)
    }
  }
}

/// One waiting key: its name, a masked look at it and what can be done with it.
private struct KeyDetails: View {
  @Environment(AppModel.self) private var model
  let draft: Draft
  let item: PastedKey
  @State private var name = ""
  @State private var isShown = false

  var body: some View {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    VStack(alignment: .leading, spacing: 10) {
      if draft.popup?.hasSuffix(".confirm") == true {
        Text("The full key will appear in your draft and chat history if you send it.").fixedSize(horizontal: false, vertical: true)
        HStack {
          Spacer()
          Button("Cancel") { draft.popup = "secret.\(item.id)" }
          Button("Paste as Is", role: .destructive) { draft.pasteAsIs(item.id, model) }
        }
      } else {
        HStack {
          TextField("Key name", text: $name).labelsHidden().monospaced().onSubmit { draft.rename(item.id, to: trimmed, model) }
          if trimmed != item.name {
            Button("Rename") { draft.rename(item.id, to: trimmed, model) }.disabled(!draft.canRename(item, to: trimmed, model))
          }
        }
        HStack {
          Text(isShown ? item.value : "•••• •••• \(item.value.suffix(4))").monospaced().textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button(isShown ? "Hide \(item.name)" : "Show \(item.name)", systemImage: isShown ? "eye.slash" : "eye") { isShown.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help(isShown ? "Hide" : "Show")
        }
        if draft.isDuplicate(item, model) {
          HStack {
            Label("Duplicate key name", systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
            Spacer()
            Button("Replace Existing") { draft.replaceExisting(item.id, model) }
          }
        }
        Text(Secrets.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("Remove", role: .destructive) { draft.removeKey(item.id) }
          Spacer()
          Button("Paste as Is") { draft.popup = "secret.\(item.id).confirm" }
        }
      }
    }
    // The row of keys keeps to one line, which would cut the words here too.
    .lineLimit(nil).font(.callout).padding().frame(width: 320).disabled(draft.securing)
    .onAppear { name = item.name }
    .onChange(of: item.name) { _, value in name = value }
    .onDisappear { isShown = false }
  }
}

/// Asks for a key and its name, for `/secret`.
struct AddSecretSheet: View {
  let taken: [String]
  let add: (String, String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var value = ""
  @State private var name = ""
  @State private var isNamed = false
  @State private var isShown = false
  @FocusState private var isAtValue: Bool

  private var trimmedValue: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }
  private var problem: Secrets.NameProblem? { trimmedName.isEmpty ? nil : Secrets.problem(name: trimmedName, taken: taken) }
  private var isTooLong: Bool { trimmedValue.utf16.count > 4096 }
  private var canAdd: Bool { !trimmedValue.isEmpty && !isTooLong && !trimmedName.isEmpty && problem == nil }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Add a secret").font(.headline)
      Text(Secrets.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Form {
        HStack {
          Group {
            if isShown { TextField("Value", text: $value, prompt: Text("Paste the secret")) }
            else { SecureField("Value", text: $value, prompt: Text("Paste the secret")) }
          }.focused($isAtValue).accessibilityLabel("Value")
          Button(isShown ? "Hide Value" : "Show Value", systemImage: isShown ? "eye.slash" : "eye") { isShown.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.borderless).help(isShown ? "Hide" : "Show")
        }
        LabeledContent("Name") {
          TextField("Name", text: Binding(get: { name }, set: { if $0 != name { (name, isNamed) = ($0, true) } }), prompt: Text("API_KEY"))
            .labelsHidden().monospaced().autocorrectionDisabled()
        }
      }
      Group {
        if isTooLong { Text("A secret can be up to 4,096 characters.") }
        else if problem == .taken { Text("This message already has a key with that name.") }
        else if problem == .invalid { Text("Use letters, digits and underscores, starting with a letter or underscore.") }
      }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Add to Message") {
          add(trimmedName, trimmedValue)
          value = ""
          dismiss()
        }.keyboardShortcut(.defaultAction).disabled(!canAdd)
      }
    }
    .padding(20).frame(width: 420)
    .onAppear { isAtValue = true }
    .onChange(of: value) { _, _ in if !isNamed { name = Secrets.detect(value)?.name ?? "" } }
    .onDisappear { value = "" }
  }
}
