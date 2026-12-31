import O2Core
import T3Kit
import Testing

@testable import Composer

@MainActor @Test func contextPicturesAreSentAsAttachments() {
  let picture = DraftContext(kind: "image", label: "Page", fields: ["attachmentId": "a1", "name": "page.png", "mimeType": "image/png", "sizeBytes": 12, "extra": "x"])
  let others = [DraftContext(kind: "terminal", label: "Terminal", fields: ["attachmentId": "a2"]), DraftContext(kind: "file", label: "Not uploaded")]
  #expect(Draft.attachments(of: [picture] + others) == [["id": "a1", "type": "image", "name": "page.png", "mimeType": "image/png", "sizeBytes": 12]])
}

@Test func uploadLimitsFollowRouteAndMachine() {
  let mib = 1024 * 1024
  let large: JSON = ["maxUploadBytes": 2147483648]
  for host in ["localhost", "workstation.local", "workstation.lan", "workstation.ts.net", "workstation.home.arpa"] {
    #expect(FileInfo.fileLimit(host: host, capability: large) == 2048 * mib)
  }
  #expect(FileInfo.fileLimit(host: "public.invalid", capability: large) == 50 * mib)
  #expect(FileInfo.fileLimit(host: "local.invalid", capability: ["maxUploadBytes": 8192]) == 8192)
  #expect(FileInfo.fileLimit(host: "workstation", capability: nil) == 50 * mib)
}

@Test func imageBudgetCountsContextImages() throws {
  let mib = 1024 * 1024
  let images: [JSON] = [["type": "image", "sizeBytes": .number(Double(70 * mib))], ["type": "file", "sizeBytes": 300]]
  let used = Draft.imageBytes(images)
  try FileInfo.check(size: 10 * mib, image: true, otherImages: used, fileLimit: 0)
  #expect(throws: ComposeError.self) {
    try FileInfo.check(size: 10 * mib, image: true, otherImages: used + 1, fileLimit: 0)
  }
  #expect(throws: ComposeError.self) {
    try FileInfo.check(size: 10 * mib + 1, image: true, otherImages: 0, fileLimit: 0)
  }
}
