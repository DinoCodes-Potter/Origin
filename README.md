<div align="center">

<img src="docs/icon.png" width="128" alt="Origin app icon">

# Origin

**Find any file on your Mac by its name, by what’s inside it, or by where it came from.**

![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-orange)
![Privacy](https://img.shields.io/badge/search-on--device-green)
![License](https://img.shields.io/badge/license-proprietary-lightgrey)

</div>

macOS quietly records a “where from” note on everything you download. Origin turns that note into a search box, then goes further and searches the contents of your files too.

## Features

**Search**
- By file name, source site or sender: `invoice amazon`, `tax pdf irs`, `resume dropbox`
- Inside PDFs (scans included), photos, video frames, speech, documents and code
- By meaning, with tolerance for typos
- Jump straight to the match: the PDF page, the moment in a video, or the line of code

**Organize**
- Sidebar grouped by site or sender, with type and date filters
- Folder organizer with preview and undo
- Duplicate and look-alike photo cleaner
- Private Vault (AES-256, Touch ID)

**Create**
- Video filmstrip, transcript and lossless trim
- XML export for Final Cut Pro, DaVinci Resolve and Premiere
- Copy a table out of an image

**Ask your files** (optional)
- A local model answers questions from your indexed text and lists the files it read

## Quick start

```bash
xcode-select --install   # once, if you don’t have the tools
./build.sh install       # build, copy to /Applications, launch
```

Then press **⌃⌥O** to open Origin. See [Building](docs/BUILDING.md) for Xcode and other options.

## Search models

Choose the trade-off you want. Models are downloaded only when you pick one.

| Model | Size | Speed and accuracy | Languages |
| --- | --- | --- | --- |
| MiniLM L6 | 25 MB | Fastest, least accurate | English |
| BGE Small | 37 MB | Fast, good | English |
| EmbeddingGemma 2 | 310 MB | Slower, better | Many |
| Qwen3 0.6B | 639 MB | Slowest, most accurate | Many |

## Privacy

Indexing and search happen on your Mac. The network is used to fetch optional models, and for links you choose to open. Details in [Privacy](docs/PRIVACY.md).

## Project layout

```
Origin/
  Core/        indexing, search, models, vault, licensing
  Views/       SwiftUI interface
  Resources/   app icon, Info.plist, bundled models
tools/         license key generation
build.sh       command-line build
```

## Documentation

- [Building](docs/BUILDING.md)
- [Privacy](docs/PRIVACY.md)
- [Licensing and selling](docs/LICENSING.md)
- [Changelog](CHANGELOG.md)
- [Third-party notices](THIRD_PARTY_NOTICES.md)

## License

Copyright © 2026 Abhinav Sharma. All rights reserved. See [LICENSE](LICENSE).
