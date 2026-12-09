# Credential requests

Agents add a block here when a credential they need is missing. Safet adds the item in the Bitwarden app under the `Agents` folder, then changes its status to `added`. The agent retries with `cred check`.

## Voice Flow OpenRouter

- Item: `Voice Flow OpenRouter` in the Bitwarden folder `Agents`
- Fields: `OPENROUTER_API_KEY`
- Purpose: Measure live OpenRouter speech-to-text latency and English/Bulgarian accuracy for openai/gpt-transcribe vs other audio models on short and long dictations
- Test account: no
- Requested by: Claude Code
- Date: 2026-12-09
- Status: open

