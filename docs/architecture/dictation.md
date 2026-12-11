# Dictation

## From key press to pasted words

1. `HotkeyManager` calls `armCapture` as soon as the Dictate keys are down. The microphone starts there. When the chosen model is sent while you speak (`SpeechModel.streams`) and its key is saved, `startRecorder` also opens a `Transcription` and taps the recorder with `AudioRecorder.tap`, so the audio goes to the provider while you speak. The tap first gets the audio recorded before it was set, so nothing from the key press is lost.
2. After 120 ms the press counts as a dictation and `beginCapture` creates a `CaptureRun`. A press shorter than 0.3 s is a tap and is discarded. The Dictate hold is exactly its keys (`HotkeyManager.cancelsOnOtherKeys`): if another key or an added modifier arrives while they are down, at any time, they were a shortcut, such as Voice Flow's ⌃⇧1 or macOS's ⌃⇧⌘4. `CaptureHoldPolicy.afterOtherKey` decides what happens. A hold under 2 s is discarded with no paste, no Inbox entry and no flash. After 2 s the person was talking, so the recording ends and its words go to the Inbox only, never into the app that took the shortcut. The hold stays spent until its keys are let go, so lifting ⌘ again does not start a new dictation. A discarded press cancels its live transcription.
3. The draw keys join a dictation that has run past the 0.6 s chord window. They never end it. While draw mode has the keyboard, keys are drawing tools, so `cancelsOnOtherKeys` is off and only a key within 0.6 s of the press discards a dictation. When the Dictate keys went down less than 0.6 s before the draw key, they were the start of the draw chord: the dictation is discarded at once, draw mode opens and stays open, and keeping the keys held does not dictate. Inside draw mode, a fresh Dictate hold records and its release delivers the words with the marked-up screenshot. The toolbar's Record button (the Continuous capture keys) records the voice and a frame whenever the screen or the drawing changes; the toolbar itself stays out of those frames.
4. On release, `stopCapture` takes the marks off the screen, closes draw mode and takes the screenshot. `recordingFinished` asks the `Transcription` for the text with `text(of:)` through `TranscriptionsInFlight`. A live session only has to finalize. Without one, the whole recording is sent now.
5. `Paster` pastes the words, then the picture. Pastes keep the order in which the words were spoken, and they wait while draw mode has the keyboard.

`app.log` records `delivered N ms after release` for each dictation, and `live text ready N ms after release` for each live session. Each whole-recording request logs the provider, the model, the time, the number of characters and the seconds of audio, or the failure. A recording with no sample above the silence threshold logs its length and peak level. It stays in `pending-audio/` and in the Inbox with Send again, with the message "The microphone sent only silence". A continuous capture keeps its frames and delivers as before. A peak of 0 means the microphone sent only zeros, which is what macOS sends when the app may not use the microphone. A running app whose executable `install.sh` replaced may get only zeros, so each capture in such an app logs that it needs a relaunch and flashes "Voice Flow was updated: quit and reopen it", and a silent recording in it is kept with that message. The log does not contain the dictated words.

## Providers

**Settings > Dictation > Transcription** chooses the provider and its model (`UserSettings.dictationProvider`, `UserSettings.dictationModels`). `TranscriptionRequest.current` reads the choice, the key, the languages and the special words when the recording starts. `DictationProvider.transcriber` maps each provider to its `Transcriber`.

| Provider | Model | While you speak | Whole recording | Key (Keychain account) |
| --- | --- | --- | --- | --- |
| Soniox | `stt-rt-v6` | `SonioxLiveTranscription`, the real-time WebSocket | Async REST API with `stt-async-v6` | `soniox_api_key` |
| OpenAI | `gpt-transcribe`, `gpt-4o-mini-transcribe` | No | `OpenAITranscriber`, pieces of at most four minutes | `openai_api_key` |
| OpenRouter (default) | Any model OpenRouter serves on `/api/v1/audio/transcriptions`; `openai/gpt-transcribe` is the default | `PieceByPieceTranscription`, one request per piece cut at a pause | `OpenRouterTranscriber`, the same pieces, four at a time | `agent_api_key`, the Assistant's OpenRouter key |
| On this Mac | On-device | No | The Python backend | None |

