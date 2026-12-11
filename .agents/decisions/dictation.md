# Dictation

## OpenRouter dictation is sent while you speak

- Decision: Safet asked to "switch to some openrouter streaming models". OpenRouter has no streaming speech-to-text model or live audio API, so OpenRouter dictation is cut at pauses into pieces of 10 to 25 s, and each piece is sent the moment it is cut. On release only the last piece is sent, and the texts are joined in order. The default model stays `openai/gpt-transcribe`. Android does the same since 2026-12-11 ("The phone sends your recording when you stop, not while you're still talking. - cant we fix it").
- Why: a 106.8 s dictation waited 149 s for one stalled request on 2026-12-09.
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T21:13Z ("switch to some openrouter streaming models and first merge and install the app")
- Applies to: `OpenRouterTranscriber`, `SpeechPieces`, `PieceByPieceTranscription`, Android `Transcriber`, Android `SpeechPieces`, Android `SpokenPieces`
- Enforced by: `tests/speech_to_text/main.swift` (pieces sent while speaking, joined in order), `android/app/src/test/kotlin/com/voiceflow/mobile/SpokenPiecesTest.kt` (the same on the phone), `android/app/src/test/kotlin/com/voiceflow/mobile/TranscriberAndQueueTest.kt`
- Breaks if violated: a long OpenRouter dictation goes up as one request after release again.
- Open: OpenRouter has no streaming model, so pieces are what this change delivers in place of one. Safet has not seen this yet. The model comparison waits on the `Voice Flow OpenRouter` key request.

## Any OpenRouter transcription model can be chosen

- Decision: "you should probably let me chose from all openrouter models that are using the implemented api". Settings on Mac and Android list every model OpenRouter serves on `/api/v1/audio/transcriptions`, read from OpenRouter's public catalog and cached, with price per minute. `openai/gpt-transcribe` stays the default, and a saved model that is not in the list is kept.
- Date: 2026-12-10
- Source: mcp:8a749d63 2026-12-09T22:15Z ("you should probably let me chose from all openrouter models that are using the implemented api")
- Applies to: `OpenRouterTranscriptionCatalog` (Mac and Android), the dictation model pickers in `Settings.swift` and Android `VoiceSettings`
- Enforced by: `tests/speech_to_text/main.swift` (catalog filtering, prices, offline fallback, kept model), `android/app/src/test/kotlin/com/voiceflow/mobile/OpenRouterTranscriptionCatalogTest.kt`
- Breaks if violated: the picker goes back to a fixed list, or offers chat and speech models.

## A transcription can be stopped and never waits without end

- Decision: every transcription request has a hard total deadline and one retry. Escape, or a click on the pill, stops a transcription in flight. A stopped or timed-out recording stays in the Inbox as not sent, with Play, Send again and Discard.
- Date: 2026-12-09
- Source: mcp:8a749d63 2026-12-09T21:13Z, the Chief's brief for this change ("pressing Escape or clicking the spinning pill aborts the hung request cleanly and leaves the recording safely in Inbox")
- Applies to: `TranscriptionNetwork.send`, `TranscriptionsInFlight`, `AppDelegate.pillClicked`, `AppDelegate.handleVoiceFlowEscape`, Android `Net.postJson`, Android `Sending`
- Enforced by: `tests/speech_to_text/main.swift` (a stalled answer times out and the recording stays; stopping aborts every request and keeps the recording), `android/app/src/test/kotlin/com/voiceflow/mobile/SendingTest.kt` (the same on the phone)
- Breaks if violated: a stalled request spins the pill with no way out.
- Note: while a transcription is in flight, a click on the pill stops it instead of opening the panel or a push stack. Escape typed in any app stops it too.
- Open: the brief is the Chief's wording, not Safet's. He has not seen the pill-click rule yet.

## Audio is kept for 30 days after delivery

- Decision: "yes keep em." Both apps keep the audio for 30 days from the recording after its words are delivered, with Send again on every row that has it, so a bad transcription can be redone. Recordings in which no speech was heard are kept as long and can be found. Recordings that were not delivered are still never deleted automatically.
- Why: "One of the most important things that I care about when using the application is not to lose what I've dictated ... it doesn't matter what happens, that we will still have the audio. That we can then at any point send for transcription."
- Date: 2026-12-11
- Source: 2026-12-11, relayed quotes (above). The question was: "Should I keep the audio after the words are delivered, on both apps? Right now it's deleted, so a bad transcription can't be redone. I suggest keeping it for 30 days, with Send again on every row", together with showing the "no speech" recordings.
- Applies to: `PendingAudioStore`, `KeptAudioStore`, `DictationsView`, `KeptAudioRows` in `Settings.swift`, Android `Recordings`, `History`, `HistoryPage`, `VoiceSettings`
- Enforced by: `tests/audio_recorder/main.swift` (audio survives delivery, expiry, upgrade), `tests/workspace_ui/PanelTests.swift` (rows, Send again, delete), `android/app/src/test/kotlin/com/voiceflow/mobile/KeptAudioTest.kt` (the same on the phone)
- Breaks if violated: a wrong transcription cannot be redone, or a kept recording is sent or pasted a second time by itself.
- Open: these choices come from the agent, and Safet has not seen them yet. Recordings without speech are behind a quiet "No words" chip. The choices are "Don't keep", 7, 30 and 90 days, set per device. "Don't keep" also drops recordings without speech. A row from Send again is marked "Sent again", keeps the place (pasted or kept) of the row it came from, and is not copied or pasted. Delete on a row is new: right-click on the Mac, long press on the phone. A recording that two rows share goes with the last of them. A row deleted on the phone stays on a Mac paired over the local network, and the other way round.
