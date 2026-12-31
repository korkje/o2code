import Foundation

/// The picture of a project, as chosen in T3 Code or, without a choice, made from its name.
public enum ProjectIcon: Hashable, Sendable {
  case monogram(String, Tint)
  /// A shape from the Lucide icon set, by name.
  case lucide(String, Tint)
  case emoji(String)

  /// T3's colours, in its order: the automatic colour depends on it.
  public enum Tint: String, CaseIterable, Sendable {
    case gray, red, orange, amber, yellow, lime, green, emerald, teal, cyan, sky, blue, indigo, violet, purple, fuchsia, pink, rose
  }

  /// What T3 shows for threads without a project.
  public static let noProject = ProjectIcon.lucide("message-square-dashed", .gray)

  /// Nil for no choice, and for kinds that came after this version.
  init?(_ json: JSON) {
    let tint = Tint(rawValue: json["color"]?.string ?? "") ?? .blue
    switch json["kind"]?.string {
    case "monogram":
      guard let text = json["text"]?.string else { return nil }
      self = .monogram(text, tint)
    case "lucide":
      // Older servers stored a monogram inside a Lucide icon.
      if let text = json["monogramText"]?.string ?? json["monogram"]?.string {
        self = .monogram(text, tint)
      } else if let name = json["name"]?.string {
        self = .lucide(name, tint)
      } else {
        return nil
      }
    case "emoji":
      guard let emoji = json["emoji"]?.string else { return nil }
      self = .emoji(emoji)
    default: return nil
    }
  }

  var json: JSON {
    switch self {
    case .monogram(let text, let tint): ["kind": "monogram", "text": .string(text), "color": .string(tint.rawValue)]
    case .lucide(let name, let tint): ["kind": "lucide", "name": .string(name), "color": .string(tint.rawValue)]
    case .emoji(let emoji): ["kind": "emoji", "emoji": .string(emoji)]
    }
  }

  /// The letters and colour T3 makes up from a name.
  public static func automatic(for name: String) -> ProjectIcon { .monogram(letters(for: name), tint(for: name)) }

  static func letters(for name: String) -> String {
    let words = words(in: name.precomposedStringWithCompatibilityMapping)
    guard let word = words.first, let first = word.first else { return "PR" }
    if first.isEastAsian { return String(first) }
    let second = word.dropFirst().first { $0.unicodeScalars.contains(where: \.isNumeral) }
      ?? (words.count > 1 ? words.last?.first : word.last) ?? first
    return capital(first) + capital(second)
  }

  static func tint(for name: String) -> Tint {
    let key = name.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let sum = (key.isEmpty ? "project" : key).unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % Tint.allCases.count }
    return Tint.allCases[sum]
  }

  /// Runs of letters and digits, with the marks that belong to them.
  private static func words(in text: String) -> [String] {
    var words: [String] = []
    var word = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      let isMark = scalar.properties.generalCategory.isMark
      if scalar.isLetter || scalar.isNumeral || (isMark && !word.isEmpty) {
        word.append(scalar)
      } else if !word.isEmpty {
        words.append(String(word))
        word = String.UnicodeScalarView()
      }
    }
    if !word.isEmpty { words.append(String(word)) }
    return words
  }

  /// One letter, also where the capital form has two, as for ß.
  private static func capital(_ letter: Character) -> String { letter.uppercased().prefix(1).description }
}

extension Unicode.Scalar {
  fileprivate var isLetter: Bool {
    switch properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
    default: false
    }
  }
  fileprivate var isNumeral: Bool {
    switch properties.generalCategory {
    case .decimalNumber, .letterNumber, .otherNumber: true
    default: false
    }
  }
}

extension Unicode.GeneralCategory {
  fileprivate var isMark: Bool { self == .nonspacingMark || self == .spacingMark || self == .enclosingMark }
}

extension Character {
  /// Chinese, Japanese and Korean, where one sign is enough.
  fileprivate var isEastAsian: Bool {
    guard let value = unicodeScalars.first?.value else { return false }
    return switch value {
    case 0x1100...0x11FF, 0x3005...0x3007, 0x3021...0x3029, 0x3031...0x30FF, 0x3130...0x318F, 0x31F0...0x31FF, 0x3400...0x4DBF,
      0x4E00...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0x20000...0x323AF: true
    default: false
    }
  }
}
