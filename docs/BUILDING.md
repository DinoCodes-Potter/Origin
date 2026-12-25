# Building

## Command line

Needs only Apple’s Command Line Tools (`xcode-select --install`).

```bash
./build.sh            # makes build/Origin.app
./build.sh run        # builds, then launches
./build.sh install    # builds, copies to /Applications, launches
```

Set your own bundle identifier with `BUNDLE_ID=com.you.Origin ./build.sh`.

The app is signed ad hoc, which is fine on the Mac that built it. On another Mac, right-click and choose **Open** the first time.

## Xcode

1. Open `Origin.xcodeproj` (Xcode 15 or later).
2. In **Signing & Capabilities**, choose your team and change the bundle identifier from `com.example.Origin`.
3. Run with ⌘R. The icon appears in the menu bar.

Liquid Glass effects on macOS 26 need Xcode 26 (Swift 6.2) to build.

## Distribution

Origin is not sandboxed, because it needs to see your files. Distribute it outside the Mac App Store, signed with a Developer ID and notarized.
