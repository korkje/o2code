import AppKit
import Foundation

/// Syntax colours for code, one line at a time. It knows nothing about the rest of the app, so messages
/// can use it too.
package nonisolated enum Syntax {
  package enum Kind: UInt8, Sendable {
    case keyword, type, string, number, comment, function, attribute, property, tag, heading, emphasis, link
  }

  /// `range` counts UTF-16 units, as `NSString` does.
  package struct Token: Equatable, Sendable {
    package var range: Range<Int>
    package var kind: Kind
  }

  /// What a line leaves open for the next one: a comment, a string, a fence or a `<script>`.
  package struct State: Equatable, Sendable {
    fileprivate var comment: (depth: Int, close: [UInt16], open: [UInt16])?
    fileprivate var string: (close: [UInt16], escapes: Bool, kind: Kind)?
    fileprivate var fence: (mark: [UInt16], language: Language?)?
    fileprivate var embedded: Language?
    fileprivate var isInTag = false
    fileprivate var yamlBlockIndent: Int?

    package init() {}

    package static func == (a: State, b: State) -> Bool {
      a.comment?.depth == b.comment?.depth && a.comment?.close == b.comment?.close && a.string?.close == b.string?.close
        && a.fence?.mark == b.fence?.mark && a.embedded == b.embedded && a.isInTag == b.isInTag && a.yamlBlockIndent == b.yamlBlockIndent
    }
  }

  package static func color(_ kind: Kind) -> NSColor {
    switch kind {
    case .keyword, .tag: .systemPink
    case .type: .systemPurple
    case .string: .systemRed
    case .number: .systemBlue
    case .comment: .secondaryLabelColor
    case .function: .systemIndigo
    case .attribute: .systemBrown
    case .property: .systemIndigo
    case .heading: .systemBlue
    case .emphasis: .systemPurple
    case .link: .linkColor
    }
  }

  // MARK: Languages

  package struct Language: Equatable, Sendable {
    fileprivate enum Family: Sendable { case code, json, yaml, toml, css, markup, markdown, shell, sql }
    package let name: String
    fileprivate var family = Family.code
    fileprivate var lineComments: [[UInt16]] = []
    fileprivate var blockComments: [(open: [UInt16], close: [UInt16])] = []
    fileprivate var nestsComments = false
    fileprivate var quotes: [UInt16] = []
    /// Delimiters that run over several lines, longest first.
    fileprivate var longStrings: [(open: [UInt16], close: [UInt16], escapes: Bool)] = []
    fileprivate var keywords: Set<String> = []
    fileprivate var types: Set<String> = []
    fileprivate var ignoresCase = false
    /// Words that start with a capital are types.
    fileprivate var capitalTypes = false
    fileprivate var atAttributes = false
    fileprivate var hashDirectives = false
    fileprivate var dollarNames = false
    fileprivate var markupInCode = false
    fileprivate var lifetimes = false

    package static func == (a: Language, b: Language) -> Bool { a.name == b.name }

    /// The language of a file, by its name. Nil for text without colours.
    package static func of(path: String) -> Language? {
      let file = path.split(separator: "/").last.map { $0.lowercased() } ?? ""
      switch file {
      case "dockerfile", "containerfile", "makefile", "gnumakefile", ".env", ".zshrc", ".bashrc", ".profile", ".gitignore", ".dockerignore":
        return shell
      case "gemfile", "rakefile", "podfile", "fastfile", "brewfile": return ruby
      case "cargo.lock", "poetry.lock", "uv.lock": return toml
      case "package.resolved", ".babelrc", ".eslintrc", ".prettierrc", "composer.lock", "flake.lock": return json
      default: break
      }
      if file.hasPrefix(".env.") || file.hasPrefix("dockerfile.") { return shell }
      guard let dot = file.lastIndex(of: ".") else { return nil }
      return named(String(file[file.index(after: dot)...]))
    }

    /// The language of a fence such as ```` ```ts ````, by name or extension.
    package static func named(_ name: String) -> Language? {
      switch name.lowercased() {
      case "swift": swift
      case "ts", "typescript", "mts", "cts": typescript
      case "tsx": tsx
      case "js", "javascript", "mjs", "cjs": javascript
      case "jsx": jsx
      case "json", "jsonc", "json5", "jsonl", "ndjson", "webmanifest": json
      case "py", "python", "pyi", "pyw": python
      case "go", "golang": go
      case "rs", "rust": rust
      case "c", "h": c
      case "cc", "cpp", "cxx", "hpp", "hh", "hxx", "c++", "m", "mm", "objc", "objective-c", "metal", "glsl", "cuda", "proto": cpp
      case "java": java
      case "kt", "kts", "kotlin", "gradle", "groovy", "scala": kotlin
      case "cs", "csharp", "c#": csharp
      case "rb", "ruby", "gemspec", "rake": ruby
      case "php", "phtml": php
      case "sh", "bash", "zsh", "shell", "fish", "env", "command", "console": shell
      case "sql", "psql", "mysql": sql
      case "html", "htm", "xml", "svg", "xhtml", "plist", "vue", "svelte", "astro", "xib", "storyboard", "entitlements", "csproj": html
      case "css": css
      case "scss", "sass", "less": scss
      case "yaml", "yml": yaml
      case "toml", "ini", "cfg", "conf", "properties", "editorconfig": toml
      case "md", "markdown", "mdx", "mdown", "mkd": markdown
      default: nil
      }
    }

    private static func units(_ text: String) -> [UInt16] { Array(text.utf16) }
    private static func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }

    private static func cStyle(_ name: String, keywords: String, types: String = "") -> Language {
      var language = Language(name: name)
      language.lineComments = [units("//")]
      language.blockComments = [(units("/*"), units("*/"))]
      language.quotes = units("\"'")
      language.keywords = words(keywords)
      language.types = words(types)
      language.capitalTypes = true
      return language
    }

    private static func long(_ open: String, _ close: String, escapes: Bool = true) -> (open: [UInt16], close: [UInt16], escapes: Bool) {
      (units(open), units(close), escapes)
    }

    private static let swift: Language = {
      var language = cStyle(
        "swift",
        keywords: "actor any as associatedtype async await borrowing break case catch class consuming continue convenience default defer deinit didSet do dynamic else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let macro mutating nil nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat required rethrows return self Self sending set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet")
      language.nestsComments = true
      language.quotes = units("\"")
      language.longStrings = [long("\"\"\"", "\"\"\"")]
      language.atAttributes = true
      language.hashDirectives = true
      return language
    }()

    private static let ecmaKeywords =
      "abstract accessor any as asserts async await boolean break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in infer instanceof interface is keyof let module namespace never new null number object of out override package private protected public readonly require return satisfies set static string super switch symbol this throw true try type typeof undefined unique unknown var void while with yield"

    private static func ecma(_ name: String, markup: Bool) -> Language {
      var language = cStyle(name, keywords: ecmaKeywords)
      language.longStrings = [long("`", "`")]
      language.atAttributes = true
      language.markupInCode = markup
      return language
    }

    private static let typescript = ecma("typescript", markup: false)
    private static let tsx = ecma("tsx", markup: true)
    private static let javascript = ecma("javascript", markup: false)
    private static let jsx = ecma("jsx", markup: true)

    private static let json: Language = {
      var language = Language(name: "json")
      language.family = .json
      language.lineComments = [units("//")]
      language.blockComments = [(units("/*"), units("*/"))]
      language.quotes = units("\"")
      language.keywords = words("true false null")
      return language
    }()

    private static let python: Language = {
      var language = Language(name: "python")
      language.lineComments = [units("#")]
      language.quotes = units("\"'")
      language.longStrings = [long("\"\"\"", "\"\"\""), long("'''", "'''")]
      language.keywords = words(
        "False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return self try type while with yield")
      language.types = words("bool bytes dict float int list object set str tuple")
      language.capitalTypes = true
      language.atAttributes = true
      return language
    }()

    private static let go: Language = {
      var language = cStyle(
        "go",
        keywords: "break case chan const continue default defer else fallthrough false for func go goto if import interface map nil package range return select struct switch true type var iota",
        types: "any bool byte comparable complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16 uint32 uint64 uintptr")
      language.longStrings = [long("`", "`", escapes: false)]
      return language
    }()

    private static let rust: Language = {
      var language = cStyle(
        "rust",
        keywords: "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type union unsafe use where while",
        types: "bool char f32 f64 i8 i16 i32 i64 i128 isize str u8 u16 u32 u64 u128 usize")
      language.nestsComments = true
      language.quotes = units("\"'")
      language.lifetimes = true
      language.hashDirectives = true
      return language
    }()

    private static let cKeywords =
      "alignas alignof auto break case const constexpr continue default do else enum extern false for goto if inline nullptr register restrict return sizeof static static_assert struct switch thread_local true typedef union volatile while NULL"
    private static let cTypes = "bool char double float int int8_t int16_t int32_t int64_t long short signed size_t ssize_t uint8_t uint16_t uint32_t uint64_t unsigned void wchar_t id BOOL"

    private static let c: Language = {
      var language = cStyle("c", keywords: cKeywords, types: cTypes)
      language.hashDirectives = true
      return language
    }()

    private static let cpp: Language = {
      var language = cStyle(
        "cpp",
        keywords: cKeywords + " catch class co_await co_return co_yield concept consteval constinit decltype delete dynamic_cast explicit export final friend import mutable namespace new noexcept operator override private protected public reinterpret_cast requires static_cast template this throw try typeid typename using virtual nil self super YES NO",
        types: cTypes)
      language.hashDirectives = true
      language.atAttributes = true
      return language
    }()

    private static let java: Language = {
      var language = cStyle(
        "java",
        keywords: "abstract assert break case catch class const continue default do else enum extends false final finally for goto if implements import instanceof interface native new null package permits private protected public record return sealed static strictfp super switch synchronized this throw throws transient true try var void volatile while yield",
        types: "boolean byte char double float int long short")
      language.longStrings = [long("\"\"\"", "\"\"\"")]
      language.atAttributes = true
      return language
    }()

    private static let kotlin: Language = {
      var language = cStyle(
        "kotlin",
        keywords: "abstract actual annotation as break by catch class companion const constructor continue crossinline data def do else enum expect extends external false final finally for fun get if implicit import in infix init inline inner interface internal is lateinit match new noinline null object open operator out override package private protected public reified return sealed set super suspend tailrec this throw trait true try typealias val var vararg when where while yield")
      language.longStrings = [long("\"\"\"", "\"\"\"", escapes: false)]
      language.atAttributes = true
      language.nestsComments = true
      return language
    }()

    private static let csharp: Language = {
      var language = cStyle(
        "csharp",
        keywords: "abstract as async await base break case catch checked class const continue default delegate do else enum event explicit extern false finally fixed for foreach get goto if implicit in init interface internal is lock namespace new null operator out override params private protected public readonly record ref required return sealed set sizeof stackalloc static struct switch this throw true try typeof unchecked unsafe using value var virtual void volatile when where while with yield",
        types: "bool byte char decimal double dynamic float int long object sbyte short string uint ulong ushort")
      language.longStrings = [long("\"\"\"", "\"\"\"", escapes: false), long("@\"", "\"", escapes: false)]
      language.hashDirectives = true
      return language
    }()

    private static let ruby: Language = {
      var language = Language(name: "ruby")
      language.lineComments = [units("#")]
      language.blockComments = [(units("=begin"), units("=end"))]
      language.quotes = units("\"'`")
      language.keywords = words(
        "BEGIN END alias and attr_accessor attr_reader attr_writer begin break case class def defined do else elsif end ensure false for if in module next nil not or private protected public redo require require_relative rescue retry return self super then true undef unless until when while yield")
      language.capitalTypes = true
      language.dollarNames = true
      language.atAttributes = true
      return language
    }()

    private static let php: Language = {
      var language = cStyle(
        "php",
        keywords: "abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum extends false final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new null or print private protected public readonly require require_once return static switch throw trait true try unset use var while xor yield")
      language.lineComments = [units("//"), units("#")]
      language.dollarNames = true
      return language
    }()

    private static let shell: Language = {
      var language = Language(name: "shell")
      language.family = .shell
      language.lineComments = [units("#")]
      language.quotes = units("\"'`")
      language.keywords = words(
        "alias break case cd continue declare do done echo elif else esac eval exec exit export fi for function if in local read readonly return set shift source then trap typeset unset until while FROM RUN CMD COPY ADD ENV ARG EXPOSE ENTRYPOINT WORKDIR USER VOLUME LABEL")
      language.dollarNames = true
      return language
    }()

    private static let sql: Language = {
      var language = Language(name: "sql")
      language.family = .sql
      language.lineComments = [units("--")]
      language.blockComments = [(units("/*"), units("*/"))]
      language.quotes = units("'\"`")
      language.ignoresCase = true
      language.keywords = words(
        "add all alter and any as asc begin between by cascade case check column commit conflict constraint create cross default delete desc distinct do drop else end exists false for foreign from full function group having if in index inner insert intersect into is join key left like limit not nothing null offset on or order outer over partition primary references returning right rollback select set table then to transaction trigger true union unique update using values view when where window with")
      language.types = words(
        "bigint bigserial blob boolean bytea char date decimal double float int integer interval json jsonb numeric real serial smallint text time timestamp timestamptz uuid varchar")
      return language
    }()

    private static let html: Language = {
      var language = Language(name: "html")
      language.family = .markup
      language.blockComments = [(units("<!--"), units("-->"))]
      language.quotes = units("\"'")
      return language
    }()

    private static func stylesheet(_ name: String, lineComments: Bool) -> Language {
      var language = Language(name: name)
      language.family = .css
      language.blockComments = [(units("/*"), units("*/"))]
      if lineComments { language.lineComments = [units("//")] }
      language.quotes = units("\"'")
      return language
    }

    private static let css = stylesheet("css", lineComments: false)
    private static let scss = stylesheet("scss", lineComments: true)

    private static let yaml: Language = {
      var language = Language(name: "yaml")
      language.family = .yaml
      language.lineComments = [units("#")]
      language.quotes = units("\"'")
      language.keywords = words("true false null yes no on off True False Null")
      return language
    }()

    private static let toml: Language = {
      var language = Language(name: "toml")
      language.family = .toml
      language.lineComments = [units("#"), units(";")]
      language.quotes = units("\"'")
      language.longStrings = [long("\"\"\"", "\"\"\""), long("'''", "'''", escapes: false)]
      language.keywords = words("true false")
      return language
    }()

    fileprivate static let markdown: Language = {
      var language = Language(name: "markdown")
      language.family = .markdown
      language.blockComments = [(units("<!--"), units("-->"))]
      return language
    }()

    fileprivate static let inScript = javascript
    fileprivate static let inStyle = css
  }

  // MARK: Reading

  /// Longer lines are shown plain: they are minified files, and colouring them costs more than it helps.
  package static let longestLine = 4_000

  /// The coloured parts of one line, and what it leaves open in `state`.
  package static func tokens(_ line: some StringProtocol, _ language: Language, state: inout State) -> [Token] {
    let units = Array(line.utf16)
    guard units.count <= longestLine else { return [] }
    var scanner = Scanner(line: units, state: state)
    scanner.scan(language)
    state = scanner.state
    return scanner.tokens
  }

  /// The coloured parts of every line of a text.
  package static func tokens(lines: some Sequence<some StringProtocol>, _ language: Language) -> [[Token]] {
    var state = State()
    return lines.map { tokens($0, language, state: &state) }
  }

  /// Colours `text` in place, for a fence in a message and the like.
  package static func colorize(_ text: NSMutableAttributedString, in range: NSRange, _ language: Language) {
    let source = (text.string as NSString).substring(with: range)
    var state = State()
    var offset = range.location
    // As `NSString` splits: Swift reads "\r\n" as one character.
    for line in source.components(separatedBy: "\n") {
      for token in tokens(line, language, state: &state) {
        text.addAttribute(
          .foregroundColor, value: color(token.kind),
          range: NSRange(location: offset + token.range.lowerBound, length: token.range.count))
      }
      offset += line.utf16.count + 1
    }
  }
}

