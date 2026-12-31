import AppKit
import O2Core
import SwiftUI
import T3Kit

package enum FilesFeature: FeatureModule {
  package static func add(to app: inout Extensions) {
    app.panel(.changes) { ChangesView(source: $0.value) }
  }
}

/// What the branch or one turn changed, live.
struct ChangesView: View {
  @Environment(AppModel.self) private var model
  /// Empty for the branch, else a thread id and a turn's number.
  let source: String
  @State private var diff: Diff?
  @State private var problem: String?

  private struct Request: Hashable {
    var source: String
    var folder: String?
    var counts: [Int]
  }

  var body: some View {
    VStack(spacing: 0) {
      if let turn {
        HStack {
          Text("Turn \(turn.number)").foregroundStyle(.secondary)
          Spacer()
          Button("Show All Changes") { model.show(.branchChanges) }.buttonStyle(.link)
        }
        .font(.callout).padding(.horizontal, 14).padding(.vertical, 7)
        Divider()
      }
      if let problem {
        ContentUnavailableView("Couldn’t Load Changes", systemImage: "exclamationmark.triangle", description: Text(problem))
      } else if let diff {
        if diff.files.isEmpty {
          ContentUnavailableView("No Changes", systemImage: "checkmark.circle").frame(maxHeight: .infinity)
        } else {
          DiffText(diff: diff)
        }
      } else {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    // The counts are part of the request, so the diff follows edits while the panel is open.
    .task(id: Request(source: source, folder: model.folder, counts: [model.git?.added ?? 0, model.git?.removed ?? 0])) { await load() }
  }

  private var turn: (threadId: String, number: Int)? {
    let parts = source.split(separator: " ")
    guard parts.count == 2, let number = Int(parts[1]) else { return nil }
    return (String(parts[0]), number)
  }

  private func load() async {
    guard let connection = model.server?.connection else { return }
    do {
      let next: Diff
      if let turn {
        next = try await connection.turnDiff(threadId: turn.threadId, turn: turn.number)
      } else if let folder = model.folder {
        next = try await connection.branchDiff(folder: folder)
      } else {
        next = Diff("")
      }
      guard !Task.isCancelled else { return }
      (diff, problem) = (next, nil)
    } catch {
      if !Task.isCancelled { problem = error.localizedDescription }
    }
  }
}

/// A diff as one text view, so it can be selected, searched and copied.
private struct DiffText: NSViewRepresentable {
  let diff: Diff

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSTextView.scrollableTextView()
    let view = NSTextView(usingTextLayoutManager: false)
    view.autoresizingMask = .width
    view.isVerticallyResizable = true
    view.isEditable = false
    view.drawsBackground = false
    view.usesFindBar = true
    view.textContainerInset = NSSize(width: 0, height: 10)
    view.textContainer?.lineFragmentPadding = 0
    view.setAccessibilityLabel("Changes")
    scroll.documentView = view
    scroll.drawsBackground = false
    return scroll
  }

  final class Coordinator { var shown: Diff? }
  func makeCoordinator() -> Coordinator { Coordinator() }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard context.coordinator.shown != diff, let view = scroll.documentView as? NSTextView else { return }
    context.coordinator.shown = diff
    view.textStorage?.setAttributedString(render())
  }

  /// More than this is slow to lay out and nobody reads it here.
  private static let lineLimit = 20_000

  private func render() -> NSAttributedString {
    let out = NSMutableAttributedString()
    var remaining = Self.lineLimit
    for file in diff.files where remaining > 0 {
      out.append(header(file))
      var index = 0
      let lines = file.lines.prefix(remaining)
      remaining -= lines.count
      while index < lines.count {
        let kind = lines[index].kind
        let end = lines[index...].firstIndex { $0.kind != kind } ?? lines.count
        out.append(group(lines[index..<end], kind))
        index = end
      }
    }
    if remaining <= 0 { out.append(NSAttributedString(string: "\nThe rest is too long to show here.\n", attributes: [.foregroundColor: NSColor.secondaryLabelColor])) }
    return out
  }

  private func header(_ file: Diff.File) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.firstLineHeadIndent = 14
    style.headIndent = 14
    style.paragraphSpacingBefore = 12
    style.paragraphSpacing = 6
    let out = NSMutableAttributedString(string: file.path, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor])
    let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    out.append(NSAttributedString(string: "  +\(file.added)", attributes: [.font: font, .foregroundColor: NSColor.systemGreen]))
    out.append(NSAttributedString(string: " −\(file.removed)\n", attributes: [.font: font, .foregroundColor: NSColor.systemRed]))
    out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: out.length))
    return out
  }

  private func group(_ lines: ArraySlice<Diff.Line>, _ kind: Diff.Line.Kind) -> NSAttributedString {
    let fill: NSColor = switch kind {
    case .added: .systemGreen.withAlphaComponent(0.14)
    case .removed: .systemRed.withAlphaComponent(0.14)
    case .hunk: .quaternarySystemFill
    case .context: .clear
    }
    let block = RoundedBlock(fill: fill, radius: 0, padding: .zero)
    let style = NSMutableParagraphStyle()
    style.firstLineHeadIndent = 14
    style.headIndent = 34
    style.lineSpacing = 2
    style.textBlocks = [block]
    let mark = switch kind { case .added: "+ "; case .removed: "− "; case .context: "  "; case .hunk: "" }
    return NSAttributedString(
      string: lines.map { mark + $0.text + "\n" }.joined(),
      attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular), .paragraphStyle: style,
        .foregroundColor: kind == .hunk ? NSColor.secondaryLabelColor : NSColor.labelColor,
      ])
  }
}
