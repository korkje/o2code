import AppKit
import O2Core
import T3Kit

/// Runs the app unseen, for screenshots and checks during development: no Dock icon, a window
/// placed beyond every screen, and never the active app.
///
/// `O2_STUDIO` is a list of steps such as `thread:Sync offline;wait:2;shot:thread.png;quit`.
struct Studio {
  let steps: [String]
  let store: SessionStore
  /// With `O2_SEEN=1` the run is a real one: in front, on the screen, with its menus, sheets and
  /// keyboard. Only for when the person has said that they are away from the Mac.
  static let isSeen = ProcessInfo.processInfo.environment["O2_SEEN"] == "1"

  static func fromEnvironment() -> Studio? {
    let environment = ProcessInfo.processInfo.environment
    guard let script = environment["O2_STUDIO"], let session = environment["O2_SESSION"] else { return nil }
    return Studio(
      steps: script.split(separator: ";").map(String.init), store: SessionStore(url: URL(filePath: session)))
  }

  func run(window: NSWindow, model: AppModel) {
    if Self.isSeen {
      window.center()
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      window.setFrameOrigin(OffscreenWindow.place)
      window.orderBack(nil)
    }
    // An exception while the menu is made leaves the app running without one.
    if NSApp.mainMenu?.items.isEmpty != false { print("THE MENU BAR IS EMPTY") }
    Task {
      for step in steps {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        await perform(parts[0], parts.count > 1 ? parts[1] : "", window, model)
      }
    }
  }

