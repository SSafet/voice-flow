# Voice Flow: Android companion

A standalone Kotlin app that brings **dictation**, **read aloud** and a plain
**chat** to the phone, and syncs dictations and chat with the Mac. There is no
Play Store listing: sideload the APK. It uses no external libraries
(`HttpURLConnection` and `org.json` only).

What Safet decided about it: `.agents/decisions/android.md`.

## What it does

### Dictate

- **Record page.** Record, tap to stop, and the words land on the clipboard and
  in History. **Idea** runs the same pipeline and marks the result `kept`, so
  it reaches the Mac's Inbox and `tickets intake-pending`.
- **Providers.** OpenRouter (the default, any model on its transcription
  endpoint) or OpenAI. OpenRouter gets the recording in pieces cut at pauses
  while you are still talking (`SpokenPieces`), so on stop only the last piece is
  left. OpenAI gets the whole recording on stop. Soniox and the Mac's on-device models do not
  exist here. When the Mac uses one of them, the phone keeps its own provider
  and Settings says so in one line. No Soniox key is sent to the phone.
- **Cleanup.** Filler words are dropped on the phone. The AI rewrite is off by
  default and runs through OpenRouter.
- **Stop.** While the words are on their way, a tap on the line under the
  record button, on the chat bar, on the History card or on the bubble stops
  the request at once (`Sending`). The recording stays with **Play**,
  **Send again** and **Discard**.
- **Queue.** A recording stays on disk until its words are in History. Offline
  recordings are sent when the network returns, without the pieces that already
  have their text.
- **Nothing is lost.** Only a cancel, **Discard** or a take under 0.2 s deletes a
  recording that was not delivered. If
  the app dies while recording, the next start of the app or the bubble finds the
  file, sends it and puts the words in History as kept. Rotating the phone does not
  end a recording. If the microphone stops or the phone is full, the recording
  ends with a message and keeps what it has. Details:
  `docs/architecture/dictation.md`.
- **Audio is kept after delivery** for 30 days, so a bad transcription can be redone
  (`Recordings`). Settings > Voice > **Keep audio** changes that, shows the space
  used and deletes it all. Audio never leaves the phone except for transcription.
- **Voice in Chat.** The words land in the message field and are also saved in
  History, so an unsent message does not lose them.
- **Quick Settings tile** and **share target** (text or an image into the chat).

### Floating bubble

The Mac's pill over any app. A side-key long press goes through the `.Dictate`
alias and `DictateTrampoline` (an activity with no UI) to `BubbleService`, a
microphone foreground service that needs the "Display over other apps" grant.

- It is on screen only while a recording or its transcription is in flight.
- `PillView` draws it: see-through dark glass, no outline, three energy orbs and
  two wave lines (`WaveDotsView`). The lines follow the voice while it records,
  and move on their own while it transcribes. The active pill is 64x24 dp, in a
  76x48 dp touch area.
- A tap or the side key ends the recording. A long press on the pill cancels it.
  A drag moves it, and it snaps to the nearer edge.
- While it transcribes, a tap stops the request. The side key does nothing
  then, because a second press is easy to make by accident.
- `InsertionService` (an accessibility service) types the words into the field
  with the cursor. With no such field, or one that refuses (a password), they go
  to the clipboard.
- The switch on the Record page walks through the grants. `BubbleBootReceiver`
  brings the service back after a reboot.
- Test seam: `am start-foreground-service` with `-e fresh_id <queue-item-id>`
  treats that queued item as just recorded. The service is exported only in the
  `syncQa` build. Run `appops write-settings` before `adb reboot`, or the
  overlay grant is lost.

### Read aloud

The play button on a History row and **Listen** on a chat reply open the reader
at the bottom of the screen (`ReadAloud`, `ReaderView`, `ReaderModel`).

- It shows up to four lines with the spoken sentence bright, and follows the
  voice. A scroll by hand stops that until **Current** is tapped. A tap on a
  sentence skips to it. The strip has pause, `− 1.1x +` and close.
- Speech is Gemini through OpenRouter's `/audio/speech`, raw 24 kHz PCM. Three
  sentences are requested at once and play in order (`ReadAloudPlayer`). The
  sentence rules and the Markdown cleanup are in `SpeechText`.
- Speed is local playback speed. One reading at a time runs in the process, so
  it survives a rotation. A recording stops it.

### History

Chips: **All**, **Kept**, **Failed** (recordings that were not sent, with a
count) and **No words** (recordings in which nothing was heard). A tap on a row
copies its text. A row with a wave still has its recording: the wave opens
**Play recording** and **Send again**. Send again adds a new row on top, marked
"Sent again", and the old words stay. A long press opens all actions, such as
**Continue dictation** and **Delete**. Delete also deletes the recording. With
Atika the row goes on the other devices too; a paired Mac keeps its copy.

### Chat

Plain OpenRouter chat with text, voice or a photo. There are no tools and no
agents.

### Settings

Four tabs: **Voice**, **Chat**, **Sync** and **Keys**. Each change is saved at
once. Long lists (dictation models, chat models, voices) open in a searchable
list with the price per minute where there is one, and another model id can be
pasted into its search field. **Preview** plays the chosen voice.

Keys (OpenAI and OpenRouter) are encrypted with an Android Keystore AES key.
On first launch the app finds the Mac (Bonjour `_voiceflow-sync._tcp` and
candidate probing). Click **Pair Phone** in the Voice Flow menu bar, and the
phone receives the sync token, host list, port, both API keys, vocabulary and
model. An unreachable or unauthenticated address never acknowledges pending
uploads and never clears the saved pairing.

