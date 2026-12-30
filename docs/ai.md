# Ask and AI

Noter works without any AI. With a language model of your choice it can answer questions about your notes and summarise
[recordings](recording.md#summary-and-next-steps).

## Ask your notes

Press ⇧⌘K, or write the question in ⌘K and choose **Ask your notes**. Noter finds the parts of notes that fit, and the model
answers from those parts only. Under the answer are the notes it comes from; click one to check it.

When the notes do not say, Noter tells you so. A model can still be wrong, so look at the sources when it matters.

Noter looks for the words of the question and their forms, not for their meaning. If nothing is found, use words that are in
the notes.

## Choose who writes

In Settings › AI:

| | OpenAI | Ollama |
|---|---|---|
| Runs | on the servers of OpenAI | on this Mac |
| Needs | your key | the free [Ollama](https://ollama.com) app and a model |
| Sent over the internet | up to 8 parts of notes for each question, whole transcripts for a summary | nothing |
| Cost | charged to your account | none |

- **OpenAI:** the key is kept only in the keychain of your Mac. Nothing is sent before you ask a question or turn summaries on.
- **Ollama:** install a model in its app, then choose it in Noter. Noter does not download models itself. Larger models
  write better and need more memory. Models that Ollama runs on its own servers are not offered.
