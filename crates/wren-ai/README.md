# wren-ai

AI and voice for the Wren team app. A plain Rust library, async on tokio.

- **Chat** with any OpenAI-compatible server (OpenAI, OpenRouter, Groq, Ollama, LM Studio, vLLM...). You pass the address, the model and, if the server wants one, a key.
- **Team features** on top of chat: catch-up summary, reply suggestions, translate, find tasks, Ask AI over given context, writing help, meeting notes.
- **Voice** with ElevenLabs and your own key: speech to text, text to speech, voice list, live speech over WebSocket.
- **Voice mode**: one spoken question in, a written and spoken answer out.

Nothing is sent anywhere except to the two addresses you configure. Keys never show up in `Debug` output or in errors. `describe_destination` tells you if a chat address is on this computer or network, so the app can say honestly where text goes.

## Use

```rust
use futures::StreamExt;
use wren_ai::{AiClient, AiConfig, ChatMessage};

let ai = AiClient::new(AiConfig {
    base_url: "http://localhost:11434/v1".into(),
    api_key: None, // local servers need no key
    model: "llama3.2".into(),
    temperature: None,
    max_tokens: None,
    extra_headers: vec![],
})?;

let mut stream = ai.chat_stream(vec![ChatMessage::user("Say hello")]);
while let Some(chunk) = stream.next().await {
    let chunk = chunk?;
    print!("{}", chunk.delta);
}
```

```rust
use wren_ai::{voice_turn, VoiceClient, VoiceConfig};

let voice = VoiceClient::new(VoiceConfig {
    api_key: key,
    ..VoiceConfig::default() // default address, voice and models
})?;
let mut turn = voice_turn(&ai, &voice, "question.wav", vec![], vec![]);
// Heard -> AnswerDelta... + Audio (one MP3 per sentence, in order) -> Done
```

Every stream stops its request when you drop it. Errors are one enum, `AiError`: `to_string()` is a sentence for the user, `log_detail()` adds status and body for logs.

Small local models have small context windows, so prompts are kept inside a `ContextBudget` (12,000 characters by default). Raise it with `AiClient::with_budget` for big models.

## Voice defaults

| What | Value |
| --- | --- |
| Address | `https://api.elevenlabs.io` |
| Speech model | `eleven_flash_v2_5` |
| Speech-to-text model | `scribe_v2` (live: `scribe_v2_realtime`) |
| Voice | `JBFqnCBsd6RMkjVDRZzb` ("George") |
| Audio out | MP3, 44.1 kHz, 128 kbps |

Live speech-to-text takes raw 16-bit mono PCM only.

## Test

```sh
cargo test
```

Everything runs against mock servers on this computer. No key is needed.

To also try real services, set these and run `cargo test --test live -- --nocapture --test-threads=1`:

- `WREN_AI_BASE_URL`, `WREN_AI_MODEL`, and `WREN_AI_API_KEY` if the server needs a key
- `ELEVENLABS_API_KEY`

Without them the live tests skip themselves.