  private func perform(_ name: String, _ value: String, _ window: NSWindow, _ model: AppModel) async {
    switch name {
    case "wait": try? await Task.sleep(for: .seconds(Double(value) ?? 1))
    // How much higher the thread list is than the room it has, and whether its rows are where the gap expects them.
    case "list-fit":
      guard let table = window.contentView?.first(NSTableView.self), let scroll = table.enclosingScrollView else { break }
      let room = scroll.contentView.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom
      let last = table.numberOfRows - 1
      print("[\(value)] list-fit over:", table.frame.height - room, "| room", room, "top", table.rect(ofRow: 0).minY, "below", table.frame.height - table.rect(ofRow: last).maxY,
        "spacing", table.intercellSpacing.height, "y", scroll.contentView.bounds.minY, "insets", scroll.contentInsets.top, scroll.contentInsets.bottom, "elastic", scroll.verticalScrollElasticity.rawValue,
        "| rows", (0...max(last, 0)).map { table.rect(ofRow: $0).height })
    case "size":
      let numbers = value.split(separator: "x").compactMap { Double($0) }
      window.setContentSize(NSSize(width: numbers[0], height: numbers[1]))
    case "dark": window.appearance = NSAppearance(named: .darkAqua)
    case "light": window.appearance = NSAppearance(named: .aqua)
    case "thread":
      let found = model.servers.flatMap(\.shell.threads.values).first { $0.title.localizedStandardContains(value) }
      if let found { model.destination = .thread(found.ref) } else { print("no thread named \(value)") }
    case "new": model.newThread()
    case "page": model.destination = Page(rawValue: value).map(Destination.page)
    case "panel":
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      if let kind = Panel.Kind(rawValue: parts[0]) { model.show(Panel(kind, parts.count > 1 ? parts[1] : "")) } else { print("no panel \(value)") }
    case "tab-closing":
      print("asks:", model.closingPanel.map { "\($0.title) \($0.message)" } ?? "nothing", "| open:", model.panels.open.map(\.title))
      if value == "close", let panel = model.closingPanel?.panel { model.close(panel); model.closingPanel = nil }
    case "command":
      if let command = Extensions.app.commands.first(where: { $0.id == value }) { command.run(model) } else { print("no command \(value)") }
    // Updates: check, open, later, cancel, build (into O2_UPDATE_DIR), built (says so), restart (swaps O2_UPDATE_APP and opens that), or made-up agents as JSON.
    case "updates":
      switch value {
      case "check": await UpdateCheck.shared.run(model)
      case "open": UpdateCheck.shared.isOpen = true
      case "later": UpdateCheck.shared.putOff(UpdateCheck.shared.agents(model))
      case "build": await AppUpdate.shared.get()
      case "building": Task { await AppUpdate.shared.get() }
      case "cancel": AppUpdate.shared.cancel()
      case "built": AppUpdate.shared.pretendBuilt()
      case "restart": AppUpdate.shared.restart()
      default: UpdateCheck.shared.madeUp = (try? JSON.parse(value))?.array
      }
      print("updates:", AppUpdate.shared.phase, "|", AppUpdate.shared.news.map { "\($0.count) new" } ?? "nothing new", "|", UpdateCheck.shared.answer?.title ?? "")
    case "pane":
      model.settingsPane = value
      model.destination = .settings
    case "starts": print("starts:", model.mode, "| new worktree", model.inNewWorktree, "| model", model.choice?.model ?? "none", "| thread", model.selectedThread?.title ?? "new")
    case "width":
      // Content wider than the window pushes everything sideways.
      print("window", window.frame.width, "| off by", window.contentView?.first(NSSplitView.self).map { $0.convert($0.bounds, to: nil).minX } ?? 0, "| content", window.contentView?.first(NSSplitView.self)?.frame.width ?? 0)
      func splits(_ view: NSView, _ depth: Int) {
        if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
          print(depth, type(of: controller), controller.splitViewItems.map { "\($0.behavior.rawValue) collapsed:\($0.isCollapsed) how:\($0.collapseBehavior.rawValue) min:\($0.minimumThickness) hold:\($0.holdingPriority.rawValue) w:\($0.viewController.view.frame.width)" })
        }
        for child in view.subviews { splits(child, depth + 1) }
      }
      if value == "splits", let content = window.contentView { splits(content, 0) }
    case "calm": Motion.pretendsReduced = true
    case "editor":  // The one used last.
      print("editors:", model.server?.editors ?? [])
      Choices.shared.lastEditor = value
    case "details": model.detailsAreOpen.toggle()
    case "terminal": model.showsTerminal.toggle()
    case "sidebar": _ = window.contentView?.first(NSOutlineView.self)?.tryToPerform(#selector(NSSplitViewController.toggleSidebar), with: nil) ?? window.contentView?.first(NSSplitView.self)?.tryToPerform(#selector(NSSplitViewController.toggleSidebar), with: nil)
    case "inspector": model.showsInspector.toggle()
    case "map": ThreadMap.front?.pointed = Int(value)
    case "pretend":  // A thread from a file, for what the test servers never send.
      if let text = try? String(contentsOfFile: value, encoding: .utf8), let snapshot = try? JSON.parse(text) { model.openThread?.pretend(snapshot) } else { print("no thread in \(value)") }
    case "subagents":  // The tab of subagents, or the one named.
      guard let parent = model.selectedThread else { break }
      if value.isEmpty { model.show(Panel(.subagents)) } else if let child = (model.children(of: parent.ref, areSideChats: false) + model.children(of: parent.ref, areSideChats: true)).first(where: { $0.title == value }) {
        model.show(.thread(child.id, title: child.title))
      }
    case "draft": model.draft = value
    case "send": await model.send()
    case "slide":  // Opens or closes the panel on the right, or the list with "list", and follows the text.
      let (clock, text) = (ContinuousClock(), model.openThread.flatMap { ThreadTools.of($0).text })
      let began = clock.now
      var last = ""
      if value == "list" { _ = window.contentView?.first(NSOutlineView.self)?.tryToPerform(#selector(NSSplitViewController.toggleSidebar), with: nil) } else { model.showsInspector.toggle() }
      while clock.now - began < .milliseconds(1000) {
        let place = "\(text?.studioPlace ?? "no text") card \(model.fitsDetails)"
        if place != last { print(String(format: "%4d", Int((clock.now - began) / .milliseconds(1))), place) }
        last = place
        try? await Task.sleep(for: .milliseconds(12))
      }
    case "smooth":  // Opens and closes a side panel and tells how evenly the window kept up.
      for turn in ["opens", "closes"] {
        await Self.measureStalls("\(value) \(turn)") {
          if value == "sidebar" { _ = window.contentView?.first(NSOutlineView.self)?.tryToPerform(#selector(NSSplitViewController.toggleSidebar), with: nil) } else if value == "terminal" { model.showsTerminal.toggle() } else { model.showsInspector.toggle() }
        }
        try? await Task.sleep(for: .milliseconds(500))
      }
    case "open":  // Opens a thread and tells how soon it shows, and how evenly the window kept up.
      guard let found = model.servers.flatMap(\.shell.threads.values).first(where: { $0.title.localizedStandardContains(value) }) else { return print("no thread named \(value)") }
      await Self.measureOpening(found.title, window) { model.destination = .thread(found.ref) }
    case "glide": await Self.measureGlide(window, speed: Double(value) ?? 40)
    case "voiceover":
      // What VoiceOver does when it starts, then a read of everything in the window.
      let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
      if NSApp.responds(to: set) { NSApp.perform(set, with: true, with: "AXEnhancedUserInterface") }
      var (seen, unnamed) = (0, [String]())
      func read(_ element: Any, _ depth: Int) {
        guard depth < 60, let element = element as? NSAccessibilityProtocol else { return }
        seen += 1
        let name = [element.accessibilityLabel(), element.accessibilityTitle(), element.accessibilityHelp()].compactMap(\.self).first { !$0.isEmpty }
        if element.accessibilityRole() == .button, name == nil, element.isAccessibilityElement() { unnamed.append("\(element.accessibilityFrame().size)") }
        for child in element.accessibilityChildren() ?? [] { read(child, depth + 1) }
      }
      read(window, 0)
      print("voiceover: read", seen, "elements, buttons without a name:", unnamed)
    case "popout-shot":
      if let window = NSApp.windows.first(where: SideWindow.isOne) { shoot(window, to: value) } else { print("no thread window") }
    case "popout-close": NSApp.windows.first(where: SideWindow.isOne)?.close()
    case "numbers": model.showsNumbers = value != "off"
    case "search": model.search = value
    case "search-key":
      if let code = ["down": 125, "up": 126, "return": 36][value], let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code)) {
        model.isSearchFocused = true
        window.makeFirstResponder(window.contentView?.first(NSSearchField.self))
        print("search key:", AppDelegate.searches(event, model), model.foundIndex ?? -1)
      }
    case "list-end": if let table = window.contentView?.first(NSTableView.self) { table.scrollRowToVisible(table.numberOfRows - 1) }
    // Narrows the list to the projects named, or shows all: harbor+fieldnotes.
    case "filter":
      model.filter(by: [])
      for name in value.split(separator: "+") { if let family = model.projectFamilies.first(where: { $0.first?.title == String(name) }) { model.filter(by: family, adding: true) } }
    case "drafts": print("drafts:", model.unsent.map(\.preview), "listed", model.listedDrafts.count)
    case "discard": if let draft = model.unsent.first { model.discard(draft) }
    case "undo": model.undo()
    case "find":
      ThreadFind.front?.show()
      ThreadFind.front?.query = value
      print("find", ThreadFind.front.map { "\($0.index + 1) of \($0.matches.count)" } ?? "no thread")
    case "find-walk":  // Through all of them, telling how long a step takes and which are not in sight after it.
      guard let find = ThreadFind.front, let text = find.text, let layout = text.layoutManager, let container = text.textContainer else { break }
      var (times, unseen): ([Duration], [Int]) = ([], [])
      for _ in find.matches.indices {
        times.append(ContinuousClock().measure {
          find.step(1)
          window.displayIfNeeded()
        })
        try? await Task.sleep(for: .milliseconds(5))
        guard find.matches.indices.contains(find.index) else { break }
        let place = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: find.matches[find.index], actualCharacterRange: nil), in: container).offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        let insets = text.enclosingScrollView?.contentInsets ?? .init()
        let seen = NSRect(x: 0, y: text.visibleRect.minY + insets.top, width: text.bounds.width, height: text.visibleRect.height - insets.top - insets.bottom)
        if !seen.contains(place) { unseen.append(find.index) }
      }
      times.sort()
      print("find*:", find.matches.count, "median", times.isEmpty ? "-" : "\(times[times.count / 2])", "worst", times.last.map { "\($0)" } ?? "-", "unseen", unseen.count, unseen.prefix(12), "characters", text.textStorage?.length ?? 0)
    case "find-step": ThreadFind.front?.step(Int(value) ?? 1)
    case "transcript": window.contentView?.first(TranscriptTextView.self)?.studio(value)
    // In a seen run, through the app's queue as from a real mouse and keyboard, to whatever is on top.
    case "press", "right-press", "press-key", "drag-to", "point", "screen", "windows": await Seen.perform(name, value, window)
    case "click", "cmd-click", "shift-click", "double-click", "hover":
      let numbers = value.split(separator: "x").compactMap { Double($0) }
      let point = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
      if name == "hover" { hover(point, in: window) } else {
        click(point, in: window, modifiers: name == "cmd-click" ? .command : name == "shift-click" ? .shift : [], count: name == "double-click" ? 2 : 1)
      }
    // The card of the nth thread in the sidebar, as when the pointer rests on it, or is clicked before it opens.
    case "card", "card-click":
      func all(_ view: NSView) -> [CardOnHover.Anchor] { (view as? CardOnHover.Anchor).map { [$0] } ?? view.subviews.flatMap(all) }
      let anchors = window.contentView.map(all)?.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY } ?? []
      let anchor = anchors[safe: (Int(value) ?? 1) - 1]
      anchor?.studio()
      if name == "card-click", let anchor {
        try? await Task.sleep(for: .milliseconds(150))
        // Through the queue, where the app looks at clicks.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
          let event = NSEvent.mouseEvent(
            with: type, location: anchor.convert(NSPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
          if let event { NSApp.postEvent(event, atStart: false) }
        }
      }
      try? await Task.sleep(for: .seconds(1))
      print(name, value, CardOnHover.Anchor.isShown ? "shown" : "not shown", "| open:", model.selectedThread?.title ?? "none")
    // Steps through the messages a person wrote.
    case "turn":
      ThreadMap.front?.step(Int(value) ?? 1)
      print("turn:", ThreadMap.front.map { "\(($0.current ?? -1) + 1) of \($0.stops.count)" } ?? "no thread")
    // Puts the first threads of the list in a group: 2=Name, or 3+2=Name to skip three. Without a name they leave it.
    case "group":
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      let counts = parts[0].split(separator: "+").compactMap { Int($0) }
      let refs = model.visibleOrder.dropFirst(counts.count > 1 ? counts[0] : 0).prefix(counts.last ?? 1).map(\.ref)
      if let name = parts[safe: 1] { model.named(GroupNaming(refs: refs), name) } else { model.setGroup(refs, to: nil) }
      try? await Task.sleep(for: .seconds(1))
    // The first group's sheet, a new thread in it, or its new name and symbol: edit, new, Name=rocket.
    case "group-do":
      guard let group = model.openGroups.first else { return print("no group") }
      switch value {
      case "edit": model.editingGroup = group
      case "toggle": model.toggle(group)
      case "new": model.newThread(in: model.projects(of: group).first?.ref, group: group)
      default:
        let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
        model.edit(group, name: parts[0], icon: parts[safe: 1].map { .lucide($0, .orange) })
        try? await Task.sleep(for: .seconds(1))
      }
    // Asks about moving the open thread to a project, and with a ! moves it.
    case "to-project":
      guard let ref = model.selectedThread?.ref else { return print("no thread") }
      let name = value.replacing("!", with: "")
      let target = model.projectsToMove(ref).first { $0.title == name }.map { Relocation.Target.project($0.id) }
      print("can move", model.canRelocate(ref), "to", model.projectsToMove(ref).map(\.title), "found", target != nil)
      if value.contains("!"), let target {
        print("moved:", await model.relocate(ref, to: target) ?? "yes")
        try? await Task.sleep(for: .seconds(1))
        print("now in", model.project(model.thread(ref)?.projectRef)?.title ?? "none")
      } else {
        model.relocation = Relocation(ref, to: target)
      }
    // Plays the last sound or film attached in the open thread, without a sound.
    case "play":
      let files = model.openThread?.detail.entries.flatMap { if case .user(_, let files) = $0.content { files } else { [Entry.Attachment]() } } ?? []
      print("attached:", files.map { "\($0.name) \($0.mimeType)" })
      if let file = files.last(where: \.isPlayable) {
        window.contentView?.first(TranscriptTextView.self)?.studio(TranscriptAction(.play, file.id).url.absoluteString)
      }
    case "point-turn": ThreadMap.front?.pointed = Int(value)
    // Lets go of a file over the nth thread.
    case "drop-file":
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      func all(_ view: NSView) -> [DropArea.AreaView] { (view as? DropArea.AreaView).map { [$0] } ?? view.subviews.flatMap(all) }
      let areas = (window.contentView.map(all) ?? []).filter { $0.registeredDraggedTypes.contains(.fileURL) }
        .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
      let board = NSPasteboard.withUniqueName()
      defer { board.releaseGlobally() }
      board.writeObjects([URL(filePath: parts[1]).absoluteURL as NSURL])
      areas[safe: (Int(parts[0]) ?? 1) - 1]?.drop(board)
    case "type-text": (window.firstResponder as? NSTextView)?.insertText(value, replacementRange: NSRange(location: NSNotFound, length: 0))
    case "rename": if let ref = model.selectedThread?.ref { model.rename(ref, to: value) }
    case "picked": print("[\(value)] picked", model.picked.count, "| open", model.selectedThread?.title ?? "none", "| undo", model.undoNotice?.summary ?? "none", "| renaming", model.renaming != nil)
    case "drag":
      let numbers = value.split { "x>".contains($0) }.compactMap { Double($0) }
      let height = window.frame.height
      let answer = await FakeDrag.run(
        from: NSPoint(x: numbers[0], y: height - numbers[1]), to: NSPoint(x: numbers[2], y: height - numbers[3]), in: window,
        midway: { shoot(window, to: ".dev/shots/drag.png") })
      print("drag:", answer)
    case "order":
      let shelves = model.shelves(now: .now)
      let names = ThreadSummary.Shelf.allCases.map { shelf in
        "\(shelf): " + shelves.parts(of: shelf).map { part in
          switch part {
          case .thread(let thread): String(thread.title.prefix(9))
          case .group(let group, let members): "\(group.name)(" + members.map { String($0.title.prefix(9)) }.joined(separator: ", ") + ")"
          }
        }.joined(separator: ", ")
      }
      print("[\(value)]", names.joined(separator: " | "), "| problem", model.problem ?? "none")
    case "focus": print("focus:", window.firstResponder.map { String(describing: type(of: $0)) } ?? "none")
    case "shot": shoot(window, to: value)
    // Draws the app as the active one, without making it so. For pictures that are shown to others.
    case "active": Unseen.drawAsActive(window)
    // The window with its shadow, as macOS takes them.
    case "portrait":
      guard let image = picture(of: window) else { return print("no picture") }
      let scale = window.backingScaleFactor
      let (width, height, edge) = (Double(image.width), Double(image.height), 56 * scale)
      guard let page = CGContext(data: nil, width: Int(width + 2 * edge), height: Int(height + 2 * edge), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
      page.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 40 * scale, color: CGColor(gray: 0, alpha: 0.4))
      page.draw(image, in: CGRect(x: edge, y: edge, width: width, height: height))
      if let done = page.makeImage() { try? NSBitmapImageRep(cgImage: done).representation(using: .png, properties: [:])?.write(to: URL(filePath: value)) }
    // The sidebar frame by frame while another step happens: film:folder|settle:Sync offline
    case "film", "film-all":
      SidebarView.moves = true
      let shown = name == "film" ? 300 : window.frame.width
      let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
      let step = parts[1].split(separator: ":", maxSplits: 1).map(String.init)
      let clock = ContinuousClock()
      let began = clock.now
      var frames: [(Int, CGImage)] = []
      // An unseen window is only drawn anew when something in it changes, so a dot does in each frame.
      let dot = CALayer()
      dot.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
      window.contentView?.layer?.addSublayer(dot)
      defer { dot.removeFromSuperlayer() }
      let work = Task { await perform(step[0], step[safe: 1] ?? "", window, model) }
      while clock.now - began < .milliseconds(step[0] == "drag" ? 1600 : 600) {
        if let image = picture(of: window)?.cropping(to: CGRect(x: 0, y: 0, width: shown * window.backingScaleFactor, height: window.frame.height * window.backingScaleFactor)) {
          frames.append((Int((clock.now - began) / .milliseconds(1)), image))
        }
        dot.backgroundColor = CGColor(gray: Double(frames.count % 2), alpha: 0.1)
        try? await Task.sleep(for: .milliseconds(8))
      }
      await work.value
      try? FileManager.default.createDirectory(atPath: parts[0], withIntermediateDirectories: true)
      for (time, image) in frames {
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: "\(parts[0])/\(String(format: "%04d", time)).png"))
      }
    // Sheets and popovers are not opened in a test; this draws the one on top.
    case "shot-top":
      if let image = Unseen.picture() { try? image.representation(using: .png, properties: [:])?.write(to: URL(filePath: value)) } else { print("no sheet or popover") }
    case "top-key": Unseen.press(value)
    case "pair": do { try await model.pair(link: value) } catch { print("pairing failed:", error.localizedDescription) }
    case "decide", "answer":
      guard let thread = model.openThread, let request = thread.pending.first else { return print("nothing pending") }
      if case .questions(let questions) = request.kind {
        let answers = questions.map { ($0.id, JSON.string($0.options.first?.value ?? value)) }
        await model.perform(.answer(threadId: thread.id.id, requestId: request.id, answers: Dictionary(answers) { $1 }))
      } else {
        await model.perform(.decide(threadId: thread.id.id, requestId: request.id, decision: value))
      }
    // A key by its code, such as cmd+shift+40, through the shortcuts and then the menu.
    case "key":
      let parts = value.split(separator: "+").map(String.init)
      var flags: NSEvent.ModifierFlags = []
      for (name, flag) in [("cmd", NSEvent.ModifierFlags.command), ("shift", .shift), ("alt", .option), ("ctrl", .control)] where parts.contains(name) { flags.insert(flag) }
      guard let code = parts.last.flatMap(UInt16.init), let plain = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code), let text = plain.characters(byApplyingModifiers: flags.subtracting([.command, .control])),
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: flags, timestamp: plain.timestamp, windowNumber: window.windowNumber, context: nil,
          characters: text, charactersIgnoringModifiers: plain.characters(byApplyingModifiers: flags.intersection(.shift)) ?? text, isARepeat: false, keyCode: code)
      else { return print("no such key") }
      print("key \(value):", KeyRouter(model: model, window: window).handles(event) ? "shortcut" : NSApp.mainMenu?.performKeyEquivalent(with: event) == true ? "menu" : "nobody")
    case "copy":  // As Edit > Copy does, which an unseen window doesn't get since it is never the key window.
      let first = window.firstResponder
      print("copy from", first.map { String(describing: type(of: $0)) } ?? "nobody", "| key window", window.isKeyWindow, "| menu finds", NSApp.target(forAction: #selector(NSText.copy(_:))).map { String(describing: type(of: $0)) } ?? "nobody")
      first?.tryToPerform(#selector(NSText.copy(_:)), with: nil)
    case "clipboard": print("clipboard:", (NSPasteboard.general.string(forType: .string) ?? "nothing").debugDescription)
    case "notices": Notices.shared.mode = Notices.Mode(rawValue: value) ?? .quiet
    case "shortcuts":
      print("shortcuts:", model.shortcuts.map { "\($0.key) \($0.value.modifiers.rawValue >> 17) \($0.value.key)" }.sorted().joined(separator: ", "))
      print("menu bar:", NSApp.mainMenu?.items.map { "\($0.title) \($0.submenu?.items.count ?? 0)" } ?? ["none"])
    case "side-transcript":
      func all(_ view: NSView) -> [TranscriptTextView] { (view as? TranscriptTextView).map { [$0] } ?? view.subviews.flatMap(all) }
      if let view = window.contentView { all(view).last?.studio(value) }
    case "side-send":
      guard let server = model.server, let panel = model.panels.selected, panel.kind == .thread else { return print("no side chat") }
      let ref = Ref(server: server.id, id: panel.value)
      model.setSideDraft(ref) { $0.text = value }
      await model.sendSide(ref)
    // Goes back to the last message, keeping the files.
    case "rewind":
      guard let thread = model.openThread, let entry = thread.detail.entries.last(where: { thread.detail.checkpoint(before: $0) != nil }) else { return print("nowhere to go back to") }
      model.rewind(thread, to: entry, restoringFiles: false)
    case "queue": await model.send(.queue)
    case "unqueue":
      if let thread = model.openThread, let first = thread.detail.queued.first { await model.perform(.unqueue(threadId: thread.id.id, runId: first.id)) }
    case "stop": model.stop()
    case "state":
      let thread = model.openThread
      let last = thread?.blocks.last.map { String(String(describing: $0).prefix(70)) } ?? "-"
      print(
        "[\(value)]", model.servers.map { "\($0.name) \($0.status) \($0.shell.threads.count) threads" }, "|", model.selectedThread?.title ?? "none", "|",
        model.selectedThread?.status.rawValue ?? "-", "| pending", thread?.pending.count ?? 0, "| queued", thread?.detail.queued.count ?? 0,
        "| running", thread?.detail.activeRun != nil, "| draft", model.draft.debugDescription, "| problem", model.problem ?? "none", "| last", last)
    case "this-mac": do { try await model.connectThisMac() } catch { print("connecting failed:", error.localizedDescription) }
    case "settings": model.destination = .settings
    // Sets one of this Mac's choices, such as chatWidth=wide.
    case "choose":
      let parts = value.split(separator: "=", maxSplits: 1).map(String.init)
      Choices.shared[parts[0]] = (try? JSON.parse(parts[1])) ?? JSON(parts[1])
    case "leave": model.leavePage()
    case "shelf": ThreadSummary.Shelf(rawValue: value).map(model.toggle)
    // Until tomorrow, or awake again.
    case "snooze", "wake":
      if let ref = model.servers.flatMap(\.shell.threads.values).first(where: { $0.title.localizedStandardContains(value) })?.ref {
        if name == "wake" { model.wake([ref]) } else { model.snooze([ref], until: .now + 86400) }
      }
    case "fold-group": if let group = model.threads(model.visibleOrder.map(\.ref)).compactMap(\.group).first(where: { $0.name.hasPrefix(value) }) { model.toggle(group) } else { print("no group named", value) }
    case "unpin-all": for thread in model.shelves(now: .now).pinned { await model.perform(.unpin(threadId: thread.id), on: model.server(thread.serverId)) }
    case "settle":
      if let thread = model.servers.flatMap(\.shell.threads.values).first(where: { !$0.isSettled && $0.title.localizedStandardContains(value) }) {
        model.settle([thread.ref])
      }
    case "remove": if let server = model.servers.last { model.remove(server) }
    case "add-project": await model.addProject(at: URL(filePath: value))
    case "stream": await Self.measureStream(model, seconds: Double(value) ?? 5)
    // AppKit won't quit while a sheet is open.
    case "quit": if Self.isSeen { exit(0) } else { NSApp.terminate(nil) }
    default:
      if let step = Extensions.app.studioSteps[name] { await step(value, window, model) } else { print("unknown step \(name)") }
    }
  }

  /// A click at a point in the window, delivered to it directly. The pointer stays where it is.
  /// SwiftUI finds what is under the pointer from the event, so the real pointer stays where it is.
  private func hover(_ point: NSPoint, in window: NSWindow) {
    guard let event = NSEvent.mouseEvent(
      with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
    func visit(_ view: NSView) {
      for area in view.trackingAreas {
        guard let owner = area.owner as? NSResponder, view.convert(area.rect.isEmpty ? view.bounds : area.rect, to: nil).contains(point) else { continue }
        owner.mouseMoved(with: event)
      }
      view.subviews.forEach(visit)
    }
    window.contentView.map(visit)
  }

  private func click(_ point: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = [], count: Int = 1) {
    func event(_ type: NSEvent.EventType) -> NSEvent? {
      NSEvent.mouseEvent(
        with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)
    }
    guard let down = event(.leftMouseDown), let up = event(.leftMouseUp) else { return }
    // Lists wait for the release inside the press, so it has to be on its way already.
    NSApp.postEvent(up, atStart: false)
    // Sent straight to the window, it passes the app's own look at clicks by.
    AppDelegate.leaveField(down)
    window.sendEvent(down)
    window.displayIfNeeded()
    CATransaction.flush()
  }

  /// Asks the window server for this one window, which draws glass and blur as they really look.
  /// A process may always read its own windows, so this needs no screen recording permission.
  private func shoot(_ window: NSWindow, to path: String) {
    guard let image = picture(of: window) else { return print("no picture") }
    try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
  }

  private func picture(of window: NSWindow) -> CGImage? {
    typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    let capture = unsafeBitCast(symbol, to: Capture.self)
    let onlyThisWindow: UInt32 = 1 << 3
    let withoutShadow: UInt32 = 1 << 0
    return capture(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadow)?.takeRetainedValue()
  }
}

extension Studio {
  /// The time between one frame's work and the next, on the main thread, for as long as a panel takes to move.
  static func measureStalls(_ name: String, _ start: () -> Void) async {
    let clock = ContinuousClock()
    var gaps: [Duration] = []
    let (began, used) = (clock.now, usage())
    let layouts = TranscriptView.Coordinator.layouts
    start()
    while clock.now - began < .milliseconds(700) {
      let tick = clock.now
      try? await Task.sleep(for: .milliseconds(1))
      gaps.append(clock.now - tick)
    }
    gaps.sort(by: >)
    let late = gaps.filter { $0 > .milliseconds(9) }
    print(name, "| busy \(Int((usage() - used) / 0.7 * 100))% | over 8 ms:", late.count, "| worst:", gaps.prefix(5).map { "\(Int($0 / .milliseconds(1)))" }.joined(separator: " "), "ms | text laid out", TranscriptView.Coordinator.layouts - layouts, "times")
  }

  /// Scrolls through the transcript as fast as it will draw and reports the time per frame.
  static func measureScroll(_ scroll: NSScrollView) {
    guard let document = scroll.documentView else { return }
    let clock = ContinuousClock()
    var times: [Duration] = []
    let steps = 200
    let reach = document.frame.height - scroll.contentView.bounds.height
    for step in 0..<steps {
      let time = clock.measure {
        scroll.contentView.scroll(to: NSPoint(x: 0, y: reach * Double(step) / Double(steps)))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.window?.displayIfNeeded()
        CATransaction.flush()
      }
      times.append(time)
    }
    times.sort()
    print("scroll frame: median", times[steps / 2], "95th", times[steps * 95 / 100], "worst", times[steps - 1])
  }
}

extension Studio {
  static func measureOpening(_ name: String, _ window: NSWindow, _ start: () -> Void) async {
    let clock = ContinuousClock()
    let (began, used, layouts) = (clock.now, usage(), TranscriptView.Coordinator.layouts)
    let old = window.contentView?.first(TranscriptTextView.self)
    var gaps: [Duration] = []
    var shown: Duration?
    start()
    while clock.now - began < .seconds(2) {
      let tick = clock.now
      try? await Task.sleep(for: .milliseconds(1))
      gaps.append(clock.now - tick)
      if shown == nil, let text = window.contentView?.first(TranscriptTextView.self), text !== old, text.textStorage?.length ?? 0 > 0 { shown = clock.now - began }
    }
    gaps.sort(by: >)
    func ms(_ time: Duration) -> String { "\(Int(time / .milliseconds(1)))" }
    print("open \(name) | shown after", shown.map(ms) ?? "never", "ms | busy", Int((usage() - used) * 1000), "ms | stalls:", gaps.prefix(5).map(ms).joined(separator: " "), "ms | wrapped", TranscriptView.Coordinator.layouts - layouts, "times")
  }

  /// Scrolls up through the thread at the screen's own pace, as a finger would, and counts the frames that came late.
  /// Only a window on the screen gives true numbers: one beside it is drawn by the processor, some forty times slower.
  static func measureGlide(_ window: NSWindow, speed: Double) async {
    guard let scroll = window.contentView?.first(TranscriptTextView.self)?.enclosingScrollView, let screen = window.screen ?? NSScreen.main else { return print("no transcript") }
    let glide = Glide(scroll, speed: speed)
    let used = usage()
    let link = screen.displayLink(target: glide, selector: #selector(Glide.step))
    link.add(to: .main, forMode: .common)
    try? await Task.sleep(for: .seconds(4))
    link.invalidate()
    let gaps = zip(glide.times.dropFirst(), glide.times).map { $0 - $1 }.sorted(by: >)
    let frame = link.duration
    print("glide \(speed) | frames", gaps.count, "| late", gaps.count { $0 > frame * 1.5 }, "| worst", gaps.prefix(5).map { "\(Int($0 * 1000))" }.joined(separator: " "), "ms | busy \(Int((usage() - used) / 4 * 100))%")
  }

  private final class Glide: NSObject {
    let scroll: NSScrollView
    let speed: Double
    var times: [Double] = []
    var direction = -1.0
    init(_ scroll: NSScrollView, speed: Double) { (self.scroll, self.speed) = (scroll, speed) }

    @objc func step(_ link: CADisplayLink) {
      times.append(CACurrentMediaTime())
      let clip = scroll.contentView
      let bottom = (scroll.documentView?.frame.height ?? 0) - clip.bounds.height
      if clip.bounds.minY <= 0 { direction = 1 } else if clip.bounds.minY >= bottom { direction = -1 }
      clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + direction * speed))
      scroll.reflectScrolledClipView(clip)
    }
  }

  /// Watches the main thread while an answer streams: how long it was busy, and its longest stall.
  static func measureStream(_ model: AppModel, seconds: Double) async {
    let clock = ContinuousClock()
    let start = clock.now
    var before = usage()
    let first = before
    var worst = Duration.zero
    while clock.now - start < .seconds(seconds) {
      let tick = clock.now
      try? await Task.sleep(for: .milliseconds(4))
      worst = max(worst, clock.now - tick)
      before = usage()
    }
    print("main thread busy \(Int((before - first) / seconds * 100))%, longest stall \(worst), running \(model.openThread?.detail.activeRun != nil)")
  }

  private static func usage() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
  }
}

