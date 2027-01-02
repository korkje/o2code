import AppKit
import ImageIO
import O2Core
import QuickLookThumbnailing
import T3Kit
import UniformTypeIdentifiers

struct ComposeError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

nonisolated struct FileInfo {
  var url: URL
  var name: String
  var mime: String
  var size: Int
  var image: Bool { ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(mime) }

  /// Whether a file of this name is sent as a picture.
  static func becomesImage(_ name: String) -> Bool {
    let mime = UTType(filenameExtension: (name as NSString).pathExtension)?.preferredMIMEType ?? ""
    return ["image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/heif"].contains(mime)
  }

  /// T3 offers larger uploads only on a direct route, up to the machine's own limit.
  static func fileLimit(host: String, capability: JSON?) -> Int {
    let mib = 1024 * 1024
    let direct = capability?["tailscalePeer"]?.bool == true || isDirect(host)
    return min(capability?["maxUploadBytes"]?.int ?? 50 * mib, (direct ? 2048 : 50) * mib)
  }

  private static func isDirect(_ host: String) -> Bool {
    let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
    if name.isEmpty { return false }
    if !name.contains(".") && !name.contains(":") || name == "home.arpa" { return true }
    if [".localhost", ".local", ".home.arpa", ".lan", ".ts.net"].contains(where: name.hasSuffix) { return true }
    var address = in6_addr()
    if inet_pton(AF_INET6, name, &address) == 1 {
      let bytes = withUnsafeBytes(of: &address) { Array($0) }
      if bytes.prefix(15).allSatisfy({ $0 == 0 }) && bytes[15] <= 1 { return true }
      if bytes[0] & 0xfe == 0xfc || bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 { return true }
      guard bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 255, bytes[11] == 255 else { return false }
      return privateAddress(bytes[12], bytes[13])
    }
    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
    let bytes = parts.compactMap { UInt8($0) }
    return parts.count == 4 && bytes.count == 4 && privateAddress(bytes[0], bytes[1])
  }

  private static func privateAddress(_ first: UInt8, _ second: UInt8) -> Bool {
    switch (first, second) {
    case (0, _), (10, _), (127, _), (100, 64...127), (172, 16...31), (192, 168), (169, 254), (198, 18...19): true
    default: false
    }
  }

  static func check(size: Int, image: Bool, otherImages: Int, fileLimit: Int) throws {
    let mib = 1024 * 1024
    if image && size > 10 * mib { throw ComposeError("This image is over 10 MB.") }
    if image && otherImages > 80 * mib - size { throw ComposeError("Images must total 80 MB or less.") }
    if !image && size > fileLimit {
      let limit = ByteCountFormatter.string(fromByteCount: Int64(fileLimit), countStyle: .binary)
      throw ComposeError("This connection accepts files up to \(limit).")
    }
  }

  @concurrent static func read(_ url: URL, data: Data?) async throws -> Self {
    if let data { try data.write(to: url, options: .atomic) }
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentTypeKey])
    guard values.isRegularFile == true, let size = values.fileSize else { throw ComposeError("Choose a regular file.") }
    let mime = values.contentType?.preferredMIMEType ?? "application/octet-stream"
    let file = Self(url: url, name: url.lastPathComponent, mime: mime, size: size)
    guard ["image/heic", "image/heif"].contains(mime) || file.image && size > 10 * 1024 * 1024 else { return file }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ComposeError("This image couldn’t be opened.") }
    for pixels in [4096, 3072, 2048, 1024] {
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: pixels,
      ]
      guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { break }
      let bytes = NSMutableData()
      guard let target = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { break }
      CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
      guard CGImageDestinationFinalize(target), bytes.length <= 10 * 1024 * 1024 else { continue }
      let output = temporary(url.deletingPathExtension().lastPathComponent + ".jpg")
      try bytes.write(to: output, options: .atomic)
      return Self(url: output, name: output.lastPathComponent, mime: "image/jpeg", size: bytes.length)
    }
    throw ComposeError("This image couldn’t be converted to JPEG.")
  }

  static func temporary(_ name: String) -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return folder.appending(path: name)
  }
}

