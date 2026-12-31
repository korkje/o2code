import Foundation

/// A JSON value. The wire is read through this rather than strict `Codable` types, so a field a
/// newer server adds, drops or reshapes costs one missing value instead of a failed snapshot.
public enum JSON: Sendable, Hashable {
  case null
  case bool(Bool)
  case number(Double)
  case string(String)
  case array([JSON])
  case object([String: JSON])

  public subscript(key: String) -> JSON? {
    if case .object(let fields) = self { fields[key] } else { nil }
  }

  public var string: String? { if case .string(let value) = self { value } else { nil } }
  public var number: Double? { if case .number(let value) = self { value } else { nil } }
  public var int: Int? { number.flatMap { Int(exactly: $0.rounded()) } }
  public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
  public var array: [JSON]? { if case .array(let value) = self { value } else { nil } }
  public var object: [String: JSON]? { if case .object(let value) = self { value } else { nil } }
  public var isNull: Bool { self == .null }
  public var date: Date? { string.flatMap(JSON.parseDate) }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
  ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral
{
  public init(stringLiteral value: String) { self = .string(value) }
  public init(booleanLiteral value: Bool) { self = .bool(value) }
  public init(integerLiteral value: Int) { self = .number(Double(value)) }
  public init(arrayLiteral elements: JSON...) { self = .array(elements) }
  public init(dictionaryLiteral elements: (String, JSON)...) {
    self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
  }
  /// `null` for a missing string.
  public init(_ value: String?) { self = value.map(JSON.string) ?? .null }
}

extension JSON {
  /// A change to an object as T3 sends it: fields to set, and names of fields to drop.
  public func patched(set: JSON?, reset: JSON?) -> JSON {
    guard case .object(var fields) = self else { return set ?? self }
    for (key, value) in set?.object ?? [:] { fields[key] = value }
    for key in (reset?.array ?? []).compactMap(\.string) { fields[key] = nil }
    return .object(fields)
  }
}

// MARK: - Dates

extension JSON {
  private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let whole = Date.ISO8601FormatStyle()

  public static func parseDate(_ text: String) -> Date? {
    (try? fractional.parse(text)) ?? (try? whole.parse(text))
  }

  public static func date(_ value: Date) -> JSON { .string(fractional.format(value)) }
}

// MARK: - Writing

extension JSON {
  public func serialized() -> String {
    var out = ""
    write(to: &out)
    return out
  }

  private func write(to out: inout String) {
    switch self {
    case .null: out += "null"
    case .bool(let value): out += value ? "true" : "false"
    case .number(let value):
      if let whole = Int64(exactly: value) { out += String(whole) } else { out += value.isFinite ? String(value) : "null" }
    case .string(let value): JSON.quote(value, to: &out)
    case .array(let values):
      out += "["
      for (index, value) in values.enumerated() {
        if index > 0 { out += "," }
        value.write(to: &out)
      }
      out += "]"
    case .object(let fields):
      out += "{"
      for (index, key) in fields.keys.sorted().enumerated() {
        if index > 0 { out += "," }
        JSON.quote(key, to: &out)
        out += ":"
        fields[key]!.write(to: &out)
      }
      out += "}"
    }
  }

  private static func quote(_ value: String, to out: inout String) {
    out += "\""
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
      default: out.unicodeScalars.append(scalar)
      }
    }
    out += "\""
  }
}

// MARK: - Reading

extension JSON {
  public struct ParseError: Error, CustomStringConvertible {
    public let offset: Int
    public var description: String { "Invalid JSON at byte \(offset)" }
  }

  public static func parse(_ data: Data) throws -> JSON {
    try data.withUnsafeBytes { raw in
      var parser = Parser(bytes: raw.bindMemory(to: UInt8.self))
      let value = try parser.value(depth: 0)
      parser.skipSpace()
      guard parser.index == parser.bytes.count else { throw ParseError(offset: parser.index) }
      return value
    }
  }

  public static func parse(_ text: String) throws -> JSON { try parse(Data(text.utf8)) }

  /// Snapshots of long threads run to tens of megabytes, so this reads UTF-8 bytes directly
  /// instead of going through `JSONSerialization` and its bridged objects.
  private struct Parser {
    let bytes: UnsafeBufferPointer<UInt8>
    var index = 0

    init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

    func fail() -> ParseError { ParseError(offset: index) }