OpenRouter has no live audio API: no realtime WebSocket, and `/audio/transcriptions` answers with JSON only, never streamed text (checked on 2026-12-09 against its API reference, its OpenAPI spec and 404s from the realtime paths). So Voice Flow sends the recording in pieces while you speak. `SpeechPieces` cuts a piece at the first pause after 10 s: three 100 ms blocks in a row at or below the quiet level, which is a quarter of the mean loudness so far and at least 16. The cut lands in the middle of the pause, so no word is split or sent twice. A piece with no pause by 25 s is cut at its quietest 300 ms. Each piece goes to OpenRouter as its own inline WAV the moment it is cut, and on release only the rest of the recording is sent. The texts are joined in speech order. A piece that failed while you were still speaking is sent once more on release. The whole-recording path (Send again, launch recovery) cuts the same pieces and sends four at a time. OpenAI uses the same `SpeechPieces` with pieces of 210 to 240 s.

The phone does the same with OpenRouter, from the bubble and from the Record page. `Recorder` writes each 40 ms of sound to the file and hands a copy to `SpokenPieces`, which cuts and sends on its own threads, so a stalled network never holds the microphone. It keeps only the sound since the last cut. On stop the queue item is written first, and then `Transcriber` sends the rest of the file. The answers stay in memory until the words are delivered, so **Send again** or the return of the network sends only the pieces that have no text. If the app died, or the provider, model or key changed, the whole file is cut and sent as before.

The live Soniox session sends the key as `Authorization: Bearer`, then a JSON config, then raw 16 kHz PCM frames. On release it sends `{"type":"finalize"}` and keeps the final tokens until the `<fin>` token arrives. It then ends the stream with an empty text frame. The whole-recording path uploads a WAV file, starts an async job, polls it every 100 ms and reads the transcript. It deletes the job and the file afterwards, also when the job fails. Feeding the real-time socket faster than real time does not help, because Soniox processes it at about real-time speed.

**Languages** takes codes such as `en, bg`. Empty means the Mac's languages (`SpokenLanguages.codes(Locale.preferredLanguages)`). Soniox gets them as `language_hints` and OpenAI as `languages[]`. OpenRouter's transcription endpoint takes only `response_format` and `keyterms`, so it detects the language itself and the Languages row is hidden for it.

**OpenRouter models.** `OpenRouterTranscriptionCatalog` lists every model OpenRouter serves on its transcription endpoint. It reads two public lists with no key: `GET /api/v1/audio/transcriptions/models`, which names the models and the parameters each one declares, and `GET /api/v1/models?output_modalities=transcription`, which holds the prices. Only models whose `endpoints` include `/api/v1/audio/transcriptions` count, so chat and speech models never appear. The list is cached in `openrouter-transcription-models.json` and refreshed at most once a day, when Settings opens. Offline with no cache, Settings offers the three built-in models. A price per minute is shown only for a price per second of audio (`completion` 0, `prompt` at most $0.01); a token price shows the built-in price or "price not published". A saved model that is not in the list stays chosen and is sent without special words. Android reads the same lists with the same rules (`OpenRouterTranscriptionCatalog.kt`).

**Special words** and the wake word go to every cloud provider: Soniox `context.terms`, OpenAI `keywords[]` and OpenRouter `keyterms`. An OpenRouter model gets `keyterms` only when its catalog entry declares them. OpenRouter answered HTTP 400 when `openai/gpt-4o-mini-transcribe` got `keyterms`, although its entry declares them, so the built-in list keeps them off for that model. Any other model that answers HTTP 400 naming `keyterms` gets the same audio again without them, and gets none for the rest of the session.

