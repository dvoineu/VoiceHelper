import Foundation

/// Speech-to-text over any OpenAI-compatible `/audio/transcriptions` endpoint:
/// OpenAI (whisper-1, gpt-4o-transcribe), Groq, OpenRouter, local servers, …
enum OpenAITranscriber {

    struct Config {
        var baseURL: String
        var apiKey: String
        var model: String
        var language: String?   // nil = auto-detect
    }

    private struct Response: Decodable {
        let text: String
    }

    static func transcribe(_ recording: AudioRecorder.Recording, config: Config) async throws -> String {
        guard !recording.samples.isEmpty else { throw TranscriptionError.emptyAudio }
        guard !config.apiKey.isEmpty else { throw TranscriptionError.missingAPIKey("the transcription API") }

        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base + "/audio/transcriptions") else {
            throw TranscriptionError.invalidURL
        }

        let boundary = "VoiceHelper-\(UUID().uuidString)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append(value.data(using: .utf8)!)
            body.append("\r\n".data(using: .utf8)!)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(AudioEncoding.wav(from: recording.samples))
        body.append("\r\n".data(using: .utf8)!)

        field("model", config.model.isEmpty ? "whisper-1" : config.model)
        if let language = config.language, !language.isEmpty, language != "auto" {
            field("language", language)
        }
        field("response_format", "json")
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw TranscriptionError.decoding }
            guard (200..<300).contains(http.statusCode) else {
                let body = String(data: data.prefix(400), encoding: .utf8) ?? ""
                throw TranscriptionError.http(http.statusCode, body)
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            return decoded.text.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.network(error.localizedDescription)
        }
    }
}
