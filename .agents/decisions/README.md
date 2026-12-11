# Decisions

Product and design decisions Safet made or agreed to, one file per area. Read the area file before you edit a feature it covers. When a planned change contradicts an entry, stop and ask Safet instead of editing.

Each entry follows the template in the `decision-ledger` skill. `Enforced by` names a test that fails when the decision breaks, or says `unenforced`. Run `node scripts/check-decision-ledger.mjs` to check the ledger.

| Area | File |
| --- | --- |
| Mac frontend (pill, read-aloud reader, panel) | `mac-frontend.md` |
| Dictation (transcription providers, long recordings) | `dictation.md` |
| Android companion (what it mirrors from the Mac, what stays out) | `android.md` |
