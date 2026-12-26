<div align="center">

<img src="docs/banner.svg" width="100%" alt="Origin. If you can describe it, Origin can find it.">

<br>

![Version](https://img.shields.io/badge/version-2.0.2-7c6cf0)
![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange)
![Privacy](https://img.shields.io/badge/search-on--device-green)
![License](https://img.shields.io/badge/license-proprietary-lightgrey)

**File search for macOS that understands names, contents, pictures and where a file came from.**

[Download](../../releases/latest) · [Features](#features) · [Privacy](docs/PRIVACY.md) · [Changelog](CHANGELOG.md)

</div>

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

## Install

**Download:** get the `.dmg` from the [latest release](../../releases/latest), open it and drag **Origin** onto Applications. The download is for Apple silicon. The app is not notarized, so macOS blocks the first launch: open **System Settings > Privacy & Security** and choose **Open Anyway**.

**Or build it yourself:**

```bash
xcode-select --install   # once, if you don't have the tools
./build.sh install       # build, copy to /Applications, launch
```

Then press **⌃⌥O** to open Origin. See [Building](docs/BUILDING.md) for Xcode and other options.

## Models

Two picture-search models ship with the app, so describing a photo works without a download.

Optional meaning-search models are downloaded only when you pick one:

| Model | Size | Speed and accuracy | Languages |
| --- | --- | --- | --- |
| MiniLM L6 | 25 MB | Fastest, least accurate | English |
| BGE Small | 37 MB | Fast, good | English |
| EmbeddingGemma 2 | 310 MB | Slower, better | Many |
| Qwen3 0.6B | 639 MB | Slowest, most accurate | Many |

"Ask your files" uses Qwen3.5 2B and needs Apple silicon.

## Privacy

Indexing and search happen on your Mac. See [Privacy](docs/PRIVACY.md) for what is stored and when the network is used.

## Limits

- Describe pictures in English. The picture model looks at the centre square and can't count or recognise particular people.
- Pictures inside the Apple Photos library are not indexed.
- Meaning search works within one language: a query in one language does not find text written in another.
- Speech search needs macOS on-device recognition for your language.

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
- [Changelog](CHANGELOG.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)

## License

Copyright © 2026 Abhinav Sharma. All rights reserved. See [LICENSE](LICENSE).
