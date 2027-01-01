# Changelog

## 2.2.2 (build 92), not yet released

- Searching stops once you open, show, preview or drag a result, and there is a Stop button. It no longer starts over when files change in the background.
- After "Delete Index and Turn Off", indexing can be turned on again from Settings, the search window or Rebuild Index. Deleting now asks first.
- Pause takes effect quickly, including during speech transcription and long documents.
- The screen says when indexing is off, rather than paused, and what the file counts mean.

## 2.2.1 (build 91), 29 December 2026

- The vault gives files back with their "where from" record, Finder tags and download warning.
- A file that changes while it is being locked is left in place.
- The update window shows readable notes, including those of versions you skipped.
- When your own model server is off, Origin says so, and catches up once it is back.
- With a website selected, one click also finds files that mention it, such as screenshots.

## 2.2.0 (build 90), 28 December 2026

- Use your own models: answers, description search and meaning search can run on a model served by Ollama, LM Studio or another server on your Mac.
- Updates from inside the app: a window says when a new version is out, with Update Now and Later. Nothing installs until you choose it. Settings has Check Now and how often to check (hourly to weekly, or never).
- Versions 2.1.2 and earlier need this one installed by hand.

## 2.1.2 (build 81), 26 December 2026

- Model downloads for AI search now check for free disk space first.

## 2.1.1 (build 80), 26 December 2026

