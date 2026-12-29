<div align="center">

<img src="docs/banner.svg" width="90%" alt="Origin. If you can describe it, Origin can find it.">

<br>

![Version](https://img.shields.io/badge/version-2.2.1-7c6cf0)
![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange)
![Privacy](https://img.shields.io/badge/search-on--device-green)
![License](https://img.shields.io/badge/license-MIT-blue)

**File search for macOS that understands names, contents, pictures and where a file came from.**

[Download](../../releases/latest) · [Permissions](#what-origin-asks-for) · [Features](#features) · [Privacy](docs/PRIVACY.md) · [Changelog](CHANGELOG.md)

<br>

<img src="docs/screenshots/search.png" width="100%" alt="Origin's search window: files listed by where they came from, with a preview on the right.">

</div>

> [!IMPORTANT]
> ## ⚠️ Using 2.1.2 or older? Install the latest version by hand, once.
> **Older versions cannot update themselves.** You need 2.2.0 or later to get future updates without reinstalling. [Download it here](../../releases/latest), then drag **Origin** onto Applications and choose **Replace**.

## What Origin asks for

Origin is a file search app, so it needs to see your files. Nothing below uploads them, and you can change any answer in **System Settings > Privacy & Security**.

| Permission | What it is used for | If you say no |
| --- | --- | --- |
| **Desktop, Documents, Downloads** | Listing and reading files to index them, including where each was downloaded from | Files in a refused folder are not found |
| **Removable volumes** (only for drives you add) | Indexing those drives | The drive is not searched |
| **Full Disk Access** (recommended, optional) | Searching folders macOS otherwise protects | Only some files can be found |
| **Accessibility** (optional) | Searching the front app's menus, and reading window titles for **Remember what I was doing** | No menu search, and no window titles |
| **Speech Recognition** (optional) | Transcribing audio and video on your Mac | Spoken words are not searchable through Apple's recognizer |
| **Automation** (optional) | Reading the titles of open browser tabs | Tabs do not appear in search |

Origin uses the network to check GitHub for a new version (you can turn this off), to download the optional models (from Hugging Face) and the program that runs them (from GitHub), and to open a web search when you choose one. Terminal commands, if you enable them, can use the internet like any command you run. More in [Privacy](docs/PRIVACY.md).

The app is not notarized by Apple, so macOS warns you on first launch. If that is not enough for you, [build it from source](docs/BUILDING.md).

## Just describe it

Forgot the file name? Say what you remember.

| You remember | You type |
| --- | --- |
| What a photo shows | `a dog on a beach` |
| What you were working on | `recall the python script where I tested the 33M parameter model` |
| When you captured it | `recall the diagram from my Zoom call` |
| Where it came from | `invoice amazon`, `resume dropbox` |

`recall` starts a description search, and you can change the word in **Settings**. Finding files by what was on screen at the time, such as during a call, needs **Remember what I was doing** turned on.

## How it works

```mermaid
flowchart LR
    A[Your files] --> B[On-device index]
    B --> C[Names and origins]
    B --> D[Text and speech]
    B --> E[Pictures and video frames]
    Q([Your description]) --> C & D & E
    C & D & E --> R([The file, opened at the match])
```

## Features

**Search**
- By file name, source site or sender, using the "where from" note macOS records on downloads
- Inside PDFs (scans included), photos, video frames, speech, documents and code
- By meaning, with tolerance for typos
- Jump straight to the match: the PDF page, the moment in a video, or the line of code

**Quick search bar**
- Apps, files, open browser tabs, app menus and System Settings
- Calculator, saved snippets, web search and optional clipboard history
- Optional terminal commands

**Organize**
- Sidebar grouped by site or sender, with type and date filters
- Folder organizer with preview and undo
- Duplicate and look-alike photo cleaner
- Private Vault (AES-256, Touch ID)
- Remove a file's "where from" note before sharing it

**Create**
- Video filmstrip, transcript and lossless trim
- XML export for Final Cut Pro, DaVinci Resolve and Premiere
- Copy a table out of an image

**Ask your files** (optional)
- A local model answers questions from your indexed text and lists the files it read

## Make it yours

Twelve themes, with your own accent and background colors.

<div align="center"><img src="docs/screenshots/themes.png" width="70%" alt="Appearance settings showing twelve themes."></div>

## Install

**Download:** get the `.dmg` from the [latest release](../../releases/latest), open it and drag **Origin** onto Applications. The download is for Apple silicon. The app is not notarized, so macOS blocks the first launch: open **System Settings > Privacy & Security** and choose **Open Anyway**.

**Or build it yourself:**

```bash
xcode-select --install   # once, if you don't have the tools
./build.sh install       # build, copy to /Applications, launch
```

Then press **⌃⌥O** to open Origin. See [Building](docs/BUILDING.md) for Xcode and other options.

## Models

Two picture-search models ship with the app, so describing a photo works without a download. Optional models are downloaded only when you pick one.

| Used for | Model | By | License | Download |
| --- | --- | --- | --- | --- |
| Picture search | [TinyCLIP ViT-61M/32](https://github.com/wkcn/TinyCLIP) | Microsoft | MIT | Included |
| Meaning search: fastest, English | [all-MiniLM-L6-v2](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2) | Sentence Transformers | Apache 2.0 | 25 MB |
| Meaning search: fast, English | [bge-small-en-v1.5](https://huggingface.co/BAAI/bge-small-en-v1.5) | BAAI | MIT | 37 MB |
| Text, picture and sound search, many languages | [EmbeddingGemma 2](https://huggingface.co/ggml-org/embeddinggemma-2-GGUF) | Google DeepMind | Apache 2.0 | 865 MB |
| Meaning search: most accurate, many languages | [Qwen3-Embedding-0.6B](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B) | Qwen team, Alibaba | Apache 2.0 | 639 MB |
| Ask your files (Apple silicon) | [Qwen3.5-2B](https://huggingface.co/Qwen/Qwen3.5-2B) | Qwen team, Alibaba | Apache 2.0 | 1.4 to 2.1 GB |

Description search uses Apple's on-device model on macOS 26 or later. With a local [Ollama](https://ollama.com) server, it can also use [Qwen2.5 3B](https://huggingface.co/Qwen/Qwen2.5-3B), which has its own [Qwen Research license](https://huggingface.co/Qwen/Qwen2.5-3B/blob/main/LICENSE).

With EmbeddingGemma 2 chosen, it handles meaning search for text, pictures, video frames and sound. Turn off **Use for AI search** to go back to Apple's models and TinyCLIP. Reading text in scans, speech transcription and description search stay with Apple's models.

## Credits

- [llama.cpp](https://github.com/ggml-org/llama.cpp) runs the downloaded models.
- GGUF conversions by [ggml-org](https://huggingface.co/ggml-org), [second-state](https://huggingface.co/second-state), [CompendiumLabs](https://huggingface.co/CompendiumLabs), [bartowski](https://huggingface.co/bartowski) and the Qwen team.
- EmbeddingGemma's image sizing and media sampling are adapted from [DigUp](https://github.com/ARahim3/digup) by Abdur Rahim (MIT).
- The picture tokenizer vocabulary comes from [OpenAI CLIP](https://github.com/openai/CLIP).
- The TinyCLIP weights were trained on [LAION-400M](https://laion.ai/blog/laion-400-open-dataset/).

Full license texts are in [Third-party notices](THIRD_PARTY_NOTICES.md).

## Privacy

Indexing and search happen on your Mac. See [Privacy](docs/PRIVACY.md) for what is stored and when the network is used.

## Limits

- With Apple's models, describe pictures in English. The built-in picture model looks at the centre square and can't count or recognise particular people.
- Pictures inside the Apple Photos library are not indexed.
- With Apple's models and the two English-only models, meaning search does not cross languages. EmbeddingGemma 2 and Qwen3 are multilingual.
- Speech search needs macOS on-device recognition for your language.

## Found a problem?

[Open an issue](../../issues) with your macOS version and what you did. If Origin crashed, attach `~/Library/Application Support/Origin/crash.log` after checking it for anything private.

## Project layout

```
Origin/
  Core/        indexing, search, models, vault
  Views/       SwiftUI interface
  Resources/   app icon, Info.plist, bundled models
build.sh       command-line build
```

## Documentation

- [Building](docs/BUILDING.md)
- [Privacy](docs/PRIVACY.md)
- [Security policy](SECURITY.md)
- [Changelog](CHANGELOG.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)

## License

[MIT](LICENSE) © 2026 Abhinav Sharma. Third-party components keep their own licenses.
