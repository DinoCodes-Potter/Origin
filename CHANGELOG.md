# Changelog

## v71

- Settings > Library: exclude single files as well as folders, and see or reveal the index file.
- Changing or deleting a search model never re-reads files; meaning data is redone from stored text, with progress shown.
  **Not compiled or run.**

## v70

- Settings > Library can search every readable file on the Mac. Devices, duplicate views of the disk, temporary files,
  the Trash, `.git`, `.ssh`, `.gnupg` and keychains are left out. Outside the home folder, files are matched by words
  only (no meaning vectors) and pictures, audio and video by name. **Not compiled or run.**

## v69

- Settings > Library can search inside the whole home folder.
- The bottom bar shows the file being read, or the folder being listed.
- Typing a format such as `rtf`, `docx` or `png` limits the results to it.
- Library buttons are on two rows so their labels fit. **Not compiled or run.**

## v68: Indexing fixes

- A busy log or dev server no longer postpones indexing. Changes jump ahead of a long first pass.
- Renamed or moved-in folders are read; moved-out folders are removed.
- **Check for New Files** (menu bar and Settings > Library) reads only new or changed files. It also runs after sleep,
  every 10 minutes, and when the window opens if the last check is over 5 minutes old.
- **Not compiled or run** in this round. The index format is unchanged.

## Ask your files

- A local model (Qwen3.5 2B) answers questions from the text already in your index and lists the files it read. Choose it on the
  intro screen or in Settings > Answers. Light, Balanced and Precise use about 1.8, 2.2 and 2.8 GB of RAM (estimates) while loaded.
- Nothing is downloaded unless you choose it. llama.cpp (b13559, from GitHub) and the model (from Hugging Face) are checked
  against fixed SHA-256 values. It needs Apple silicon, runs on 127.0.0.1 as a separate process, and quits after 1, 3 or 10 idle minutes.
- Lower memory: caches and built-in models are released after 90 idle seconds.
- Ranking: content matches and picture matches are now ordered by how well they fit, not appended in the order found.
- **Not compiled or run** in this round. The index format is unchanged.

## 2.0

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

macOS quietly records a "where from" note on everything you download. Origin turns that note into a search box.

- Search "invoice amazon", "tax pdf irs" or "resume dropbox". Words match the file name and its origin.
- A sidebar groups every file by site or sender, with counts.
- Filter by type and date. Drag files straight out of the list.
- Double-click opens the file. Right-click for Show in Finder, Open Source Page, Copy Link.
- **Remove Origin** erases the "where from" note on a file before you send it to someone. The file is unchanged.
- Menu bar app, shortcut **⌃⌥O**. It reads screenshot images on your Mac to find their text, caches that text in Application Support/Origin, and never uses the network.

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
- Still **not compiled** here. Expect to fix a typo or two on first build.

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
