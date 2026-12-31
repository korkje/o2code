import AppKit
import SwiftUI
import T3Kit

/// Where a text comes from: what `#12` in it means, and who can read its pictures.
package struct TextHost {
  let page: URL?
  let server: Server?
  let folder: String
  let repository: String

  /// `page` is the repository's web page, `folder` its place on the server.
  package init(page: URL?, server: Server?, folder: String, repository: String) {
    (self.page, self.server, self.folder, self.repository) = (page, server, folder, repository)
  }
}

extension EnvironmentValues {
  @Entry package var textHost: TextHost?
}

/// A description or comment as GitHub would lay it out.
package struct HostText: View {
  let source: String
  package init(_ source: String) { self.source = source }
  @Environment(\.textHost) private var host
  @State private var blocks: [Prose.Block] = []

  package var body: some View {
    Blocks(blocks: blocks)
      .textSelection(.enabled)
      .task(id: source) {
        let result = await Self.render(source, base: host?.page)
        if !Task.isCancelled { blocks = result }
      }
  }

  @concurrent static func render(_ source: String, base: URL?) async -> [Prose.Block] { Prose.blocks(source, base: base) }
}

private struct Blocks: View {
  let blocks: [Prose.Block]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(block) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func view(_ block: Prose.Block) -> some View {
    switch block {
    case .paragraph(let text): Text(text).fixedSize(horizontal: false, vertical: true)
    case .heading(let level, let text):
      Text(text).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
        .padding(.top, 4).accessibilityAddTraits(.isHeader)
    case .code(let text):
      ScrollView(.horizontal) {
        Text(text).font(.system(.callout, design: .monospaced)).padding(8)
      }.background(.quinary, in: .rect(cornerRadius: 6))
    case .table(let rows): TableBlock(rows: rows)
    case .item(let marker, let depth, let text):
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(marker).foregroundStyle(.secondary).frame(minWidth: 14, alignment: .trailing)
        Text(text).fixedSize(horizontal: false, vertical: true)
      }.padding(.leading, CGFloat(depth - 1) * 20)
    case .quote(let inner):
      HStack(spacing: 10) {
        RoundedRectangle(cornerRadius: 1.5).fill(.quaternary).frame(width: 3)
        Blocks(blocks: inner).foregroundStyle(.secondary)
      }.fixedSize(horizontal: false, vertical: true)
    case .details(let summary, let inner):
      DisclosureGroup(summary) { Blocks(blocks: inner).padding(.top, 6) }
    case .picture(let url, let name): HostPicture(url: url, name: name)
    case .rule: Divider()
    }
  }
}

private struct TableBlock: View {
  let rows: [[AttributedString]]
  @State private var width = 0.0

