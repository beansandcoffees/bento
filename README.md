# bento

A beautiful, local-first music player for macOS.

## Build & Launch (Milestone M1)

Requires Command Line Tools only (no Xcode needed).

```bash
# Build Universal Binary (arm64 + x86_64), bundle, sign and launch
./Scripts/build.sh

# Build and verify only, without launching
./Scripts/build.sh --no-launch

# Launch an already built app
open build/bento.app
```

Verification commands:

```bash
lipo -info build/bento.app/Contents/MacOS/bento   # → x86_64 arm64
plutil -lint build/bento.app/Contents/Info.plist  # → OK
codesign --verify --strict --verbose=1 build/bento.app
```
