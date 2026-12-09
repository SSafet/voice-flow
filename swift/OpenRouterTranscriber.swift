import Foundation

struct OpenRouterTranscriber: Transcriber {
    static let piecesInParallel = 4

    var baseURL: URL
    var deadline: (Double) -> TimeInterval

    init(baseURL: URL = TranscriptionNetwork.qaURL("VOICE_FLOW_QA_OPENROUTER_URL")
            ?? URL(string: "https://openrouter.ai/api/v1")!,
         deadline: @escaping (Double) -> TimeInterval = { 10 + $0 / 5 }) {
        self.baseURL = baseURL
        self.deadline = deadline
    }

    func startLive(_ request: TranscriptionRequest) -> LiveTranscription? {
        PieceByPieceTranscription { pcm in try await transcribe(piece: pcm, request) }
    }

    func transcribe(pcm: Data, _ request: TranscriptionRequest) async throws -> String {
        try await SpeechPieces.transcribe(pcm, pieces: .whileSpeaking, inParallel: Self.piecesInParallel) { piece in
            try await transcribe(piece: piece, request)
        }
    }

    func transcribe(piece pcm: Data, _ request: TranscriptionRequest) async throws -> String {
        guard pcm.count >= AudioRecorder.sampleRate / 5 else { return "" }
        var http = URLRequest(url: baseURL.appendingPathComponent("audio/transcriptions"))
        http.httpMethod = "POST"
        http.timeoutInterval = deadline(TranscriptionNetwork.seconds(pcm))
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
