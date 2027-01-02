import SwiftUI
import T3Kit

/// Shapes and logos that come with the app.
package enum IconSet {
  /// The Lucide shapes offered for a project or a group.
  package static let projectSymbols = [
    "folder", "code", "terminal", "globe", "database", "server", "box", "book-open", "rocket", "flask-conical", "wrench", "hammer",
    "bug", "palette", "smartphone", "shield", "bot", "zap", "star", "heart", "music", "camera", "shopping-cart", "cloud", "cpu",
  ]

  private struct Lucide: Decodable {
    var icons: [String: String]
    /// Older names, such as code-2 for code-xml.
    var aliases: [String: String]
  }

  private static let lucide: Lucide? = read("lucide.json")
  private static let agents: [String: [String: String]] = read("agents.json") ?? [:]
  private static var cache: [String: NSImage] = [:]

  /// A Lucide shape to be tinted, or nil when this version doesn't know the name.
  package static func lucide(_ name: String) -> NSImage? {
    cached("lucide/\(name)") {
      guard let shapes = lucide?.icons[name] ?? lucide?.aliases[name].flatMap({ lucide?.icons[$0] }) else { return nil }
      return Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="#000" \
        stroke-width="2" stroke-linecap="round" stroke-linejoin="round">\(shapes)</svg>
        """.utf8)
    }
  }

  /// The logo of an agent in its own colours, or nil for agents without one.
  package static func agent(_ driver: String, dark: Bool) -> NSImage? {
    cached("agent/\(driver)/\(dark)") {
      if driver == "antigravity" { return Resource.url("antigravity.png").flatMap { try? Data(contentsOf: $0) } }
      return agents[driver]?[dark ? "dark" : "light"].map { Data($0.utf8) }
    }
  }

  private static func cached(_ key: String, _ data: () -> Data?) -> NSImage? {
    if let image = cache[key] { return image }
    let image = data().flatMap { NSImage(data: $0) }
    cache[key] = image
    return image
  }

  private static func read<Value: Decodable>(_ name: String) -> Value? {
    Resource.url(name).flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
  }
}

/// Files that come with the app, from Sources/O2Core/Resources.
package enum Resource {
  /// In the app they are ordinary resources; a plain build keeps them in a bundle beside it.
  package static func url(_ name: String) -> URL? {
    Bundle.main.url(forResource: name, withExtension: nil)
      ?? Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources")
  }
}

/// What stands for a project in lists.
package enum ProjectPicture {
  case icon(ProjectIcon)
  case image(NSImage)
}

extension AppModel {
  /// The chosen icon, else an image from the project, else either from a clone on another machine,
  /// else letters from the name. The same order as in T3.
  package func picture(of project: Project?) -> ProjectPicture {
    guard let project else { return .icon(.automatic(for: "")) }
    if let own = ownPicture(of: project) { return own }
    if let repository = project.repository {
      for other in projects where other.repository == repository && other.ref != project.ref {
        if let borrowed = ownPicture(of: other) { return borrowed }
      }
    }
    return .icon(.automatic(for: project.title))
  }

  private func ownPicture(of project: Project) -> ProjectPicture? {
    if let icon = project.icon { return .icon(icon) }
    return server(project.serverId)?.images[project.id].map(ProjectPicture.image)
  }
}

package struct ProjectBadge: View {
  package let picture: ProjectPicture
  package init(picture: ProjectPicture) { self.picture = picture }

  package var body: some View {
    Group {
      switch picture {
      case .image(let image):
        Image(nsImage: image).resizable().interpolation(.high).scaledToFit().clipShape(.rect(cornerRadius: 3.5))
      case .icon(.monogram(let text, let tint)): Monogram(text: text).foregroundStyle(tint.color)
      case .icon(.lucide(let name, let tint)):
        // T3 also falls back to a folder.
        if let image = IconSet.lucide(name) ?? IconSet.lucide("folder") {
          Image(nsImage: image).resizable().renderingMode(.template).foregroundStyle(tint.color)
        }
      case .icon(.emoji(let emoji)): Text(emoji).font(.system(size: 11.5)).fixedSize()
      }
    }
    .frame(width: 15, height: 15)
    .accessibilityHidden(true)
  }
}

/// Letters fitted to a fixed width on a faint tile, with T3's measures.
private struct Monogram: View {
  let text: String

  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 16, y: size.height / 16)
      let tile = Path(roundedRect: CGRect(x: 0, y: 0, width: 16, height: 16), cornerRadius: 4)
      context.fill(tile, with: .style(.foreground.opacity(0.14)))
      let letters = context.resolve(Text(text).font(.system(size: 8.25, weight: .bold, design: .monospaced)).foregroundStyle(.foreground))
      let box = letters.measure(in: CGSize(width: 1000, height: 100))
      guard box.width > 0 else { return }
      context.translateBy(x: 8, y: 10.8)
      context.scaleBy(x: (text.count == 1 ? 6 : 12) / box.width, y: 1)
      context.draw(letters, at: CGPoint(x: 0, y: -letters.firstBaseline(in: box)), anchor: .top)
    }
  }
}

extension ProjectIcon.Tint {
  package var color: Color {
    let (light, dark) = Self.values[self] ?? (0x2C5CF2, 0x65A0FD)
    return Color(nsColor: NSColor(name: nil) { appearance in
      let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      let part = { (shift: Int) in CGFloat(value >> shift & 0xFF) / 255 }
      return NSColor(displayP3Red: part(16), green: part(8), blue: part(0), alpha: 1)
    })
  }

  /// T3's colours for light and dark, in Display P3.
  private static let values: [ProjectIcon.Tint: (Int, Int)] = [
    .gray: (0x4C5564, 0x9AA1AD),
    .red: (0xD42422, 0xEE6E6C),
    .orange: (0xE25706, 0xF28F36),
    .amber: (0xD37709, 0xF5BC1E),
    .yellow: (0xC68A0B, 0xF5C90F),
    .lime: (0x6FA317, 0xABE435),
    .green: (0x3EA34B, 0x66DC7E),
    .emerald: (0x35966A, 0x55D197),
    .teal: (0x359489, 0x52D2BE),
    .cyan: (0x3190B4, 0x4BD0EE),
    .sky: (0x2982CB, 0x4EB9FA),
    .blue: (0x2C5CF2, 0x65A0FD),
    .indigo: (0x4C3AED, 0x7E86FB),
    .violet: (0x7529F4, 0xA185FC),
    .purple: (0x8B21F1, 0xB87EFE),
    .fuchsia: (0xB715D6, 0xDD72FA),
    .pink: (0xD32475, 0xE96EB3),
    .rose: (0xD81A45, 0xF06E80),
  ]
}

/// The logo of the agent a thread runs with.
package struct AgentMark: View {
  @Environment(\.colorScheme) private var colorScheme
  package let driver: String
  package let name: String
  private let size: CGFloat
  package init(driver: String, name: String, size: CGFloat = 12) {
    self.driver = driver
    self.name = name
    self.size = size
  }

  package var body: some View {
    if let logo = IconSet.agent(driver, dark: colorScheme == .dark) {
      Image(nsImage: logo).resizable().interpolation(.high).scaledToFit().frame(width: size, height: size).help(name).accessibilityLabel(name)
    } else if !driver.isEmpty {
      Image(systemName: "cpu").imageScale(.small).help(name).accessibilityLabel(name)
    }
  }
}
