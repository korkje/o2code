import AppKit
import O2Core
import T3Kit

/// Pointing at a page, as T3's composer records it (composerContext.ts, composerContextRecords.ts).
enum Annotation {
  static let elementLimit = 50

  struct Target: Equatable {
    var comment: String
    var pageURL: String
    var pageTitle: String?
    var elements: [(id: String, element: JSON)]
    var regions: Int

    static func == (one: Target, other: Target) -> Bool {
      one.comment == other.comment && one.pageURL == other.pageURL && one.pageTitle == other.pageTitle && one.regions == other.regions
        && one.elements.map(\.id) == other.elements.map(\.id) && one.elements.map(\.element) == other.elements.map(\.element)
    }
  }

  /// The record for the message. `screenshot` is the producer id of the picture's own record.
  static func context(id: String, of target: Target, screenshot: String?) -> DraftContext {
    let comment = target.comment.trimmingCharacters(in: .whitespacesAndNewlines)
    let elements = target.elements.prefix(elementLimit)
    var parts: [String] = []
    let plural = { (count: Int, noun: String) in "\(count) \(noun)\(count == 1 ? "" : "s")" }
    if !target.elements.isEmpty { parts.append(plural(target.elements.count, "selected element")) }
    if target.regions > 0 { parts.append(plural(target.regions, "marked region")) }
    var fields: [String: JSON] = [
      "annotationId": .string(id),
      "pageUrl": .string(truncate(target.pageURL, 2048)),
      "pageTitle": JSON(target.pageTitle.map { truncate($0, 2048) }),
      "comment": .string(clamp(comment, 8000)),
      "targetSummary": .string(parts.joined(separator: ", ")),
      "styleChanges": [],
      "styleChangeDetails": [],
    ]
    if !elements.isEmpty {
      fields["elements"] = .array(elements.map(\.element))
      fields["elementIds"] = .array(elements.map { .string($0.id) })
    }
    if target.regions > 0 { fields["regionCount"] = .number(Double(target.regions)) }
    if let screenshot { fields["screenshotContextId"] = .string("image_\(screenshot)") }
    return DraftContext(
      id: "preview-annotation_\(id)", kind: "preview-annotation", label: label(comment: comment, pageTitle: target.pageTitle), fields: fields)
  }

  /// The comment on one line, cut before 48 UTF-16 units without splitting a character.
  static func label(comment: String, pageTitle: String?) -> String {
    let line = comment.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    var label = line
    if line.utf16.count > 48 {
      var cut = ""
      var units = 0
      for character in line {
        units += character.utf16.count
        if units >= 48 { break }
        cut.append(character)
      }
      label = cut.trimmingCharacters(in: .whitespaces) + "…"
    } else if line.isEmpty {
      label = pageTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if label.isEmpty { label = "Preview annotation" }
    }
    let clean = label.split { "[]\\".contains($0) || $0.isWhitespace }.joined(separator: " ")
    return clean.isEmpty ? "preview-annotation" : truncate(clean, 200)
  }

  /// What a page said about an element, held to T3's limits. A page can say anything.
  static func element(_ raw: [String: Any], pageURL: String, pageTitle: String?) -> JSON? {
    let tag = (raw["tag"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !tag.isEmpty, !pageURL.isEmpty else { return nil }
    func short(_ value: Any?) -> JSON {
      let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return text.isEmpty ? .null : .string(truncate(text, 2048))
    }
    func long(_ value: Any?) -> JSON {
      .string(truncate((value as? String ?? "").replacing("\r\n", with: "\n").trimmingCharacters(in: .newlines), 4000))
    }
    func number(_ value: Any?) -> JSON { (value as? Int).flatMap { $0 >= 0 ? .number(Double($0)) : nil } ?? .null }
    let source: JSON = (raw["source"] as? [String: Any]).map {
      [
        "functionName": short($0["functionName"]), "fileName": short($0["fileName"]),
        "lineNumber": number($0["lineNumber"]), "columnNumber": number($0["columnNumber"]),
      ]
    } ?? .null
    return [
      "pageUrl": .string(truncate(pageURL, 2048)), "pageTitle": JSON(pageTitle.map { truncate($0, 2048) }),
      "tagName": .string(truncate(tag, 255)), "selector": short(raw["selector"]), "htmlPreview": long(raw["html"]),
      "componentName": short(raw["component"]), "source": source, "styles": long(raw["styles"]),
    ]
  }

  private static func truncate(_ text: String, _ limit: Int) -> String {
    text.utf16.count <= limit ? text : prefix(text, limit - 1) + "…"
  }

  private static func clamp(_ text: String, _ limit: Int) -> String {
    let marker = "\n… truncated …"
    return text.utf16.count <= limit ? text : prefix(text, limit - marker.utf16.count) + marker
  }

  /// The first UTF-16 units, short of half a character.
  private static func prefix(_ text: String, _ units: Int) -> String {
    var end = text.utf16.index(text.utf16.startIndex, offsetBy: units)
    while end.samePosition(in: text.unicodeScalars) == nil { end = text.utf16.index(before: end) }
    return String(text.unicodeScalars[..<end])
  }
}

/// Puts a picture beside the message: uploaded as T3's composer does it, then attached.
enum Pictures {
  struct Failure: LocalizedError {
    let errorDescription: String?
  }

  static func attach(_ png: Data, named name: String, id: String, to model: AppModel, on server: Server?) async throws {
    guard let server, let connection = server.connection, server.status == .online else {
      throw Failure(errorDescription: "The thread’s machine is offline.")
    }
    var data = png
    var mime = "image/png"
    var name = name + ".png"
    // T3 takes images up to 10 MB.
    if data.count > 10 << 20, let jpeg = NSBitmapImageRep(data: png)?.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
      data = jpeg
      mime = "image/jpeg"
      name = (name as NSString).deletingPathExtension + ".jpg"
    }
    let destination = model.destination
    var fields: [String: JSON] = ["name": .string(name), "mimeType": .string(mime), "sizeBytes": .number(Double(data.count))]
    let ticket = try await connection.call("attachments.createUploadUrl", .object(fields))
    guard let token = ticket["attachmentId"], let path = ticket["relativeUrl"]?.string, path.hasPrefix("/api/attachments/upload/"),
      let url = URL(string: path, relativeTo: server.session.server.base)
    else { throw Failure(errorDescription: "The picture couldn’t be uploaded.") }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue(mime, forHTTPHeaderField: "Content-Type")
    let (_, response) = try await URLSession.shared.upload(for: request, from: data)
    guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status), model.destination == destination else {
      _ = try? await connection.call("attachments.delete", ["attachmentId": token])
      throw Failure(errorDescription: "The picture couldn’t be uploaded.")
    }
    fields["attachmentId"] = token
    model.attach(DraftContext(id: id, kind: "image", label: name, fields: fields))
  }
}