  var body: some View {
    let columns = rows.map(\.count).max() ?? 0
    if columns > 0 {
      // Many columns scroll sideways; they never widen the page.
      ScrollView(.horizontal) {
        TableLayout(columns: columns, width: max(width, Double(columns) * 76)) {
          ForEach(Array(rows.enumerated()), id: \.offset) { row, cells in
            ForEach(0..<columns, id: \.self) { column in
              Text(column < cells.count ? cells[column] : "").bold(row == 0)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          ForEach(1..<max(rows.count, 1), id: \.self) { _ in Divider() }
        }.font(.callout)
      }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
    }
  }
}

/// Columns keep their natural width while they fit; only the widest ones give way, evenly.
nonisolated struct TableLayout: Layout {
  let columns: Int
  let width: Double
  private static let gap = 14.0
  private static let rowGap = 11.0

  static func widths(_ ideal: [Double], fitting available: Double) -> [Double] {
    guard ideal.reduce(0, +) > available else { return ideal }
    var left = available
    var cap = 0.0
    for (index, width) in ideal.sorted().enumerated() {
      let share = left / Double(ideal.count - index)
      if width > share { cap = share; break }
      left -= width
    }
    return ideal.map { min($0, max(cap, 40)) }
  }

  private func measure(_ subviews: Subviews) -> (widths: [Double], heights: [Double]) {
    let rows = (subviews.count + 1) / (columns + 1)
    let cells = subviews.prefix(rows * columns)
    var ideal = [Double](repeating: 0, count: columns)
    for (index, cell) in cells.enumerated() {
      ideal[index % columns] = max(ideal[index % columns], cell.sizeThatFits(.unspecified).width.rounded(.up))
    }
    let gaps = Self.gap * Double(columns - 1)
    let widths = Self.widths(ideal, fitting: width - gaps)
    var heights = [Double](repeating: 0, count: rows)
    for (index, cell) in cells.enumerated() {
      let height = cell.sizeThatFits(.init(width: widths[index % columns], height: nil)).height
      heights[index / columns] = max(heights[index / columns], height)
    }
    return (widths, heights)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let (widths, heights) = measure(subviews)
    return CGSize(width: widths.reduce(0, +) + Self.gap * Double(columns - 1),
                  height: heights.reduce(0, +) + Self.rowGap * Double(max(heights.count - 1, 0)))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (widths, heights) = measure(subviews)
    var y = bounds.minY
    for (row, height) in heights.enumerated() {
      var x = bounds.minX
      for (column, width) in widths.enumerated() {
        subviews[row * columns + column].place(at: CGPoint(x: x, y: y), proposal: .init(width: width, height: height))
        x += width + Self.gap
      }
      y += height
      if row < heights.count - 1 {
        subviews[heights.count * columns + row].place(
          at: CGPoint(x: bounds.minX, y: y + Self.rowGap / 2), anchor: .leading,
          proposal: .init(width: bounds.width, height: nil))
        y += Self.rowGap
      }
    }
  }
}

/// A picture attached on the host, read through the server with its sign-in, as T3 does.
private struct HostPicture: View {
  let url: URL
  let name: String
  @Environment(\.textHost) private var host
  @State private var image: NSImage?
  @State private var failed = false
  private static let cache = NSCache<NSURL, NSImage>()

  var body: some View {
    Group {
      if let image {
        Button { NSWorkspace.shared.open(url) } label: {
          Image(nsImage: image).resizable().scaledToFit()
            .frame(maxWidth: min(image.size.width, 640), maxHeight: 420, alignment: .leading)
        }.buttonStyle(.plain).help(name.isEmpty ? "Open in Browser" : name)
          .accessibilityLabel(name.isEmpty ? "Picture" : name)
      } else if failed {
        Link(name.isEmpty ? "Open Attachment" : name, destination: url)
      } else {
        ProgressView().controlSize(.small)
      }
    }.task(id: url) {
      image = Self.cache.object(forKey: url as NSURL)
      guard image == nil else { return }
      image = await load()
      if let image { Self.cache.setObject(image, forKey: url as NSURL) }
      failed = image == nil
    }
  }

  private func load() async -> NSImage? {
    guard let host, let server = host.server, let connection = server.connection else { return nil }
    let resource: JSON = [
      "_tag": "github-media", "cwd": .string(host.folder),
      "url": .string(url.absoluteString), "repository": .string(host.repository),
    ]
    guard let result = try? await connection.call("assets.createUrl", ["resource": resource]),
      let path = result["relativeUrl"]?.string, let target = URL(string: path, relativeTo: server.session.server.base) else { return nil }
    return await Self.fetch(target)
  }

  /// An attachment can also be a long video, which is not worth reading to find that out.
  @concurrent private static func fetch(_ url: URL) async -> NSImage? {
    guard let (bytes, response) = try? await URLSession.shared.bytes(from: url),
      (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType?.hasPrefix("image/") == true,
      response.expectedContentLength < 30_000_000 else { return nil }
    var data = Data()
    do {
      for try await byte in bytes {
        data.append(byte)
        if data.count > 30_000_000 { return nil }
      }
    } catch { return nil }
    return NSImage(data: data)
  }
}