// MARK: - Scanning

private nonisolated struct Scanner {
  let line: [UInt16]
  var state: Syntax.State
  var tokens: [Syntax.Token] = []
  private var index = 0

  init(line: [UInt16], state: Syntax.State) {
    self.line = line
    self.state = state
  }

  private static func unit(_ character: Unicode.Scalar) -> UInt16 { UInt16(character.value) }

  private func peek(_ offset: Int = 0) -> UInt16 { index + offset < line.count && index + offset >= 0 ? line[index + offset] : 0 }
  private func peekIs(_ character: Unicode.Scalar, _ offset: Int = 0) -> Bool { peek(offset) == Self.unit(character) }

  private func starts(_ prefix: [UInt16], at offset: Int? = nil) -> Bool {
    let start = offset ?? index
    guard start + prefix.count <= line.count else { return false }
    for (i, unit) in prefix.enumerated() where line[start + i] != unit { return false }
    return true
  }

  private mutating func add(_ kind: Syntax.Kind, from start: Int) {
    if index > start { tokens.append(.init(range: start..<index, kind: kind)) }
  }

  private static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }
  private static func isLetter(_ unit: UInt16) -> Bool {
    (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x5F || unit >= 0x80
  }
  private static func isWord(_ unit: UInt16) -> Bool { isLetter(unit) || isDigit(unit) }
  private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }

  private func nextNonSpace(from start: Int) -> UInt16 {
    var i = start
    while i < line.count, Self.isSpace(line[i]) { i += 1 }
    return i < line.count ? line[i] : 0
  }

  private var indent: Int { line.prefix { Self.isSpace($0) }.count }
  private var isBlank: Bool { indent == line.count }

  private func text(_ range: Range<Int>) -> String { String(decoding: line[range], as: UTF16.self) }

  mutating func scan(_ language: Syntax.Language) {
    switch language.family {
    case .markdown: markdown(language)
    case .markup: markup(language)
    default: code(language, until: nil)
    }
  }

  /// Finishes a comment or string left open by an earlier line.
  private mutating func resume() {
    if let comment = state.comment {
      let start = index
      var depth = comment.depth
      while index < line.count {
        if starts(comment.close) {
          index += comment.close.count
          depth -= 1
          if depth == 0 { break }
        } else if depth > 0, !comment.open.isEmpty, starts(comment.open) {
          index += comment.open.count
          depth += 1
        } else {
          index += 1
        }
      }
      add(.comment, from: start)
      state.comment = depth == 0 ? nil : (depth, comment.close, comment.open)
    } else if let string = state.string {
      let start = index
      if consume(until: string.close, escapes: string.escapes) { state.string = nil }
      add(string.kind, from: start)
    }
  }

  /// Moves past `close`. False when the line ends first.
  private mutating func consume(until close: [UInt16], escapes: Bool) -> Bool {
    while index < line.count {
      if escapes, peekIs("\\") {
        index = min(index + 2, line.count)
        continue
      }
      if starts(close) {
        index += close.count
        return true
      }
      index += 1
    }
    return false
  }

  private mutating func code(_ language: Syntax.Language, until end: [UInt16]?) {
    if language.family == .yaml, let block = state.yamlBlockIndent {
      if isBlank || indent > block {
        index = line.count
        add(.string, from: 0)
        return
      }
      state.yamlBlockIndent = nil
    }
    resume()
    // A statement's first word decides some things in YAML, TOML and CSS.
    if index == 0 {
      switch language.family {
      case .yaml: yamlKey()
      case .toml: tomlLine()
      case .shell, .code, .json, .css, .sql, .markup, .markdown: break
      }
    }
    while index < line.count {
      if let end, starts(end) { return }
      let start = index
      let unit = line[index]
      if Self.isSpace(unit) {
        index += 1
        continue
      }
      if comment(language) { continue }
      if string(language) { continue }
      if Self.isDigit(unit) || (unit == Self.unit(".") && Self.isDigit(peek(1))) {
        number(language)
        add(.number, from: start)
        continue
      }
      if language.hashDirectives, unit == Self.unit("#"), Self.isLetter(peek(1)) || peekIs("[", 1) || peekIs("!", 1) {
        index += 1
        while index < line.count, Self.isWord(line[index]) || peekIs("!") || peekIs("[") { index += 1 }
        add(.attribute, from: start)
        continue
      }
      if language.atAttributes, unit == Self.unit("@"), Self.isLetter(peek(1)) {
        index += 1
        while index < line.count, Self.isWord(line[index]) || peekIs(".") { index += 1 }
        add(.attribute, from: start)
        continue
      }
      if language.dollarNames, unit == Self.unit("$"), Self.isWord(peek(1)) || peekIs("{", 1) {
        index += 1
        if peekIs("{") { _ = consume(until: [Self.unit("}")], escapes: false) } else { while index < line.count, Self.isWord(line[index]) { index += 1 } }
        add(.property, from: start)
        continue
      }
      if language.markupInCode, unit == Self.unit("<"), jsxTag() { continue }
      if language.family == .css, css() { continue }
      if Self.isLetter(unit) || (unit == Self.unit("-") && language.family == .css && Self.isLetter(peek(1))) {
        word(language)
        continue
      }
      index += 1
    }
  }

  private mutating func comment(_ language: Syntax.Language) -> Bool {
    let start = index
    for (open, close) in language.blockComments where starts(open) {
      index += open.count
      state.comment = (1, close, language.nestsComments ? open : [])
      let body = index
      resume()
      // `resume` colours from where the body starts; the opener joins it.
      if let last = tokens.last, last.range.lowerBound == body {
        tokens[tokens.count - 1].range = start..<last.range.upperBound
      } else {
        add(.comment, from: start)
      }
      return true
    }
    for mark in language.lineComments where starts(mark) {
      // In shells and YAML a `#` inside a word is not a comment.
      if mark == [Self.unit("#")], language.family == .shell || language.family == .yaml, index > 0, !Self.isSpace(line[index - 1]) { continue }
      // A URL's `//` in a stylesheet is not one either.
      if language.family == .css, index > 0, peek(-1) == Self.unit(":") { continue }
      if language.family == .toml, mark == [Self.unit(";")], !line[..<index].allSatisfy(Self.isSpace) { continue }
      index = line.count
      add(.comment, from: start)
      return true
    }
    return false
  }

  private mutating func string(_ language: Syntax.Language) -> Bool {
    let start = index
    for (open, close, escapes) in language.longStrings where starts(open) {
      index += open.count
      if !consume(until: close, escapes: escapes) { state.string = (close, escapes, .string) }
      add(.string, from: start)
      return true
    }
    let unit = line[index]
    guard language.quotes.contains(unit) else { return false }
    if language.lifetimes, unit == Self.unit("'"), !(peek(2) == unit || peekIs("\\", 1)) {
      index += 1
      while index < line.count, Self.isWord(line[index]) { index += 1 }
      add(.attribute, from: start)
      return true
    }
    // An apostrophe in prose or a YAML value is not the start of a string.
    if language.family == .yaml, index > 0, Self.isWord(line[index - 1]) { return false }
    index += 1
    let closed = consume(until: [unit], escapes: !(language.family == .sql || (language.family == .shell && unit == Self.unit("'"))))
    // Shell and SQL strings go on over lines.
    if !closed, language.family == .shell || language.family == .sql { state.string = ([unit], language.family == .shell && unit != Self.unit("'"), .string) }
    let isKey = language.family == .json && nextNonSpace(from: index) == Self.unit(":")
    add(isKey ? .property : .string, from: start)
    return true
  }

  private mutating func number(_ language: Syntax.Language) {
    index += 1
    while index < line.count {
      let unit = line[index]
      if Self.isWord(unit) || unit == Self.unit(".") && Self.isDigit(peek(1)) {
        index += 1
      } else if (unit == Self.unit("+") || unit == Self.unit("-")), peek(-1) == Self.unit("e") || peek(-1) == Self.unit("E"),
        Self.isDigit(peek(1))
      {
        index += 1
      } else {
        break
      }
    }
  }

  private mutating func word(_ language: Syntax.Language) {
    let start = index
    index += 1
    while index < line.count, Self.isWord(line[index]) || (language.family == .css && peekIs("-")) { index += 1 }
    if language.family == .css {
      if nextNonSpace(from: index) == Self.unit("(") { add(.function, from: start) }
      return
    }
    var word = text(start..<index)
    if language.ignoresCase { word = word.lowercased() }
    let after = nextNonSpace(from: index)
    // `value.default` and `object.type` name members, not keywords.
    let isMember = start > 0 && line[start - 1] == Self.unit(".") && !(start > 1 && line[start - 2] == Self.unit("."))
    if language.keywords.contains(word), !isMember || word == "self" {
      add(.keyword, from: start)
    } else if language.types.contains(word) {
      add(.type, from: start)
    } else if language.family == .shell {
      return
    } else if language.capitalTypes, let first = word.unicodeScalars.first, first.properties.isUppercase, word.count > 1 {
      add(.type, from: start)
    } else if after == Self.unit("(") {
      add(.function, from: start)
    }
  }

  private mutating func jsxTag() -> Bool {
    // `a < b` compares; a tag starts a line or follows something that can't be compared.
    var before = index - 1
    while before >= 0, Self.isSpace(line[before]) { before -= 1 }
    let closing = peekIs("/", 1)
    let nameStart = index + (closing ? 2 : 1)
    guard nameStart < line.count, Self.isLetter(line[nameStart]) else { return false }
    if !closing, before >= 0 {
      let previous = line[before]
      let allowed: [Unicode.Scalar] = ["(", ",", "=", "{", "}", ">", "?", ":", "&", "|", "["]
      let returns = before >= 5 && text((before - 5)..<(before + 1)) == "return"
      guard returns || allowed.contains(where: { previous == Self.unit($0) }) else { return false }
    }
    index = nameStart
    while index < line.count, Self.isWord(line[index]) || peekIs(".") || peekIs("-") { index += 1 }
    tokens.append(.init(range: nameStart..<index, kind: .tag))
    return true
  }

  // MARK: YAML, TOML, CSS

  private mutating func yamlKey() {
    var i = indent
    while i < line.count, line[i] == Self.unit("-"), i + 1 == line.count || Self.isSpace(line[i + 1]) {
      i += 1
      while i < line.count, Self.isSpace(line[i]) { i += 1 }
    }
    let start = i
    var quote: UInt16 = 0
    while i < line.count {
      let unit = line[i]
      if quote != 0 {
        if unit == quote { quote = 0 }
      } else if unit == Self.unit("\"") || unit == Self.unit("'") {
        quote = unit
      } else if unit == Self.unit("#") {
        return
      } else if unit == Self.unit(":"), i + 1 == line.count || Self.isSpace(line[i + 1]) {
        break
      }
      i += 1
    }
    guard i < line.count, i > start else { return }
    tokens.append(.init(range: start..<i, kind: .property))
    index = i + 1
    var value = index
    while value < line.count, Self.isSpace(line[value]) { value += 1 }
    if value < line.count, line[value] == Self.unit("|") || line[value] == Self.unit(">") { state.yamlBlockIndent = indent }
  }

  private mutating func tomlLine() {
    let start = indent
    guard start < line.count, state.string == nil else { return }
    if line[start] == Self.unit("[") {
      index = start
      _ = consume(until: [Self.unit("]")], escapes: false)
      if peekIs("]") { index += 1 }
      add(.heading, from: start)
      return
    }
    if line[start] == Self.unit("#") || line[start] == Self.unit(";") { return }
    guard let equals = line.firstIndex(of: Self.unit("=")) else { return }
    var end = equals
    while end > start, Self.isSpace(line[end - 1]) { end -= 1 }
    guard end > start else { return }
    tokens.append(.init(range: start..<end, kind: .property))
    index = equals + 1
  }

  /// Selectors, properties, colours and at-rules.
  private mutating func css() -> Bool {
    let start = index
    let unit = line[index]
    if unit == Self.unit("@"), Self.isLetter(peek(1)) {
      index += 1
      while index < line.count, Self.isWord(line[index]) || peekIs("-") { index += 1 }
      add(.keyword, from: start)
      return true
    }
    if unit == Self.unit("#"), Self.isWord(peek(1)) {
      index += 1
      while index < line.count, Self.isWord(line[index]) || peekIs("-") { index += 1 }
      add(.number, from: start)
      return true
    }
    if unit == Self.unit(".") || unit == Self.unit("&"), Self.isLetter(peek(1)) || peekIs("-", 1) {
      index += 1
      while index < line.count, Self.isWord(line[index]) || peekIs("-") { index += 1 }
      add(.type, from: start)
      return true
    }
    guard Self.isLetter(unit) || unit == Self.unit("-") else { return false }
    var end = index
    while end < line.count, Self.isWord(line[end]) || line[end] == Self.unit("-") { end += 1 }
    var before = index - 1
    while before >= 0, Self.isSpace(line[before]) { before -= 1 }
    let startsDeclaration = before < 0 || line[before] == Self.unit("{") || line[before] == Self.unit(";")
    if startsDeclaration, end < line.count, line[end] == Self.unit(":"), !(end + 1 < line.count && Self.isLetter(line[end + 1]) && line.last == Self.unit("{")) {
      index = end
      add(.property, from: start)
      return true
    }
    // A bare word before `{` or `,` is an element selector.
    if startsDeclaration, line.last == Self.unit("{") || line.last == Self.unit(",") {
      index = end
      add(.tag, from: start)
      return true
    }
    return false
  }

  // MARK: Markup

  private mutating func markup(_ language: Syntax.Language) {
    if let embedded = state.embedded {
      let close = Array((embedded.name == "css" ? "</style" : "</script").utf16)
      code(embedded, until: close)
      guard index < line.count else { return }
      state.embedded = nil
      state.comment = nil
      state.string = nil
    }
    resume()
    while index < line.count {
      if state.isInTag {
        tagBody(language)
        continue
      }
      if comment(language) { continue }
      let start = index
      if peekIs("<"), Self.isLetter(peek(1)) || peekIs("/", 1) || peekIs("!", 1) || peekIs("?", 1) {
        index += peekIs("/", 1) || peekIs("!", 1) || peekIs("?", 1) ? 2 : 1
        let name = index
        while index < line.count, Self.isWord(line[index]) || peekIs("-") || peekIs(":") || peekIs(".") { index += 1 }
        add(.tag, from: name)
        state.isInTag = true
        continue
      }
      if peekIs("&") {
        var end = index + 1
        while end < line.count, Self.isWord(line[end]) || line[end] == Self.unit("#") { end += 1 }
        if end < line.count, line[end] == Self.unit(";"), end > index + 1 {
          index = end + 1
          add(.number, from: start)
          continue
        }
      }
      index += 1
    }
  }

  private mutating func tagBody(_ language: Syntax.Language) {
    let start = index
    let unit = line[index]
    if unit == Self.unit(">") {
      state.isInTag = false
      // What follows `<script>` and `<style>` is another language.
      let opened = tokens.last { $0.kind == .tag }.map { (text($0.range).lowercased(), $0.range.lowerBound) }
      index += 1
      if let (name, at) = opened, at > 0, line[at - 1] == Self.unit("<"), !(index >= 2 && line[index - 2] == Self.unit("/")) {
        let embedded: Syntax.Language? = name == "script" ? .inScript : name == "style" ? .inStyle : nil
        if let embedded {
          state.embedded = embedded
          let close = Array((embedded.name == "css" ? "</style" : "</script").utf16)
          code(embedded, until: close)
          if index < line.count { state.embedded = nil }
        }
      }
    } else if language.quotes.contains(unit) {
      index += 1
      if !consume(until: [unit], escapes: false) {
        state.string = ([unit], false, .string)
      }
      add(.string, from: start)
    } else if Self.isLetter(unit) {
      while index < line.count, Self.isWord(line[index]) || peekIs("-") || peekIs(":") || peekIs(".") || peekIs("@") { index += 1 }
      add(.attribute, from: start)
    } else {
      index += 1
    }
  }

  // MARK: Markdown

  private mutating func markdown(_ language: Syntax.Language) {
    let first = indent
    if let fence = state.fence {
      if starts(fence.mark, at: first) {
        state.fence = nil
        state.comment = nil
        state.string = nil
        index = line.count
        add(.comment, from: first)
      } else if let inner = fence.language {
        code(inner, until: nil)
      }
      return
    }
    resume()
    if index == 0, first < line.count {
      let unit = line[first]
      if unit == Self.unit("`") || unit == Self.unit("~"), starts([unit, unit, unit], at: first) {
        var end = first
        while end < line.count, line[end] == unit { end += 1 }
        let name = text(end..<line.count).split(separator: " ").first.map(String.init) ?? ""
        state.fence = (Array(line[first..<end]), Syntax.Language.named(name))
        index = line.count
        add(.comment, from: first)
        return
      }
      if unit == Self.unit("#") {
        index = line.count
        add(.heading, from: first)
        return
      }
      if unit == Self.unit(">") {
        index = line.count
        add(.comment, from: first)
        return
      }
      // List markers.
      var marker = first
      while marker < line.count, Self.isDigit(line[marker]) { marker += 1 }
      if marker < line.count,
        (marker == first && (unit == Self.unit("-") || unit == Self.unit("*") || unit == Self.unit("+")))
          || (marker > first && (line[marker] == Self.unit(".") || line[marker] == Self.unit(")"))),
        marker + 1 < line.count, Self.isSpace(line[marker + 1])
      {
        index = marker + 1
        add(.keyword, from: first)
      }
    }
    while index < line.count {
      let start = index
      let unit = line[index]
      if comment(language) { continue }
      if unit == Self.unit("`") {
        index += 1
        if consume(until: [unit], escapes: false) { add(.string, from: start) } else { index = start + 1 }
        continue
      }
      if (unit == Self.unit("*") || unit == Self.unit("_")), peek(1) == unit {
        index += 2
        if consume(until: [unit, unit], escapes: false) { add(.emphasis, from: start) } else { index = start + 2 }
        continue
      }
      if unit == Self.unit("[") {
        index += 1
        if consume(until: Array("](".utf16), escapes: false), consume(until: [Self.unit(")")], escapes: false) {
          add(.link, from: start)
        } else {
          index = start + 1
        }
        continue
      }
      index += 1
    }
  }
}
