import O2Core
import QuickLook
import SwiftUI
import T3Kit

struct Shelf: View {
  @Environment(AppModel.self) private var model
  @Bindable var draft: Draft

  var body: some View {
    if !above.isEmpty || !draft.files.isEmpty || draft.fresh {
      ScrollView(.horizontal) {
        HStack(spacing: 10) {
          if draft.fresh {
            Label("New session", systemImage: "sparkles")
            remove("New session") { draft.fresh = false; draft.save(model) }
          }
          ForEach(above) { context in
            HStack(spacing: 4) {
              Label(context.label, systemImage: ContextCard.symbol(context.kind)).help(context.label)
              remove(context.label) { model.contexts.removeAll { $0.id == context.id } }
            }
          }
          ForEach(draft.files) { file in
            HStack(spacing: 5) {
              if let image = file.thumbnail {
                Button { draft.preview = file.source } label: {
                  Image(nsImage: image).resizable().scaledToFit().frame(width: 36, height: 36)
                }.accessibilityLabel("Preview \(file.name)")
              }
              VStack(alignment: .leading, spacing: 2) {
                Button(file.name) { draft.preview = file.source }.disabled(file.source == nil)
                if file.serverId != model.server?.id {
                  Text("Attached on a different machine").foregroundStyle(.secondary)
                } else if file.failure != nil || file.expired {
                  if file.source != nil {
                    Button(file.expired ? "Expired — Retry" : "Failed — Retry", systemImage: "arrow.clockwise") { draft.retry(file, model) }
                      .foregroundStyle(.red).help(file.failure ?? "The upload expired.")
                  } else { Text("Attach again").foregroundStyle(.secondary) }
                } else if file.attachment == nil {
                  ProgressView(value: file.progress).frame(width: 90).accessibilityLabel("Uploading \(file.name)")
                }
              }
              remove(file.name) { draft.remove(file, model) }
            }
            .help(file.failure ?? file.name)
          }
        }.lineLimit(1).truncationMode(.middle).buttonStyle(.borderless).font(.callout)
      }
      .scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.top, 12)
      .quickLookPreview($draft.preview)
    }
  }

  /// Pictures and files that came back with an earlier message. Other things are named in the text.
  private var above: [DraftContext] { model.contexts.filter { DraftContext.onShelf($0.kind) } }

  private func remove(_ name: String, _ action: @escaping () -> Void) -> some View {
    Button("Remove \(name)", systemImage: "xmark.circle.fill", action: action)
      .labelStyle(.iconOnly).foregroundStyle(.secondary).help("Remove")
  }
}

/// What a reference in the text stands for.
struct ContextCard: View {
  @Environment(AppModel.self) private var model
  let item: DraftContext
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(item.label).font(.headline)
      if !words.isEmpty {
        ScrollView {
          VStack(alignment: .leading) { ForEach(words, id: \.self) { Text($0).textSelection(.enabled) } }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 240)
      }
      if let panel = source(item) {
        Button("Open Source") { close(); model.show(panel) }
      }
    }.padding().frame(width: 360)
  }

  private var words: [String] {
    let own = ["text", "comment", "diff", "htmlPreview", "path", "pageUrl"].compactMap { item.fields[$0]?.string }
    return (own + [item.fields["citation"]?["text"]?.string ?? quote(item)].compactMap(\.self)).filter { !$0.isEmpty && $0 != item.label }
  }

  /// All the words of a quote, which its link carries.
  private func quote(_ item: DraftContext) -> String? {
    guard item.kind == "quote", let link = item.fields["link"]?.string,
      let match = link.firstMatch(of: /\((t3-citation:\/\/[^\s()]+)\)$/) else { return nil }
    return Quote(link: String(match.1))?.text
  }

  static func symbol(_ kind: String) -> String {
    switch kind {
    case "image": "photo"
    case "quote": "text.quote"
    case "review-comment": "text.bubble"
    case "thread": "bubble.left"
    case "environment": "desktopcomputer"
    case "terminal": "terminal"
    case "response": "quote.opening"
    case "element", "preview-annotation": "safari"
    default: "doc"
    }
  }

  private func source(_ item: DraftContext) -> Panel? {
    let fields = item.fields
    if let number = fields["pullRequest"]?["number"]?.int { return Panel(.pullRequest, String(number)) }
    if let path = fields["filePath"]?.string ?? fields["path"]?.string { return Panel(.file, path, title: item.label) }
    if let id = fields["threadId"]?.string ?? fields["citation"]?["threadId"]?.string { return Panel(.thread, id, title: item.label) }
    if let page = fields["pageUrl"]?.string { return Panel(.browser, page) }
    if item.kind == "terminal" { return Panel(.terminal, fields["terminalId"]?.string ?? "") }
    return nil
  }
}

struct QueueView: View {
  @Environment(AppModel.self) private var model
  let draft: Draft

  var body: some View {
    if let thread = model.openThread, !thread.detail.queued.isEmpty {
      let rows = thread.detail.queued
      ScrollView {
        VStack(spacing: 6) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            let text = Message.readable(row.text)
            let isEdited = draft.editing?.run == row.id
            HStack {
              Label(text, systemImage: isEdited ? "pencil" : "clock").labelStyle(.titleAndIcon).lineLimit(1)
                .foregroundStyle(isEdited ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)).help(text)
              Spacer()
              if let active = thread.detail.activeRun {
                Button("Send Now", systemImage: "arrow.up") {
                  model.run(.sendQueuedNow(threadId: thread.id.id, runId: row.id, activeRunId: active.id))
                }.help("Send Now").disabled(isEdited)
              } else if index == 0 {
                Button("Resume") { draft.queueCommand("queue.resume", model) }.labelStyle(.titleOnly)
              }
              Button("Edit", systemImage: "pencil") { Task { await draft.edit(row.id, model) } }
                .help("Edit").disabled(draft.editing != nil)
              Menu("Move", systemImage: "arrow.up.arrow.down") {
                Button("Move Up") { draft.move(row.id, before: rows[index - 1].id, model) }.disabled(index == 0)
                Button("Move Down") { draft.move(row.id, before: rows[safe: index + 2]?.id, model) }.disabled(index == rows.count - 1)
              }.menuIndicator(.hidden).fixedSize().disabled(rows.count < 2).help("Move")
              Button("Remove", systemImage: "xmark") {
                if isEdited { draft.cancelEdit(model) }
                model.run(.unqueue(threadId: thread.id.id, runId: row.id))
              }.help("Remove")
            }
            .frame(height: 22)
            .accessibilityElement(children: .contain).accessibilityLabel("Queued message \(index + 1), \(text)")
          }
        }.padding(.horizontal, 14)
      }
      .frame(height: CGFloat(min(4, rows.count)) * 28 - 6).padding(.top, 12)
      .buttonStyle(.borderless).labelStyle(.iconOnly)
    }
  }
}
