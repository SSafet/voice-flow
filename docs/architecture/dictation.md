# Dictation

## From key press to pasted words

1. `HotkeyManager` calls `armCapture` as soon as the Dictate keys are down. The microphone starts there. When the chosen model streams and its key is saved, `startRecorder` also opens a `Transcription` and taps the recorder with `AudioRecorder.tap`, so the audio goes to the provider while you speak. The tap first gets the audio recorded before it was set, so nothing from the key press is lost.
2. After 120 ms the press counts as a dictation and `beginCapture` creates a `CaptureRun`. A press shorter than 0.3 s is a tap and is discarded. If another key arrives within 0.6 s, the press was a shortcut and is discarded too. A discarded press cancels its live transcription.
3. The draw keys join a dictation that has run past the 0.6 s chord window. They never end it. When the Dictate keys went down less than 0.6 s before the draw key, they were the start of the draw chord: the dictation is discarded at once, draw mode opens and stays open, and keeping the keys held does not dictate. Inside draw mode, a fresh Dictate hold records and its release delivers the words with the marked-up screenshot. The toolbar's Record button (the Continuous capture keys) records the voice and a frame whenever the screen or the drawing changes; the toolbar itself stays out of those frames.
4. On release, `stopCapture` takes the marks off the screen, closes draw mode and takes the screenshot. `recordingFinished` asks the `Transcription` for the text with `text(of:)`. A live session only has to finalize. Without one, the whole recording is sent now.
5. `Paster` pastes the words, then the picture. Pastes keep the order in which the words were spoken, and they wait while draw mode has the keyboard.

`app.log` records `delivered N ms after release` for each dictation, and `live text ready N ms after release` for each live session. Each whole-recording request logs the provider, the model, the time, the number of characters and the seconds of audio, or the failure. A recording with no sample above the silence threshold logs its length and peak level. It stays in `pending-audio/` and in the Inbox with Send again, with the message "The microphone sent only silence". A continuous capture keeps its frames and delivers as before. A peak of 0 means the microphone sent only zeros, which is what macOS sends when the app may not use the microphone. A running app whose executable `install.sh` replaced may get only zeros, so each capture in such an app logs that it needs a relaunch and flashes "Voice Flow was updated: quit and reopen it", and a silent recording in it is kept with that message. The log does not contain the dictated words.

## Providers

**Settings > Dictation > Transcription** chooses the provider and its model (`UserSettings.dictationProvider`, `UserSettings.dictationModels`). `TranscriptionRequest.current` reads the choice, the key, the languages and the special words when the recording starts. `DictationProvider.transcriber` maps each provider to its `Transcriber`.

| Provider | Model | While you speak | Whole recording | Key (Keychain account) |
| --- | --- | --- | --- | --- |
| Soniox | `stt-rt-v6` | `SonioxLiveTranscription`, the real-time WebSocket | Async REST API with `stt-async-v6` | `soniox_api_key` |
| OpenAI | `gpt-transcribe`, `gpt-4o-mini-transcribe` | No | `OpenAITranscriber`, pieces of at most four minutes | `openai_api_key` |
| OpenRouter (default) | `openai/gpt-transcribe` (default), `openai/gpt-4o-mini-transcribe`, `google/gemini-3.5-transcribe` | No | `OpenRouterTranscriber`, one inline WAV | `agent_api_key`, the Assistant's OpenRouter key |
| On this Mac | On-device | No | The Python backend | None |

The live Soniox session sends the key as `Authorization: Bearer`, then a JSON config, then raw 16 kHz PCM frames. On release it sends `{"type":"finalize"}` and keeps the final tokens until the `<fin>` token arrives. It then ends the stream with an empty text frame. The whole-recording path uploads a WAV file, starts an async job, polls it every 100 ms and reads the transcript. It deletes the job and the file afterwards, also when the job fails. Feeding the real-time socket faster than real time does not help, because Soniox processes it at about real-time speed.

**Languages** takes codes such as `en, bg`. Empty means the Mac's languages (`SpokenLanguages.codes(Locale.preferredLanguages)`). Soniox gets them as `language_hints` and OpenAI as `languages[]`. OpenRouter's transcription endpoint takes only `response_format` and `keyterms`, so it detects the language itself and the Languages row is hidden for it.

**Special words** and the wake word go to every cloud provider: Soniox `context.terms`, OpenAI `keywords[]` and OpenRouter `keyterms`. OpenRouter answers HTTP 400 when `openai/gpt-4o-mini-transcribe` gets `keyterms`, so `SpeechModel.takesSpecialWords` leaves them out for that model, and its Settings row says so.

**Drop fillers** (`UserSettings.dictationDropFillers`, on by default) removes standalone filler words from the text of every cloud provider. `FillerWords.removed(from:)` drops um, uh, erm, hmm, ъъ, ъ, ммм and мм in any case, whole words only, and repairs the commas and capital letters around them. "which is, um, actually" becomes "which is actually", and "Um, so we" becomes "So we".

## When transcription fails

`TranscriptionFailure` names the provider in every message, for example "Add your Soniox key in Settings" or "Soniox rejected the API key".

1. A missing key fails before anything is sent.
2. If a live session fails, for example because the socket dropped or Soniox did not finalize within 8 s, the same provider gets one whole-recording try. A refused key and an empty account are not tried again.
3. A busy server (HTTP 408, 429 or 5xx) gets one more request after 400 ms.
4. Any other failure goes to `handleTranscriptionError`. The recording stays in `pending-audio/` with **Send again** in the Inbox.

The provider is a setting. A failure never moves the recording to another provider. **Send again** and launch recovery (`recoverRecording`) use the whole-recording path of the provider chosen at that moment. An on-device recording cannot be sent again from the Inbox.

## A paste counts once the app reads it

`Paster` puts a promise on the clipboard and waits up to 1.5 s for the app to read it. If the app never does, the words stay on the clipboard and go to the Inbox. Terminals cannot take a picture, so they get the path of the screenshot after the words. So do apps that do not read the picture.

## Recordings

`AudioRecorder` writes each recording to `pending-audio/` while it runs. The file goes away once the words are delivered.

| Status | Meaning | What happens |
| --- | --- | --- |
| `waiting` | The app quit before the words arrived | Transcribed into the Inbox at the next launch |
| `failed` | The provider or the network refused | Shown in the Inbox with Send again and Delete, never deleted automatically |
| `empty` | No speech was found | The newest 50 are kept |

## Why these choices

- **Streaming while you speak.** Sending the whole recording after release cost 1 to 2.7 s for every dictation. With Soniox `stt-rt-v6`, audio sent in 100 ms frames and finalized at release, the final English text arrived about 50 ms after release (measured on 2026-12-09).
- **`AVCaptureSession` for the microphone.** `AVAudioEngine` only records from the system's default microphone. When that was a pair of Bluetooth earbuds with a stuck microphone, it froze or crashed the app, and choosing another device left it silent. `app.log` shows 21 recordings without audio from 9 to 16 July 2026, and none after the change.
- **OpenAI pieces of at most four minutes.** OpenAI accepts 25 MB per file and does not document how long a recording or an answer may be. A 30-minute recording was refused on 24 July 2026. `OpenAITranscriber.pieces` cuts at the quietest moment.
- **Fillers removed in the app.** Soniox keeps fillers word for word ("which is, um, actually"). An earlier engine was dropped partly because it kept them.
