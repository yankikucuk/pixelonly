# PixelOnly

A small native macOS app that makes clean copies of JPEG, PNG and HEIC images:
every byte of metadata is removed, only the picture itself is kept, and the
copies are saved as `IMG_0001`, `IMG_0002`, … in a folder you choose.

Originals are never modified.

## Using it

1. Drop images or whole folders onto the window, or press **Choose Files…**
   (single or multiple selection; folders are searched recursively).
2. Press **Choose…** next to *Save to* and pick the output folder. The folder
   is remembered for next time.
3. Press **Clean & Save**.

Remove an image from the list with its × button, the Delete key or the
context menu.

### Watching a folder

Press **Choose…** next to *Watch* to pick a folder. From then on, every new
JPEG, PNG or HEIC image that appears in it (or in its subfolders) is added to
the list on its own: saved, copied, downloaded or moved in, including whole
folders of images moved in. Images already in the folder when watching starts
are left alone, and renaming a folder that was already there adds nothing.
Renaming or editing a single image does count as new and adds it again.
Nothing is cleaned until you press **Clean & Save**; the Dock icon shows how
many images are waiting.

When an image the watcher added is deleted, moved out of the watched folder
or moved to the Trash (alone or with its folder) before it is cleaned, its
row is removed from the list again. Images you added yourself stay, and so do
rows already saved, since their clean copy still exists. If an image vanishes
while a run is waiting to reach it, its row is removed instead of being shown
as an error. A renamed image therefore swaps its old row for a new one.

A file is picked up once its size has stopped changing for a second, so
images still being copied or downloaded are not taken half-written. Hidden
files and the output folder are ignored, so the app's own `IMG_` files never
come back into the list; for the same reason the watched folder must not be
the output folder or inside it (the window warns if it is). The watched
folder is remembered between launches;
**Stop Watching** turns it off.

Numbering continues after the highest `IMG_<number>` already in the output
folder, and nothing is ever overwritten. Each file is written under a hidden
temporary name first and renamed in one atomic step, so an interrupted run
never leaves a half-written `IMG_` file. Files are processed in Finder name
order. Files that are not JPEG, PNG or HEIC (judged by their bytes, not their
extension) are skipped and counted.

## What is removed and what is kept

The app does not edit metadata out of the original file. It decodes the
picture, redraws its pixels into a brand-new bitmap and encodes that bitmap
into a new file of the same format. See
[docs/decisions/0001-redraw-pixels.md](docs/decisions/0001-redraw-pixels.md).
How the watched folder decides what is new and what is gone is described in
[docs/decisions/0002-folder-watching.md](docs/decisions/0002-folder-watching.md).

Removed, because it never reaches the new bitmap:

- EXIF (camera make and model, serial numbers, lens, capture time, software,
  exposure settings, user comments), GPS, XMP, IPTC, Photoshop blocks, maker
  notes, JFIF headers, embedded thumbnails and previews
- HEIC auxiliary images (depth maps, HDR gain maps, portrait mattes), Live
  Photo and burst identifiers, multi-picture (MPF) secondary images
- PNG text, timestamp, DPI, `eXIf`, `iDOT` and C2PA chunks; JPEG comments
- anything hidden after the end-of-image marker
- custom or device ICC profiles (replaced by a standard one, see below)
- extended file attributes (quarantine, provenance, Finder tags, "where from")

Kept, because it is the picture:

- pixels, upright: the EXIF orientation flag is applied to the pixels, so a
  portrait photo still shows as portrait without the flag
- a standard colour profile: Display P3 for wide-gamut sources, sRGB
  otherwise, gray for grayscale. Without a profile, colours would shift.
- transparency (PNG and HEIC) and 16-bit depth (PNG)

Things to know:

- JPEG and HEIC are re-encoded at quality 0.95. The difference is not visible,
  but the files are not bit-identical to the original pixels.
- PNG is lossless for opaque pixels. Semi-transparent pixels can shift by a
  rounding step, because Core Graphics draws with premultiplied alpha; fully
  transparent pixels lose their (invisible) colour values.
- HDR gain maps are removed, so HDR photos become standard dynamic range.
- File creation and modification dates are the time of cleaning.

## Project layout

```
Package.swift                 Swift package: three targets, two test targets
Sources/PixelOnlyCore/        Image handling and file system, no UI
  Scrubber.swift              Entry point: clean one image, save it
  PixelRenderer.swift         Decode, apply orientation, redraw pixels
  ImageEncoder.swift          Encode the new bitmap with ImageIO
  JPEGSanitizer.swift         Allowlist filter for JPEG segments
  PNGSanitizer.swift          Allowlist filter for PNG chunks
  ImageFormat.swift           Detect JPEG / PNG / HEIC from bytes
  SequentialNamer.swift       IMG_0001, IMG_0002, … naming
  OutputWriter.swift          Atomic, never-overwriting file writes
  FileAttributeCleaner.swift  Remove extended attributes
  ImageCollector.swift        Expand dropped folders, filter, de-duplicate, sort
  FolderWatcher.swift         Report images appearing in / disappearing from a folder
  CanonicalPath.swift         One spelling per path for all comparisons
Sources/PixelOnlyUI/          Model and SwiftUI views (a library, so it is testable)
  ScrubQueue.swift            The app state: list, folders, runs, watcher reports
  QueueItem.swift             A list row and the run tally
  FolderPreferences.swift     Remembered folders (UserDefaults, injectable)
  QueueMessages.swift         Status line wording
  Views/                      ContentView, DropZone, QueueList, FolderRow,
                              ActionBar, FolderPanels
Sources/PixelOnly/            The @main entry point only
Tests/PixelOnlyCoreTests/     Image cleaning, sanitizers, naming, watcher
Tests/PixelOnlyUITests/       Queue model behaviour, end to end with the watcher
Resources/Info.plist          App bundle metadata
Resources/AppIcon.icon/       App icon, layered (open in Icon Composer)
scripts/build-app.sh          Builds build/PixelOnly.app (--install copies it)
scripts/check.sh              Lint, strict build and all tests
docs/decisions/               Architecture decision records
```

## Building, running, testing

Requirements: macOS 27, Xcode 27 command line tools (Swift 6.4).

```sh
scripts/check.sh               # lint, build with warnings as errors, all tests
swift test                     # tests only
scripts/build-app.sh           # build build/PixelOnly.app
scripts/build-app.sh --install # build and copy to ~/Applications
open build/PixelOnly.app
```

The app is signed ad hoc, which is enough to run it on the Mac that built it.

The icon is an Icon Composer document: SVG layers in `Assets/` (a mountain of
eight pixels and a one-pixel sun) plus `icon.json` for colours and glass. Edit it
in Xcode's Icon Composer; `build-app.sh` compiles it with `actool` into
`Assets.car` (no `.icns` fallback, as macOS 27 reads the icon from there).

To check a result independently, `exiftool -a -G1 IMG_0001.jpg` should list
only file structure, image size and the colour profile.