nonisolated private final class UploadProgress: NSObject, URLSessionTaskDelegate {
  let update: @Sendable (Double) -> Void
  init(update: @escaping @Sendable (Double) -> Void) { self.update = update }

  func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
    totalBytesSent: Int64, totalBytesExpectedToSend total: Int64) {
    if total > 0 { update(Double(totalBytesSent) / Double(total)) }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

@Observable final class Upload: Identifiable {
  let id: String
  let source: URL?
  let serverId: String
  var name: String
  var data: Data?
  var thumbnail: NSImage?
  var progress = 0.0
  var failure: String?
  var attachment: JSON?
  var imageBytes = 0
  var uploaded: Date?
  private var task: Task<Void, Never>?
  private var temporary: [URL] = []

  init(url: URL, data: Data?, id: String? = nil, server: Server) {
    self.id = id ?? UUID().uuidString.lowercased()
    source = url
    self.data = data
    name = url.lastPathComponent
    serverId = server.id
    if data != nil { temporary.append(url) }
  }

  init?(saved: JSON) {
    guard let server = saved["server"]?.string, let name = saved["name"]?.string, let id = saved["id"]?.string else { return nil }
    serverId = server
    self.name = name
    self.id = id
    source = nil
    attachment = saved["attachment"]
    uploaded = saved["date"]?.date
    if attachment == nil || expired { failure = "Attach this file again." }
    imageBytes = attachment?["type"] == "image" ? attachment?["sizeBytes"]?.int ?? 0 : 0
  }

  var expired: Bool { uploaded.map { $0.timeIntervalSinceNow < -86400 } ?? false }
  var saved: JSON {
    var fields = ["server": JSON(serverId), "name": JSON(name), "id": JSON(id)]
    fields["attachment"] = attachment
    fields["date"] = uploaded.map(JSON.date)
    return .object(fields)
  }

  var context: DraftContext? {
    guard var fields = attachment?.object, let kind = fields.removeValue(forKey: "type")?.string else { return nil }
    fields["attachmentId"] = fields.removeValue(forKey: "id")
    return DraftContext(id: id, kind: kind, label: name, fields: fields)
  }

  /// What stands for it in the text, also before it is uploaded.
  var reference: String {
    let kind = attachment?["type"]?.string ?? (FileInfo.becomesImage(name) ? "image" : "file")
    return DraftContext(id: id, kind: kind, label: name).reference
  }

  func start(on server: Server, fileLimit: Int, others: @escaping () -> Int, changed: @escaping () -> Void) {
    guard let source, server.id == serverId else { return }
    failure = nil
    progress = 0
    task = Task {
      defer { task = nil; changed() }
      var pending: JSON?
      do {
        guard let connection = server.connection, server.status == .online else { throw ComposeError("Offline. Retry when connected.") }
        let info = try await FileInfo.read(source, data: data)
        if info.url != source { temporary.append(info.url) }
        data = nil
        try Task.checkCancellation()
        try FileInfo.check(size: info.size, image: info.image, otherImages: others(), fileLimit: fileLimit)
        imageBytes = info.image ? info.size : 0
        name = info.name
        let thumbnailRequest = QLThumbnailGenerator.Request(fileAt: info.url, size: CGSize(width: 42, height: 42), scale: 2, representationTypes: .all)
        Task { thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: thumbnailRequest).nsImage }
        var fields: [String: JSON] = ["name": JSON(name), "mimeType": JSON(info.mime), "sizeBytes": .number(Double(info.size))]
        if !info.image { fields["type"] = "file" }
        let ticket = try await connection.call("attachments.createUploadUrl", .object(fields))
        guard let token = ticket["attachmentId"], let path = ticket["relativeUrl"]?.string,
          path.hasPrefix("/api/attachments/upload/"), let url = URL(string: path, relativeTo: server.session.server.base) else {
          throw ComposeError("Couldn’t start the upload.")
        }
        pending = token
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(info.mime, forHTTPHeaderField: "Content-Type")
        let delegate = UploadProgress { [self] value in
          Task { @MainActor in
            if value - self.progress >= 0.02 { self.progress = value }
          }
        }
        let (_, response) = try await URLSession.shared.upload(for: request, fromFile: info.url, delegate: delegate)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
          throw ComposeError("The upload failed. Try again.")
        }
        fields["type"] = info.image ? "image" : "file"
        fields["id"] = token
        attachment = .object(fields)
        uploaded = .now
        progress = 1
      } catch {
        failure = error.localizedDescription
        if let pending { Self.discard(pending, on: server) }
      }
    }
  }

  func remove(from server: Server? = nil) {
    task?.cancel()
    if let server, server.id == serverId, let token = attachment?["id"] { Self.discard(token, on: server) }
    for url in temporary { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
  }

  private static func discard(_ id: JSON, on server: Server) {
    Task { _ = try? await server.connection?.call("attachments.delete", ["attachmentId": id]) }
  }
}