### What the Mac's settings change here

`SyncSettingsApplicator` adopts a Mac setting only when its value differs from
the last one the Mac sent (`mac_seen.<name>`). A choice made on the phone
therefore stays until that setting changes on the Mac. This covers vocabulary,
chat model, cleanup, filler words, dictation provider and model, and the
read-aloud model, voice, speed (`tts_speed`) and style (`tts_instructions`).
An older Mac that does not send a field changes nothing.

## Build

```bash
cd android
# uses the Gradle already cached on this machine (9.3.1); or install Gradle 8.7+
gradle assembleDebug          # → app/build/outputs/apk/debug/app-debug.apk
```

`local.properties` points at the Android SDK (`sdk.dir`). Min SDK 29, target 34.

## Install & first run

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

1. Open the app on the same Wi-Fi as the Mac (or Tailscale).
2. Click **Pair Phone** in the Voice Flow menu bar (2-minute window; tests
   can open it via `POST 127.0.0.1:8792/api/pair-mode`, loopback-only).
3. Done — history syncs, keys adopt, dictate away. The **Quick Settings
   tile** starts recording instantly; those captures go to the inbox
   (tickets intake) *and* the clipboard.

The **Voice Flow** launcher uses the Mac's cream/amber waveform icon (adaptive
layers generated from `assets/icon_master_1024.png`). The invisible **VF
Dictate** (`.Dictate` activity-alias) starts quick capture as the phone's
digital assistant: choose it under Settings → Apps → Choose default apps →
Digital assistant app, then leave the Samsung side-key long press assigned to
Digital assistant. It deliberately does not add a second app-drawer icon.

If Bonjour discovery can't find the Mac (some Wi-Fi networks filter mDNS
multicast), pairing also probes previously saved hosts — over adb you can
seed one: write `sync_hosts` (JSON array of IPs) into the debug app's
`shared_prefs/app.xml` via `run-as com.voiceflow.mobile`, then relaunch.

## Mac side

The Mac runs a token-protected sync server on port 8793 (`swift/Sync.swift`,
started by `AppDelegate`). It binds all interfaces so the Tailscale address
reaches it; every request needs `Authorization: Bearer <sync-token>`. It merges
incoming phone dictations into the live history store, archives assistant chat
to `mobile-chat.json`, and answers with recent dictations plus
the settings listed under "What the Mac's settings change here".

## Prereqs (Safet)

- Tailscale on Mac + phone, same account.
- Mac energy settings: prevent sleep on power / wake for network.
- Phone: allow installs from unknown sources.

## Local sync reliability

For local use, keep both devices on the same Wi-Fi, the Mac awake, and Voice Flow
running. Keep the Mac firewall enabled, disable its **Block all incoming
connections** option, and allow **Voice Flow** in its app list. No router port
forwarding or cloud account is needed.

The phone rediscovers `_voiceflow-sync._tcp` each sync and remembers the address
that worked. When multicast discovery and saved addresses fail, it probes only
port 8793 on at most 254 neighboring Wi-Fi addresses, within the current subnet
and capped to the phone's /24. The fallback is bounded to 10 seconds and retried
at most every five minutes (a network change or explicit tap resets that delay).
Before sending its bearer token/history to any candidate (including
an old cached address), it checks a fresh HMAC challenge against its existing
pairing secret. This prevents an unrelated Mac or reassigned address from
receiving the credentials. Both apps must be updated for this check. The existing
HTTP transport remains intended for a trusted local network; the identity check
is not transport encryption.

Sync runs on app resume, after captures, on connectivity changes, and every
30 seconds while the phone app is open. Saving a new dictation, continuation,
or chat message also schedules a persisted delivery job immediately, independent
of the Activity. Android 12+ uses expedited delivery when quota permits, with
a regular-job fallback. Failed delivery retries with exponential backoff starting
at 30 seconds. A separate persisted 15-minute job catches up with Mac history;
both the Activity and bubble service ensure it is registered. Android can still
defer background work for battery/Doze or quota.

The bubble retries finished transcripts on startup and network return even when
its pending-audio queue is empty, and resets the discovery cooldown on a new
connection. A stopped job cannot finish a replacement run. New changes replace
the delivery job so an edit arriving at the end of an upload is not stranded.
The Record page shows the last successful sync and a tap-to-retry status.
A sleeping/offline Mac means changes wait on the phone until a later retry.
`VoiceFlowSync` logs contain trigger, pending count, outcome and elapsed time;
they contain no transcript, host, token, or API key. The last attempt, trigger,
success, error and pending count are also recorded in the app preferences.

Uploads merge under a shared phone-store lock, acknowledging only the versions
actually sent, so concurrent captures and Continue edits survive. The Mac
serializes sync requests and completes upserts before returning its history.

Targeted checks (no full-release-gate claim):

```bash
gradle -p android testDebugUnitTest assembleDebug
python3 tests/local_sync/test_sync.py
gradle -p android assembleSyncQa
python3 tests/local_sync/test_android_delivery.py --serial emulator-5580 \
  --evidence /tmp/voiceflow-sync-evidence.json
```

`syncQa` installs as **Voice Flow Sync QA**, a separate package, store and
Keystore. Its driver and shell-accessible bubble service exist only in that
build. The device check uses synthetic records and an isolated HTTP fixture;
it never launches the main Activity or forces Android jobs to run. Use an
Android emulator reachable through `10.0.2.2` (the default test host).
