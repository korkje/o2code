import AppKit
import SwiftUI
import T3Kit

/// A part of the app in Sources/Features. It adds itself to the places below when the app starts.
package protocol FeatureModule {
  static func add(to app: inout Extensions)
}

/// The places where features show themselves. A place nobody filled shows a placeholder.
package struct Extensions {
  package static var app = Extensions()

  package var pages: [Page: () -> AnyView] = [:]
  package var panels: [Panel.Kind: (Panel) -> AnyView] = [:]
  /// The drawer below the thread.
  package var terminal: (() -> AnyView)?
  /// The message box. The value tells whether a turn is running.
  package var composer: ((Bool) -> AnyView)?
  package var detailRows: [DetailRow] = []
  package var settings: [SettingsPane] = []
  /// What the search in Settings finds, besides the panes themselves.
  package var settingsEntries: [SettingsEntry] = []
  /// Shows what the search in Settings found.
  package var settingsSearch: (() -> AnyView)?
  package var commands: [AppCommand] = []
  /// The tab for the pull request at an address, when one of the projects here has it.
  package var pullRequestPanel: ((URL, AppModel) -> Panel?)?
  /// Views that are always there without taking room, for sheets, overlays and background work.
  package var overlays: [() -> AnyView] = []
  /// What an agent needs from the person, above the message box.
  package var threadBanners: [(ThreadModel) -> AnyView] = []
  /// Draws what a tool made (`Entry.visual`) inside the thread. The first that has something for it wins.
  package var visuals: [(Entry, ThreadModel) -> InlineItem?] = []
  /// Draws finished code blocks of a language, such as `mermaid`, or `math` between `$$`: gets the code, an id and the thread. Nil leaves the code as it is.
  package var codeViews: [String: (String, String, ThreadModel) -> InlineItem?] = [:]
  /// Buttons under an agent's message, after Copy and Fork.
  package var messageActions: [MessageAction] = []
  /// Adds a file to the message box of what is open.
  package var attachFile: ((URL, AppModel) -> Void)?
  /// Starts moving a thread to another machine. Nil when it can't move now.
  package var continueElsewhere: ((Ref, AppModel) -> (() -> Void)?)?
  /// Takes a draft out of the message box for good, or until `putBack`. `over` lets go of its files.
  package var discardDraft: ((String, AppModel) -> (putBack: () -> Void, over: () -> Void))?
  /// Plays film or sound attached to a message.
  package var playAttachment: ((Entry.Attachment, AppModel) -> Void)?
  /// What else can be done with a file that an answer links to.
  package var fileLinkMenu: ((URL, AppModel) -> [NSMenuItem])?
  /// Reads words of an answer aloud.
  package var readAloud: ((_ entryId: String, _ text: String) -> Void)?
  /// What is being read aloud: the answer, and the sentence in it.
  package var spoken: (() -> (entryId: String, sentence: String)?)?
  /// Buttons in the message box, before the one that sends.
  package var composerButtons: [() -> AnyView] = []
  /// Gives a pasted key to what an agent asks for in the thread. False when nothing there waits for one.
  package var takeSecret: ((String, Ref) -> Bool)?
  /// Runs before a message goes, for parts that still have something to add to it.
  package var beforeSend: [(AppModel) async -> Void] = []
  /// Something, such as dictation, will still add words to the message.
  package var isAddingWords: () -> Bool = { false }
  /// The text view of the message box in front. Writing through it keeps the caret and undo.
  package var messageField: ((AppModel) -> NSTextView?)?
  /// The link of what is open in front of the thread, for Copy Link.
  package var openLinks: [(AppModel) -> String?] = []
  /// Opens a link from a message when it returns true. The first one that does wins.
  package var linkHandlers: [(URL, AppModel) -> Bool] = []
  /// Tabs on the right that hold something which ends with them.
  package var panelClosing: [Panel.Kind: PanelClosing] = [:]
  /// For a tab that the next glance replaces: what keeps it. Nil for a tab that stays.
  package var panelPreview: [Panel.Kind: (Panel, AppModel) -> (() -> Void)?] = [:]
  /// A tab that holds several pages closes one of them first. True when it did.
  package var closesWithin: [Panel.Kind: (AppModel) -> Bool] = [:]
  /// Steps for dev/studio.sh.
  package var studioSteps: [String: (String, NSWindow, AppModel) async -> Void] = [:]

  package mutating func page(_ page: Page, _ view: @escaping () -> some View) { pages[page] = { AnyView(view()) } }
  package mutating func panel(_ kind: Panel.Kind, _ view: @escaping (Panel) -> some View) { panels[kind] = { AnyView(view($0)) } }
  package mutating func threadBanner(_ view: @escaping (ThreadModel) -> some View) { threadBanners.append { AnyView(view($0)) } }
  package mutating func overlay(_ view: @escaping () -> some View) { overlays.append { AnyView(view()) } }
}