**Drop fillers** (`UserSettings.dictationDropFillers`, on by default) removes standalone filler words from the text of every cloud provider. `FillerWords.removed(from:)` drops um, uh, erm, hmm, ъъ, ъ, ммм and мм in any case, whole words only, and repairs the commas and capital letters around them. "which is, um, actually" becomes "which is actually", and "Um, so we" becomes "So we".

## When transcription fails

`TranscriptionFailure` names the provider in every message, for example "Add your Soniox key in Settings" or "Soniox rejected the API key".

1. A missing key fails before anything is sent.
2. Every request has a hard total deadline: its `URLRequest.timeoutInterval`, which `TranscriptionNetwork.send` also enforces as a limit on the whole exchange, so a server that keeps the connection open with a slow trickle cannot hold it longer. An OpenRouter piece gets 10 s plus a fifth of its length, 15 s for a 25 s piece.
3. If a Soniox live session fails, for example because the socket dropped or Soniox did not finalize within 8 s, the same provider gets one whole-recording try. A refused key and an empty account are not tried again. An OpenRouter session does not resend the whole recording, because it already resent its failed pieces (`LiveTranscription.resendsFailedAudio`).
4. A busy server (HTTP 408, 429 or 5xx) or a request past its deadline gets one more request after 400 ms.
5. Escape, or a click on the pill, stops every transcription in flight (`TranscriptionsInFlight.stopAll`). The requests are cancelled at once and nothing more is sent. The recording gets the message "Sending stopped".
6. Any other failure goes to `handleTranscriptionError`. The recording stays in `pending-audio/` with **Send again** in the Inbox.

With every OpenRouter request stalled, a dictation fails about 30 s after release: one piece deadline, the retry and its deadline. Before, nothing stopped the wait.

The provider is a setting. A failure never moves the recording to another provider. **Send again** and launch recovery (`recoverRecording`) use the whole-recording path of the provider chosen at that moment. An on-device recording cannot be sent again from the Inbox.

## A paste counts once the app reads it

`Paster` sends ⌘V only when the captured app is in front and no Voice Flow window holds the keyboard; otherwise it activates that app first and waits up to 1 s. A key Voice Flow panel would take the keystroke while the app stays in front. `app.log` says which wait failed. `Paster` puts a promise on the clipboard and waits up to 1.5 s for the app to read it. If the app never does, the words stay on the clipboard and go to the Inbox. Terminals cannot take a picture, so they get the path of the screenshot after the words. So do apps that do not read the picture.

## Recordings

`AudioRecorder` writes each recording to `pending-audio/` while it runs. Once its words are saved, or no speech was found, the file moves to `kept-audio/`. Recovery at launch reads only `pending-audio/`, so kept audio is never sent again by itself, also not by an older build.

| Where | Meaning | What happens |
| --- | --- | --- |
| `pending-audio/`, `waiting` | The app quit before the words arrived | Transcribed into the Inbox at the next launch |
| `pending-audio/`, `failed` | The provider or the network refused | Shown in the Inbox with Send again and Delete, never deleted automatically |
| `kept-audio/`, used by a row | The words were delivered | The row offers Play and Send again |
| `kept-audio/`, used by no row | No speech was found, or the row was lost with a broken history file | Listed under the **No words** chip with Play, Send again and Delete |

### Audio after delivery

`KeptAudioStore` deletes kept audio 30 days after it was recorded. Settings > Dictation > **Keep audio** offers 7, 30 and 90 days and "Don't keep", and deletes all of it on request. Both ask first when audio would go now. Neither touches `pending-audio/`. The cleanup runs at launch and every 6 hours.