- EmbeddingGemma 2 searches no longer list almost everything: a match now has to stand out.
- Videos are sampled every 3 seconds (repeated shots skipped) and sound in overlapping pieces, so moments are found more reliably. Pictures, frames and recordings are read once more after updating.
- Switching between Apple's models and EmbeddingGemma takes effect straight away, and flipping the switch while media is being read no longer leaves files out.
- Image sizing and media sampling are adapted from [DigUp](https://github.com/ARahim3/digup).

## 2.1.0 (build 79), 26 December 2026

- EmbeddingGemma 2 can now search pictures, video frames and sound, after a 555 MB addition to its download.
- A **Use for AI search** switch goes back to Apple's models and keeps the download.

## 2.0.2 (build 78), 26 December 2026

- Press **/** in the Origin window to jump to the search box.

## 2.0.1 (build 77), 25 December 2026

- Folder and speech permission prompts now appear on the intro's permissions page instead of at launch.
- Indexing starts after the intro is finished.
- The permissions page warns that the first indexing takes a while and can heat up the Mac.

## 2.0.0 (build 76), 25 December 2026

First tagged release.

- Description search, quick search bar, search by contents and meaning, and optional "Ask your files".
- Origin has no trial, paywall or license key.
- The bundle identifier is now `io.github.dinocodes-potter.Origin`.

# Development history

## v71

- Settings > Library: exclude single files as well as folders, and see or reveal the index file.
- Changing or deleting a search model never re-reads files; meaning data is redone from stored text, with progress shown.

## v70

- Settings > Library can search every readable file on the Mac. Devices, duplicate views of the disk, temporary files,
  the Trash, `.git`, `.ssh`, `.gnupg` and keychains are left out. Outside the home folder, files are matched by words
  only (no meaning vectors) and pictures, audio and video by name.

## v69

- Settings > Library can search inside the whole home folder.
- The bottom bar shows the file being read, or the folder being listed.
- Typing a format such as `rtf`, `docx` or `png` limits the results to it.
- Library buttons are on two rows so their labels fit.

## v68: Indexing fixes

- A busy log or dev server no longer postpones indexing. Changes jump ahead of a long first pass.
- Renamed or moved-in folders are read; moved-out folders are removed.
- **Check for New Files** (menu bar and Settings > Library) reads only new or changed files. It also runs after sleep,
  every 10 minutes, and when the window opens if the last check is over 5 minutes old.
- The index format is unchanged.

## Ask your files

- A local model (Qwen3.5 2B) answers questions from the text already in your index and lists the files it read. Choose it on the
  intro screen or in Settings > Answers. Light, Balanced and Precise use about 1.8, 2.2 and 2.8 GB of RAM (estimates) while loaded.
- Nothing is downloaded unless you choose it. llama.cpp (b13559, from GitHub) and the model (from Hugging Face) are checked
  against fixed SHA-256 values. It needs Apple silicon, runs on 127.0.0.1 as a separate process, and quits after 1, 3 or 10 idle minutes.
- Lower memory: caches and built-in models are released after 90 idle seconds.
- Ranking: content matches and picture matches are now ordered by how well they fit, not appended in the order found.
- The index format is unchanged.

## Search inside files

- **Search inside everything:** PDF pages (scans included), photos, video frames, speech, documents and code, in a SQLite index
  at `Application Support/Origin/library.sqlite`. It updates as files change and pauses in Low Power Mode or when the Mac is hot.
- **Meaning and typos:** Apple's built-in sentence models find related wording (marked ≈). Misspelt words are matched to words
  in your files.
- **Open at Match (⌘↩):** the PDF page with words highlighted, the second in a video or recording, or the line of code.
- **Video:** filmstrip, transcript, lossless clip trim, FCPXML for Final Cut and Resolve, XML for Premiere.
- **Tools:** folder organizer with preview and undo, duplicate cleaner (identical and look-alike photos, or share storage on APFS),
  Private Vault (AES-256, Touch ID), gallery view, copy a table out of an image.
- **Settings > Library:** folders and drives, what gets read, index size, rebuild or delete.

### Limits

- Meaning search works within one language (English, and others where macOS has a sentence model). A query in one language
  does not find text written in another.
- Photos and video frames are also matched by a bundled picture model (TinyCLIP, MIT, about 110 MB, see
  `Origin/Resources/Models/LICENSE.txt`). Describe the scene in English. It looks at the centre square of a picture, can't
  count or recognise particular people, and may miss small details. Pictures inside the Apple Photos library are not indexed.
- Speech needs macOS on-device recognition for your language.
- A lossless trim starts on the nearest keyframe.

## Stability, speed and UI

- **Crashes:** "Inside files" no longer memory-maps files (a file that shrank mid-read killed the app with SIGBUS). OCR passes and
  rescans no longer overlap or re-publish unchanged results. Stale searches no longer block new ones.
- **Search speed:** the file-name index is two flat byte buffers searched with `memmem` (fuzzy matching only runs when nothing matches
  literally). Cancellation uses a lock-protected counter instead of `DispatchQueue.main.sync`. The 300k-path set is built once per
  scan, not per keystroke. Spotlight and content search wait 250 ms for typing to pause.
- **Caret:** the smooth caret is now a subview of the field editor, is removed on focus loss, hides macOS 14's separate system caret,
  and handles empty fields. It stays opt-in (Settings > Smooth caret movement).
- **UI:** search box on top of the results, calm window background, source counts in the sidebar, uniform rows, filter chips that
  scroll, a preview pane that never shows another file's preview, Esc clears the search before closing. Picking an accent in the
  welcome no longer restarts it.

## Launch, preview and crash log

- The window now opens on every launch (only a silent start at login, after the welcome, stays in the menu bar). It is opened on the
  next run-loop turn with `orderFrontRegardless`, so it can't end up hidden behind other apps.
- The preview pane shows a still image instead of a live Quick Look view (a likely crash when results change under it).
- Spotlight queries only get letters, digits and `-_@.`, and a trailing dot no longer reaches the contents clause.
- Any crash now writes its reason and stack to `~/Library/Application Support/Origin/crash.log`.

## Intro and customization

- First launch opens a five-page onboarding window: welcome, appearance, settings, permissions and shortcuts. Settings > General > Replay the intro shows both again.
- Settings (the paintbrush in the search bar, or ⌘,) has Appearance, Layout and General tabs, with four one-click looks.
- Floating search bar and sidebar use Liquid Glass on macOS 26 (needs Xcode 26 / Swift 6.2 to build that part), a material before that.
- ⌘1 shows or hides the sidebar, ⌘2 the preview.
- Trashed files leave the list at once, opening more than 10 files asks first, and file extensions are computed once per file.

## macOS 27 design

Edge-to-edge sidebar, one frosted toolbar with glass capsules, content up to the window edges, tighter corners,
sidebar icons that lose their colour in an inactive window, and system prominent buttons. The glass is the system's,
so the Liquid Glass transparency setting applies. It is hand-built in SwiftUI (not `NavigationSplitView`) so it still runs on macOS 13.
