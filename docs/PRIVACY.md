# Privacy

- Indexing and search run on your Mac. The index is stored in `~/Library/Application Support/Origin/`.
- Optional models come from Hugging Face and the llama.cpp runtime from GitHub. Downloads are checked against pinned SHA-256 values.
- If you turn on **Remember what I was doing**, Origin logs the app and window in front, kept on your Mac for 90 days. You can delete the log in Settings.
- Clipboard history is off unless you turn it on, and is kept in memory only.
- With your permission, the quick search bar reads the titles of open browser tabs.
- Terminal commands, if you enable them, run with your permissions and can use the internet.
- Description search uses Apple's on-device model on macOS 26 or later, or a local Ollama server if one is running.
- Local models run as a separate process bound to `127.0.0.1`.
- Web search actions and purchase links open in your browser only when you choose them.
- Crash details are written locally to `crash.log` and are not sent anywhere.
