# Providers and keys

Settings › Models. Every profile has one **planner** and may have other models for speech, harder steps, finding targets in pictures, checking results, a fallback and a live session. Changing profile needs no rebuild; it applies from the next session.

Keys go into your login Keychain (service `app.spacewalk.keyholder`, readable while unlocked; see [SIGNING.md](SIGNING.md)). They are never shown again, never logged, and are cut out of error messages.

| Profile | Get a key | Default planner | List price per million tokens, in / out (22 Dec 2026) |
|---|---|---|---|
| OpenAI | platform.openai.com › API keys | `gpt-6-luna` | $0.10 / $0.50 |
| Gemini | aistudio.google.com › Get API key | `gemini-3.5-flash-lite` | $0.30 / $2.50 |
| Anthropic | platform.claude.com › API keys | `claude-haiku-5-5` | $0.10 / $0.50 |
| OpenRouter | openrouter.ai › Keys | `anthropic/claude-haiku-5.5` | reported by OpenRouter with each answer |
| On this Mac | none | Apple's on-device model | free |
| Local server | usually none | you type the model ID | free |

Prices change. Edit them in the profile; the cost shown uses your numbers.

**Not yet run against the real services.** No key was available while building. Every protocol below is tested against a mock server on this Mac, so press **Test connection** before you rely on one. The test sends four small requests and reports, for actions, streaming, pictures and interruption: works, fallback, unavailable or untested.

## OpenAI
- Planner over the Responses API with `store: false`.
- *Speech to text › OpenAI live*: `gpt-live-transcribe` over a WebSocket.
- *Live session*: `gpt-realtime-2.1` keeps one connection open and hears you directly. It is much more expensive ($4 / $24 text, $32 audio in), so it is off by default.

## Gemini
- Avoid `gemini-3.1-flash-lite`: it failed a safety check in Freefall's published planner benchmark.
- *Live session*: type a Gemini Live model ID, for example `gemini-3.8-live`.

## Anthropic
- Haiku runs without thinking first. Harder steps go to `claude-opus-5-6` at low effort. That model needs 30-day data retention on your account.

## OpenRouter and compatible servers
- Any `https` address works. Plain `http` is accepted only for this Mac.
- Ollama: `http://127.0.0.1:11434/v1`. LM Studio: `http://127.0.0.1:1234/v1`. Type the model ID exactly as the server lists it.
- Compatible servers get a shorter prompt, written for small models.

## Local only
A profile marked *Local only* refuses to start if any part of it, including speech, would leave this Mac. It says which part. Nothing is sent first.

## When something fails

| You see | Meaning | What happens |
|---|---|---|
| The key was refused | wrong or expired key | the task stops |
| Rate limit | too many requests | waits as long as asked (15 s at most), tries twice |
| Dropped or timed out | network or provider | looks at the screen again, then asks again; steps already taken are never replayed |
| Switched to your fallback | the planner failed for good | only if you set one, and always announced |