    mutating func skipSpace() {
      while index < bytes.count, bytes[index] == 0x20 || (bytes[index] >= 0x09 && bytes[index] <= 0x0D) { index += 1 }
    }

    mutating func value(depth: Int) throws -> JSON {
      guard depth < 512 else { throw fail() }
      skipSpace()
      guard index < bytes.count else { throw fail() }
      switch bytes[index] {
      case UInt8(ascii: "{"):
        index += 1
        var fields: [String: JSON] = [:]
        skipSpace()
        if take("}") { return .object(fields) }
        while true {
          skipSpace()
          let key = try string()
          skipSpace()
          guard take(":") else { throw fail() }
          fields[key] = try value(depth: depth + 1)
          skipSpace()
          if take(",") { continue }
          guard take("}") else { throw fail() }
          return .object(fields)
        }
      case UInt8(ascii: "["):
        index += 1
        var values: [JSON] = []
        skipSpace()
        if take("]") { return .array(values) }
        while true {
          values.append(try value(depth: depth + 1))
          skipSpace()
          if take(",") { continue }
          guard take("]") else { throw fail() }
          return .array(values)
        }
      case UInt8(ascii: "\""): return .string(try string())
      case UInt8(ascii: "t"): try word("true"); return .bool(true)
      case UInt8(ascii: "f"): try word("false"); return .bool(false)
      case UInt8(ascii: "n"): try word("null"); return .null
      default: return try numberValue()
      }
    }

    mutating func take(_ character: Unicode.Scalar) -> Bool {
      guard index < bytes.count, bytes[index] == UInt8(ascii: character) else { return false }
      index += 1
      return true
    }

    mutating func word(_ text: StaticString) throws {
      let length = text.utf8CodeUnitCount
      guard index + length <= bytes.count, memcmp(bytes.baseAddress! + index, text.utf8Start, length) == 0
      else { throw fail() }
      index += length
    }

    mutating func numberValue() throws -> JSON {
      let start = index
      while index < bytes.count {
        switch bytes[index] {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."),
          UInt8(ascii: "e"), UInt8(ascii: "E"):
          index += 1
          continue
        default: break
        }
        break
      }
      let text = String(decoding: bytes[start..<index], as: UTF8.self)
      guard !text.isEmpty, let value = Double(text) else { throw fail() }
      return .number(value)
    }

    mutating func string() throws -> String {
      guard take("\"") else { throw fail() }
      let start = index
      while index < bytes.count, bytes[index] != UInt8(ascii: "\""), bytes[index] != UInt8(ascii: "\\") { index += 1 }
      guard index < bytes.count else { throw fail() }
      if bytes[index] == UInt8(ascii: "\"") {
        defer { index += 1 }
        return String(decoding: bytes[start..<index], as: UTF8.self)
      }
      var buffer = Array(bytes[start..<index])
      while index < bytes.count {
        let byte = bytes[index]
        index += 1
        if byte == UInt8(ascii: "\"") { return String(decoding: buffer, as: UTF8.self) }
        guard byte == UInt8(ascii: "\\") else {
          buffer.append(byte)
          continue
        }
        guard index < bytes.count else { throw fail() }
        let escape = bytes[index]
        index += 1
        switch escape {
        case UInt8(ascii: "n"): buffer.append(0x0A)
        case UInt8(ascii: "t"): buffer.append(0x09)
        case UInt8(ascii: "r"): buffer.append(0x0D)
        case UInt8(ascii: "b"): buffer.append(0x08)
        case UInt8(ascii: "f"): buffer.append(0x0C)
        case UInt8(ascii: "u"):
          var code = try hex()
          if code >= 0xD800, code < 0xDC00, index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"),
            bytes[index + 1] == UInt8(ascii: "u")
          {
            let mark = index
            index += 2
            let low = try hex()
            if low >= 0xDC00, low < 0xE000 { code = 0x10000 + (code - 0xD800) << 10 + (low - 0xDC00) } else { index = mark }
          }
          buffer.append(contentsOf: String(Unicode.Scalar(code) ?? "\u{FFFD}").utf8)
        case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): buffer.append(escape)
        default: throw fail()
        }
      }
      throw fail()
    }

    mutating func hex() throws -> UInt32 {
      guard index + 4 <= bytes.count, let code = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
      else { throw fail() }
      index += 4
      return code
    }
  }
}
