import AppKit
import O2Core

extension VisualsFeature {
  /// Steps for dev/studio.sh, for what a test run can't click or see.
  static func addStudioSteps(_ app: inout Extensions) {
    app.studioSteps["visual-state"] = { name, _, _ in
      let lines = shown.compactMap { entry -> String? in
        if let visual = entry.visual {
          return "visual “\(visual.reference.title)” height \(Int(visual.item?.height ?? 0)) loaded \(visual.page != nil) shown \(visual.isShown) \(visual.error ?? "")"
        }
        if let app = entry.app { return "app \(app.reference.server) height \(Int(app.item?.height ?? 0)) \(app.state) expanded \(app.isExpanded) asking \(app.asking.count)" }
        return nil
      }
      let drawings = Drawer.shared.done.map { key, outcome -> String in
        switch outcome {
        case .picture(let picture): "\(key.kind.rawValue) \(key.isDark ? "dark" : "light") \(Int(picture.size.width))x\(Int(picture.size.height))"
        case .broken(let reason): "\(key.kind.rawValue) broken: \(reason)"
        }
      }
      print("[\(name)]", (lines + drawings.sorted()).joined(separator: " | "))
    }
    // The nth visual or app of the run, counted from 0, in the larger window.
    app.studioSteps["visual-expand"] = { value, _, _ in
      let alive = shown.filter { $0.visual != nil || $0.app != nil }
      guard let entry = alive[safe: Int(value) ?? 0] else { return print("no visual \(value)") }
      entry.visual?.expand()
      entry.app?.expand()
    }
    // The first diagram or formula drawn, as a click on it opens it.
    app.studioSteps["visual-enlarge"] = { kind, _, _ in
      for (key, outcome) in Drawer.shared.done where key.kind.rawValue == kind {
        if case .picture(let picture) = outcome { return Viewer.drawing(key.kind, key.source, picture) }
      }
      print("nothing drawn of \(kind)")
    }
    app.studioSteps["visual-window"] = { path, window, _ in
      guard let view = Viewer.current?.window.contentView else { return print("no larger window") }
      // In the run's light or dark, which only its own window was given.
      view.window?.appearance = window.effectiveAppearance
      try? await Task.sleep(for: .seconds(1))
      view.layoutSubtreeIfNeeded()
      // A web view draws in another process, so it is photographed apart and laid in.
      var web: (NSImage, NSRect)?
      if let found = view.first(PageWebView.self), let image = try? await found.takeSnapshot(configuration: nil) {
        web = (image, found.convert(found.bounds, to: view))
      }
      guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return print("nothing to draw") }
      view.effectiveAppearance.performAsCurrentDrawingAppearance {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.windowBackgroundColor.setFill()
        view.bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let (image, frame) = web {
          NSGraphicsContext.saveGraphicsState()
          NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
          let y = view.isFlipped ? view.bounds.height - frame.maxY : frame.minY
          image.draw(in: NSRect(x: frame.minX, y: y, width: frame.width, height: frame.height))
          NSGraphicsContext.restoreGraphicsState()
        }
      }
      try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
    }
    // A click as WebKit's own tests make one: the page hears nothing of an event sent to a window.
    app.studioSteps["visual-click"] = { value, window, _ in
      let numbers = value.split(separator: "x").compactMap { Double($0) }
      let point = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
      guard let web = window.contentView?.hitTest(point) as? PageWebView else { return print("no page there") }
      for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        guard let event = NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0)
        else { return }
        switch type {
        case .mouseMoved: web.mouseMoved(with: event)
        case .leftMouseDown: web.mouseDown(with: event)
        default: web.mouseUp(with: event)
        }
        try? await Task.sleep(for: .milliseconds(200))
      }
    }
    app.studioSteps["visual-close"] = { _, _, _ in Viewer.close() }
    // Answers the question an app is asking.
    app.studioSteps["visual-answer"] = { value, window, _ in
      for app in shown.compactMap(\.app) {
        guard let alert = app.asking.first else { continue }
        print("asked:", alert.messageText, (alert.accessoryView?.first(NSTextView.self)?.string ?? "").debugDescription)
        // A test run keeps its sheets, so they have no parent to ask.
        window.endSheet(alert.window, returnCode: value == "yes" ? .alertFirstButtonReturn : .alertSecondButtonReturn)
        return
      }
      print("nothing is asked")
    }
    app.studioSteps["visual-save"] = { _, _, _ in shown.compactMap(\.visual).first?.save() }
    app.studioSteps["visual-browser"] = { _, _, _ in shown.compactMap(\.visual).first?.openInBrowser() }
    app.studioSteps["visual-link"] = { href, _, model in
      if let url = URL(string: href) { model.open(link: url) } else { print("not a link: \(href)") }
    }
    app.studioSteps["visual-media"] = { _, _, _ in
      guard let player = Media.player, let item = player.currentItem else { return print("no film or sound open") }
      let length = (try? await item.asset.load(.duration).seconds) ?? 0
      print("media: length", (length * 10).rounded() / 10, "status", item.status.rawValue, item.error?.localizedDescription ?? "")
    }
  }
}
