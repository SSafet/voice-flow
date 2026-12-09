# Dictation

## OpenRouter dictation is sent while you speak

- Decision: Safet asked to "switch to some openrouter streaming models". OpenRouter has no streaming speech-to-text model or live audio API, so OpenRouter dictation is cut at pauses into pieces of 10 to 25 s, and each piece is sent the moment it is cut. On release only the last piece is sent, and the texts are joined in order. The default model stays `openai/gpt-transcribe`. Android sends the same pieces in parallel after the recording ends.
- Why: a 106.8 s dictation waited 149 s for one stalled request on 2026-12-09.
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T21:13Z ("switch to some openrouter streaming models and first merge and install the app")
- Applies to: `OpenRouterTranscriber`, `SpeechPieces`, `PieceByPieceTranscription`, Android `Transcriber`, Android `SpeechPieces`
- Enforced by: `tests/speech_to_text/main.swift` (pieces sent while speaking, joined in order), `android/app/src/test/kotlin/com/voiceflow/mobile/TranscriberAndQueueTest.kt`
- Breaks if violated: a long OpenRouter dictation goes up as one request after release again.
- Open: OpenRouter has no streaming model, so pieces are what this change delivers in place of one. Safet has not seen this yet. The model comparison waits on the `Voice Flow OpenRouter` key request.

## A transcription can be stopped and never waits without end

- Decision: every transcription request has a hard total deadline and one retry. Escape, or a click on the pill, stops a transcription in flight. A stopped or timed-out recording stays in the Inbox as not sent, with Play, Send again and Discard.
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T21:13Z, the Chief's brief for this change ("pressing Escape or clicking the spinning pill aborts the hung request cleanly and leaves the recording safely in Inbox")
- Applies to: `TranscriptionNetwork.send`, `TranscriptionsInFlight`, `AppDelegate.pillClicked`, `AppDelegate.handleVoiceFlowEscape`, Android `Net.postJson`
- Enforced by: `tests/speech_to_text/main.swift` (a stalled answer times out and the recording stays; stopping aborts every request and keeps the recording)
- Breaks if violated: a stalled request spins the pill with no way out.
- Note: while a transcription is in flight, a click on the pill stops it instead of opening the panel or a push stack. Escape typed in any app stops it too.
- Open: the brief is the Chief's wording, not Safet's. He has not seen the pill-click rule yet.
