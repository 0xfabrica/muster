# Every brain speaks the chat completions format

Each teammate picks its own brain, so the crew can mix Claude, GPT, Grok, DeepSeek and local models.
Instead of one SDK per vendor we talk to all of them through the OpenAI-compatible chat completions
endpoint, which xAI, OpenAI, DeepSeek, Ollama and Anthropic's compatibility layer all serve. One
streaming parser, one request shape, keys in the Keychain. The cost: vendor-only features (Anthropic's
prompt caching, extended thinking) are out of reach until a provider gets its own adapter behind the
same `ChatProvider` protocol.
