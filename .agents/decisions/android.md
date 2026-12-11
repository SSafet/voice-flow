# Android companion

The Mac entries in `mac-frontend.md` and `dictation.md` are the source for anything the phone also has. This file holds only what is different on the phone.

## The phone follows the Mac app

- Decision: "update the phone app, there a lots of changes that didn't make it there". What the Mac app gets in dictation, the pill, read aloud, the Inbox and Settings also comes to the Android app where it makes sense on a phone. The phone keeps its own layout (the Record, History and Chat tabs).
- Date: 2026-12-11
- Source: 2026-12-11, relayed quote ("aaand update the phone app, there a lots of changes that didn't make it there")
- Applies to: `android/`, and any change to the Mac's pill, reader, Settings, Inbox or dictation
- Enforced by: unenforced
- Partly checked by: `android/app/src/test/kotlin/com/voiceflow/mobile/ReadAloudTest.kt` (reader and sentence order), `android/app/src/test/kotlin/com/voiceflow/mobile/SurfaceTest.kt` (wave motion, chips, lists), `android/app/src/test/kotlin/com/voiceflow/mobile/SendingTest.kt` (stopping a transcription)
- Breaks if violated: the phone looks and behaves like an older Voice Flow.
- Open: these phone-only choices come from the agent that did the port, and Safet has not seen them yet. The active pill is 64x24 dp in a 76x48 dp touch area, a little larger than the Mac's 60x21. A second press of the side key while transcribing does nothing; only a tap on the pill stops it. A setting chosen on the phone stays until that setting changes on the Mac. When the Mac uses Soniox or an on-device model, the phone keeps its own provider and says so in Settings.
- Note: the "where it makes sense" limit is the relaying thread's wording.

## No agents on the phone

- Decision: The phone has dictation, read aloud and a plain chat. Agents, screen tools, session pushes and FLORA conversation management stay off it until Safet raises them again.
- Why: he expected the scope to grow ("I know what'll surface").
- Date: 2026-07-22
- Source: the project memory `mobile-agent-shelved` (2026-07-22, ticket #30)
- Applies to: `android/`, proposals for the phone app
- Enforced by: unenforced
- Breaks if violated: a parity update brings agent features to the phone, or the parked work is proposed again.
