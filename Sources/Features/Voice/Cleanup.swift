import Foundation
import O2Core

/// T3's clean-up of a transcript by the server's text generation model (`/api/voice/post-process`).
/// The server gets text only, never sound.
nonisolated enum Cleanup {
  struct Request: Codable, Equatable, Sendable {
    struct Options: Codable, Equatable, Sendable {
      struct Prompt: Codable, Equatable, Sendable {
        var mode: String
        var customInstructions: String
      }
      var speechCustomWords: [DictionaryWord]
      var speechPostProcessingPrompt: Prompt
      var speechCorrectionWord: String?
    }
    struct Draft: Codable, Equatable, Sendable {
      struct Selection: Codable, Equatable, Sendable {
        var start: Int
        var end: Int
      }
      var text: String
      var selection: Selection
    }
    var transcript: String
    var draft: Draft
    var options: Options
  }

  /// The transcript with the text around where it stands, at most 1024 characters on each side.
  static func request(_ transcript: String, around draft: String, at place: Int, settings: VoiceSettings) -> Request {
    let text = draft as NSString
    var start = max(0, place - 1024)
    var end = min(text.length, place + 1024)
    // Never half a character.
    if start > 0, UTF16.isTrailSurrogate(text.character(at: start)) { start += 1 }
    if end < text.length, UTF16.isTrailSurrogate(text.character(at: end)) { end -= 1 }
    let caret = place - start
    let instructions = settings.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
    let cue = settings.correctionCue.trimmingCharacters(in: .whitespacesAndNewlines)
    return Request(
      transcript: transcript.trimmingCharacters(in: .whitespacesAndNewlines),
      draft: .init(text: text.substring(with: NSRange(location: start, length: end - start)), selection: .init(start: caret, end: caret)),
      options: .init(
        speechCustomWords: settings.dictionary,
        speechPostProcessingPrompt: .init(mode: instructions.isEmpty ? "default" : "custom", customInstructions: instructions),
        speechCorrectionWord: cue.isEmpty ? nil : String(cue.prefix(50))))
  }

  struct Failure: LocalizedError {
    let errorDescription: String?
  }

  static func run(_ body: Request, at base: URL, token: String) async throws -> String {
    var request = URLRequest(url: base.appending(path: "api/voice/post-process"), timeoutInterval: 60)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(body)
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if status == 404 { throw Failure(errorDescription: "This server is too old to clean up transcripts.") }
    struct Answer: Decodable { let text: String }
    guard status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
      throw Failure(errorDescription: "The server couldn’t clean up the transcript.")
    }
    return answer.text
  }
}
