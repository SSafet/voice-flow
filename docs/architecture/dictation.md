# Dictation

## From key press to pasted words

1. `HotkeyManager` calls `armCapture` as soon as the Dictate keys are down. The microphone and the connection to OpenAI start there.
2. After 120 ms the press counts as a dictation and `beginCapture` creates a `CaptureRun`. A press shorter than 0.3 s is a tap and is discarded. If another key arrives within 0.6 s, the press was a shortcut and is discarded too.
3. The draw keys join a dictation that is already running. They never end it.
4. On release, `stopCapture` takes the marks off the screen, closes draw mode and takes the screenshot. `OpenAITranscriber` sends the audio.
5. `Paster` pastes the words, then the picture. Pastes keep the order in which the words were spoken, and they wait while draw mode has the keyboard.

`app.log` records `delivered N ms after release` for each dictation. It does not contain the dictated words.

## A paste counts once the app reads it

`Paster` puts a promise on the clipboard and waits up to 1.5 s for the app to read it. If the app never does, the words stay on the clipboard and go to the Inbox. Terminals cannot take a picture, so they get the path of the screenshot after the words. So do apps that do not read the picture.

## Recordings

`AudioRecorder` writes each recording to `pending-audio/` while it runs. The file goes away once the words are delivered.

| Status | Meaning | What happens |
| --- | --- | --- |
| `waiting` | The app quit before the words arrived | Transcribed into the Inbox at the next launch |
| `failed` | OpenAI or the network refused | Shown in the Inbox with Send again and Delete, never deleted automatically |
| `empty` | No speech was found | The newest 50 are kept |

## Why these choices

- **`AVCaptureSession` for the microphone.** `AVAudioEngine` only records from the system's default microphone. When that was a pair of Bluetooth earbuds with a stuck microphone, it froze or crashed the app, and choosing another device left it silent. `app.log` shows 21 recordings without audio from 9 to 16 July 2026, and none after the change.
- **Pieces of at most four minutes.** OpenAI accepts 25 MB per file and does not document how long a recording or an answer may be. A 30-minute recording was refused on 24 July 2026. `OpenAITranscriber.pieces` cuts at the quietest moment.