/// A drag without the pointer: it asks the list for the row's contents and offers them to the view
/// under the end point, with the same calls the system makes.
private final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
  let window: NSWindow
  let draggingPasteboard = NSPasteboard(name: .init("no.okal.o2code.studio"))
  var draggingLocation: NSPoint

  init(window: NSWindow, at point: NSPoint) {
    self.window = window
    draggingLocation = point
  }

  static func run(from: NSPoint, to: NSPoint, in window: NSWindow, midway: () -> Void) async -> String {
    var view = window.contentView?.superview?.hitTest(from)
    while let next = view, !(next is NSOutlineView) { view = next.superview }
    guard let list = view as? NSOutlineView else { return "no list there" }
    let row = list.row(at: list.convert(from, from: nil))
    guard row >= 0, let item = list.item(atRow: row) else { return "no row there" }
    (LiveDragTest.pointer, AppModel.pretendsDrag) = (from, true)
    defer { (LiveDragTest.pointer, AppModel.pretendsDrag) = (nil, false) }
    guard let writer = list.dataSource?.outlineView?(list, pasteboardWriterForItem: item) else { return "row can't be dragged" }
    let drag = FakeDrag(window: window, at: from)
    drag.draggingPasteboard.clearContents()
    drag.draggingPasteboard.writeObjects([writer])
    drag.source = list
    // The places to drop appear now, and the rows move.
    try? await Task.sleep(for: .milliseconds(200))
    for step in 1...30 {
      let part = Double(step) / 30
      LiveDragTest.pointer = NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
      try? await Task.sleep(for: .milliseconds(12))
    }
    drag.draggingLocation = to
    let types = Set(drag.draggingPasteboard.types ?? [])
    /// The innermost view that takes such a drag, as the system would find it.
    func taker(_ view: NSView) -> NSView? {
      guard !view.isHidden, view.bounds.contains(view.convert(to, from: nil)) else { return nil }
      for child in view.subviews.reversed() { if let found = taker(child) { return found } }
      return types.isDisjoint(with: view.registeredDraggedTypes) ? nil : view
    }
    guard let target = window.contentView?.superview.flatMap(taker) else { return "nothing takes it there" }
    let name = String(describing: type(of: target))
    _ = target.draggingEntered(drag)
    if ProcessInfo.processInfo.environment["O2_SCAN"] != nil {
      // Where between two rows the list would take it.
      var line = ""
      for step in 0..<70 {
        drag.draggingLocation = NSPoint(x: to.x, y: to.y - Double(step) * 2)
        line += target.draggingUpdated(drag).isEmpty ? "." : "#"
      }
      print("scan:", line)
      drag.draggingLocation = to
    }
    let operation = target.draggingUpdated(drag)
    try? await Task.sleep(for: .milliseconds(250))
    midway()
    guard !operation.isEmpty else {
      target.draggingExited(drag)
      return "refused by \(name)"
    }
    guard target.prepareForDragOperation(drag), target.performDragOperation(drag) else { return "not performed by \(name)" }
    target.concludeDragOperation(drag)
    return "dropped on \(name)"
  }

  var source: Any?
  var draggingSource: Any? { source }
  var draggingDestinationWindow: NSWindow? { window }
  var draggingSourceOperationMask: NSDragOperation { [.move, .copy, .generic] }
  var draggedImageLocation: NSPoint { draggingLocation }
  var draggedImage: NSImage? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation = NSDraggingFormation.default
  var animatesToDestination = false
  var numberOfValidItemsForDrop = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}