/// A small button under an agent's message.
package struct MessageAction {
  package let id: String
  package let help: String
  package let symbol: String
  package let act: (Entry, ThreadModel) -> Void

  package init(_ id: String, help: String, symbol: String, act: @escaping (Entry, ThreadModel) -> Void) {
    self.id = id
    self.help = help
    self.symbol = symbol
    self.act = act
  }
}

/// What closing a tab on the right takes with it.
package struct PanelClosing {
  /// The question to ask first, or nil to close at once.
  let question: (Panel, Destination, AppModel) -> (title: String, message: String)?
  let closed: (Panel, Destination, AppModel) -> Void

  package init(
    question: @escaping (Panel, Destination, AppModel) -> (title: String, message: String)?, closed: @escaping (Panel, Destination, AppModel) -> Void
  ) {
    self.question = question
    self.closed = closed
  }
}

/// A row in the details card beside a thread.
package struct DetailRow: Identifiable {
  package enum Section: Int, CaseIterable { case machine, git, servers, automations, lineage, sideChats, tasks, usage }
  package let id: String
  package let section: Section
  /// Low numbers first. The built-in rows use 10, 20 and so on.
  package let order: Int
  /// What to choose to have the row. Without one it is always there.
  package let item: CardItem?
  package let view: (ThreadSummary) -> AnyView

  package init(_ id: String, in section: Section, order: Int, item: CardItem? = nil, _ view: @escaping (ThreadSummary) -> some View) {
    self.id = id
    self.section = section
    self.order = order
    self.item = item
    self.view = { AnyView(view($0)) }
  }
}

package struct SettingsPane: Identifiable {
  package let id: String
  package let title: String
  package let symbol: String
  package let order: Int
  package let view: () -> AnyView

  package init(_ id: String, title: String, symbol: String, order: Int, _ view: @escaping () -> some View) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.order = order
    self.view = { AnyView(view()) }
  }
}

/// One thing the search in Settings can find.
nonisolated package struct SettingsEntry: Identifiable, Sendable {
  /// The setting's path, which its row also has, so a result can bring it into view.
  package let id: String
  package let title: String
  package let pane: String
  package let section: String
  package let terms: String

  package init(id: String, title: String, pane: String, section: String, terms: String = "") {
    self.id = id
    self.title = title
    self.pane = pane
    self.section = section
    self.terms = terms
  }
}

/// Something a person can do from the menu bar, with a shortcut, or from the command palette.
package struct AppCommand: Identifiable {
  package enum Menu { case app, file, edit, view, thread, go }

  package struct Shortcut: Hashable {
    package var key: String
    package var modifiers: NSEvent.ModifierFlags
    package init(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) {
      self.key = key
      self.modifiers = modifiers
    }
    package func hash(into hasher: inout Hasher) {
      hasher.combine(key)
      hasher.combine(modifiers.rawValue)
    }
  }

  /// T3's name for it where T3 has one, such as `terminal.toggle`, so its key settings can apply here.
  package let id: String
  package let title: (AppModel) -> String
  package var symbol: String?
  /// Nil keeps it out of the menu bar; the palette still has it.
  package var menu: Menu?
  /// Commands of one group stand together, with a line between groups.
  package var group: Int
  package var shortcut: Shortcut?
  package var isAvailable: (AppModel) -> Bool
  package let run: (AppModel) -> Void

  package init(
    _ id: String, _ title: @escaping @autoclosure () -> String, symbol: String? = nil, menu: Menu? = nil, group: Int = 0,
    shortcut: Shortcut? = nil, isAvailable: @escaping (AppModel) -> Bool = { _ in true }, run: @escaping (AppModel) -> Void
  ) {
    self.init(id, title: { _ in title() }, symbol: symbol, menu: menu, group: group, shortcut: shortcut, isAvailable: isAvailable, run: run)
  }

  /// For titles that change, such as Show and Hide.
  package init(
    _ id: String, title: @escaping (AppModel) -> String, symbol: String? = nil, menu: Menu? = nil, group: Int = 0,
    shortcut: Shortcut? = nil, isAvailable: @escaping (AppModel) -> Bool = { _ in true }, run: @escaping (AppModel) -> Void
  ) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.menu = menu
    self.group = group
    self.shortcut = shortcut
    self.isAvailable = isAvailable
    self.run = run
  }
}

/// Stands where a feature will be, and leads to the app that has it today.
package struct NotBuiltYet: View {
  let title: String
  let symbol: String

  package init(_ title: String, symbol: String) {
    self.title = title
    self.symbol = symbol
  }

  package var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: symbol)
    } description: {
      Text("Not in O2 Code yet. Your threads are in T3 Code too.")
    } actions: {
      Button("Open T3 Code", action: T3App.open)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

package enum T3App {
  package static func open() {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.t3tools.t3code") else { return NSSound.beep() }
    NSWorkspace.shared.openApplication(at: app, configuration: .init())
  }
}
