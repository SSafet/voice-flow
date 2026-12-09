import Foundation

struct OpenRouterTranscriber: Transcriber {
    var baseURL: URL

    init(baseURL: URL = TranscriptionNetwork.qaURL("VOICE_FLOW_QA_OPENROUTER_URL")
            ?? URL(string: "https://openrouter.ai/api/v1")!) {
        self.baseURL = baseURL
    }

    func transcribe(pcm: Data, _ request: TranscriptionRequest) async throws -> String {
        guard pcm.count >= AudioRecorder.sampleRate / 5 else { return "" }
        var http = URLRequest(url: baseURL.appendingPathComponent("audio/transcriptions"))
        http.httpMethod = "POST"
        http.timeoutInterval = 20 + TranscriptionNetwork.seconds(pcm) / 4
        http.setValue("Bearer \(request.key)", forHTTPHeaderField: "Authorization")
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data = try await TranscriptionNetwork.send(http, body: Self.body(pcm: pcm, request), for: .openRouter)
        guard let text = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["text"] as? String else {
            throw request.failure(.busy)
        }
        return text
    }

    static func body(pcm: Data, _ request: TranscriptionRequest) -> Data {
        var body: [String: Any] = [
            "model": request.model.id,
            "input_audio": ["data": TranscriptionNetwork.wav(pcm: pcm).base64EncodedString(), "format": "wav"],
            "response_format": "json",
        ]
        if request.model.takesSpecialWords, !request.vocabulary.isEmpty { body["keyterms"] = request.vocabulary }
        return try! JSONSerialization.data(withJSONObject: body)
    }
}
