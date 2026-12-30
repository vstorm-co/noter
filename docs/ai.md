# AI

Noter works without any AI. With a language model of your choice it can summarise
[recordings](recording.md#summary-and-next-steps). To ask about your notes, start Claude Code, Codex or another agent in the
[terminal](agents.md).

## Choose who writes

In Settings › AI:

| | OpenAI | Ollama |
|---|---|---|
| Runs | on the servers of OpenAI | on this Mac |
| Needs | your key | the free [Ollama](https://ollama.com) app and a model |
| Sent over the internet | whole transcripts for a summary | nothing |
| Cost | charged to your account | none |

- **OpenAI:** the key is kept only in the keychain of your Mac. Nothing is sent before you turn summaries on.
- **Ollama:** install a model in its app, then choose it in Noter. Noter does not download models itself. Larger models
  write better and need more memory. Models that Ollama runs on its own servers are not offered.