- **The row holds the link** (`HistoryEntry.audio`). A continued row has several recordings, played and sent in order. A row that came from Send again uses the same recording as the first row, so deleting a row deletes only audio that no other row uses.
- **The row is saved before the audio moves.** If the app dies in between, the next launch finds a waiting recording that a row already uses and only puts it away.
- **Send again** transcribes with the provider chosen now and adds a new row on top, marked "Sent again". The old words stay. Nothing is pasted or copied.
- **History limits.** `dictations.json` keeps the newest 200 rows and every older row whose audio is still there. The Inbox builds 60 rows and adds more while you scroll.
- **Sync.** Audio and the link to it stay on the device that recorded it: neither the phone sync nor the cloud payload has a field for them. A row deleted on the Mac is also deleted in the Atika cloud. When a cloud row is deleted on another device, its audio here goes too. Phone sync over the local network does not carry deletions.
- **An unreadable `dictations.json`** is renamed to `dictations.unreadable-<time>.json`, so the next save does not replace it. Its audio is listed under No words.

### On the phone

`Recorder` writes to `files/queue/rec-<time>.wav` with no buffer in between, so a killed app loses only the sound it had not read yet. The header stays empty until the recording ends. Only a cancel, **Discard** or a take under 0.2 s deletes a file. Everything else that ends a recording queues it: stop, a screen that closes, the bubble turned off, a microphone that stops, or a full disk. A rotation does not end it.

`Recordings.recover` runs before each queue pass. It looks for recordings that are neither in `queue.json` nor held by a `Recorder` of this process (`Recorder.lost`), repairs the header and queues them as `recovered`. That covers an app that died while recording and a `queue.json` that could not be read. Their words go to History as kept, and never into another app or onto the clipboard. If the words cannot be saved in History, the recording stays with "The words could not be saved".

Once the words are saved, `Recordings.settle` moves the file from `files/queue/` to `files/kept/`, with the same rules as on the Mac: 30 days, the same choices in Settings > Voice, Send again as a new row, and **No words** for recordings without speech. The differences:

- The links between rows and recordings are in `kept-audio.json`, not in the rows, because in cloud mode the rows come from the cloud database. The link is written after the row and before the file moves.
- `dictations.json` keeps the newest 500 rows and every older row whose audio is still there.
- The Mac sends its own copy of each row with every sync. `deleted-dictations.json` holds the ids of rows deleted on the phone, so they do not come back.
- A recording's date is the time in its file name.
- The cleanup runs with each queue pass (launch, return to the app, each dictation) and in the 15-minute `SyncJob`.
- `queue.json`, `chat.json` and `kept-audio.json` are also put aside when they cannot be read.

## Why these choices

- **A separate folder for kept audio.** A status in `pending-audio/` would have been enough for this build, but an older build that does not know the status would send every kept recording again after a rollback.
- **OpenRouter pieces while you speak.** On 2026-12-09 a 106.8 s dictation sent as one request took 149 s, while 9.8 s took 1.2 s and 47.3 s took 2.8 s the same day (`app.log`). The long request had stalled, and no timeout ended it. OpenRouter's speech-to-text guide also says upstream providers time out after 60 s per request and that longer audio should be split. Pieces keep each request short, the deadline ends a stalled one, and only the last piece is still in flight on release.
- **Streaming while you speak.** Sending the whole recording after release cost 1 to 2.7 s for every dictation. With Soniox `stt-rt-v6`, audio sent in 100 ms frames and finalized at release, the final English text arrived about 50 ms after release (measured on 2026-12-09).
- **`AVCaptureSession` for the microphone.** `AVAudioEngine` only records from the system's default microphone. When that was a pair of Bluetooth earbuds with a stuck microphone, it froze or crashed the app, and choosing another device left it silent. `app.log` shows 21 recordings without audio from 9 to 16 July 2026, and none after the change.
- **OpenAI pieces of at most four minutes.** OpenAI accepts 25 MB per file and does not document how long a recording or an answer may be. A 30-minute recording was refused on 24 July 2026. `OpenAITranscriber.pieces` cuts at the quietest moment.
- **Fillers removed in the app.** Soniox keeps fillers word for word ("which is, um, actually"). An earlier engine was dropped partly because it kept them.
