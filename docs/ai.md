# AI

Noter works without any AI. With models of your choice it can write down and summarise [recordings](recording.md#transcribe). To ask
about your notes, start Claude Code, Codex or another agent in the [terminal](agents.md).

Everything is in Settings › AI: transcription, the language model, summaries, and the commands for agents.

## Choose who writes

| | Ollama, LM Studio | A service with your key | Your own server |
|---|---|---|---|
| Runs | on this Mac | on the servers of the service | where you put it |
| Needs | the free app and a model | a key | an address, and a key if the server asks for one |
| Sent over the internet | nothing | whole transcripts | whole transcripts, to your address |
| Cost | none | charged to your account | none from Noter |

**Services:** OpenAI, Anthropic, Google Gemini, OpenRouter, Mistral, Groq, xAI, DeepSeek, Together AI, Fireworks AI, Cerebras, Moonshot AI,
DeepInfra and Cohere. OpenRouter gives one key for models of many companies.

After you save the key, **Model** shows what your account can use, and Noter suggests one that writes good summaries. Search the list, or
enter a name that is not in it.

Keys are kept only in the keychain of your device. One key serves both transcription and summaries of the same service. Nothing is sent
before you turn summaries on. OpenAI is asked not to keep the answers.

Your own server has to understand the chat interface of OpenAI, as vLLM and llama.cpp do.

## Models on this Mac

Install [Ollama](https://ollama.com) and open it. Noter shows the models you have and a list of good ones, with their size and how well
they follow long conversations. **Best for this Mac** marks the largest one that fits in its memory. **Download** asks Ollama to get it.
Models that Ollama runs on its own servers are not offered.

[LM Studio](https://lmstudio.ai) works too: load a model there and start its local server.

On the iPhone, choose **Own server** to use a computer at home.
