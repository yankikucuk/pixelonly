# 0002: How the watched folder decides what is new and what is gone

Date: 2026-10-09
Status: accepted

## Context

The user can pick a folder whose new JPEG, PNG and HEIC images are added to
the list on their own, and whose deleted images leave the list again. The
watcher must not flood the list with images that were already there, must
not take a file that is still being copied, and must not lose files when the
system is busy.

`FolderWatcher` (Sources/PixelOnlyCore/FolderWatcher.swift) builds on FSEvents
with file-level events. FSEvents tells which paths changed, not reliably how:
flags of several changes are merged, a creation can arrive after watching
began even though the file was written before, and a folder moved in is
reported as one folder event with nothing for the files inside it.

## Decision

**New file.** A file counts as new when its inode change time (`st_ctime`) is
later than the moment watching began. Finder keeps the original modification
date when copying, but every written, copied or moved-in file gets a fresh
change time, and a file that was already there does not. Renaming or editing
an image changes it too, so that image is offered again; this is accepted.

**Settled file.** A file is reported only after its size is the same at two
checks one second apart, so half-copied or half-downloaded files wait. A file
that settles empty (a placeholder or a cancelled download) is dropped instead
of being polled forever; writing to it later raises a new event.

**Folder moved in.** Its files keep their old change times, so the folder
vouches for them: if the folder itself is new (change time after start) and
not one of the folders present when watching began, every image below it is
reported. Folders present at start are remembered by device and inode, so
renaming one adds nothing.

**Gone.** Paths with a removed or renamed flag that no longer exist are
reported right away as "may have disappeared"; a folder path stands for
everything below it. Moving to the Trash is a rename, so it is covered.
Receivers check the disk again before acting, because FSEvents may merge a
deletion with a re-creation.

**Lost events.** When FSEvents reports that it dropped events
(`MustScanSubDirs`, `UserDropped`, `KernelDropped`), the named folder is
rescanned with the same change-time rule and also reported as "may have
disappeared".

**Exclusions.** Hidden files and folders, package contents and the output
folder are ignored, so the app never queues its own `IMG_` files. The queue
warns when the watched folder is the output folder or inside it.

**Paths.** All paths are compared in canonical form (`URL.canonicalFileURL`,
real path via `realpath`), because FSEvents reports `/private/var/…` while
Foundation's `standardizedFileURL` drops `/private` only for paths that exist.

## Known limits

- FSEvents does not see changes made by other computers on network volumes,
  so a watched folder on a server only reacts to changes made from this Mac.
- When watching starts, every folder below the watched one is listed once to
  remember it. Watching a very large tree (a whole home folder) makes that
  first pass slow; a dedicated inbox folder is the intended use.

## Consequences

- Behaviour is covered by tests that run against the real file system
  (Tests/PixelOnlyCoreTests/FolderWatcherTests.swift, and an end-to-end test
  in Tests/PixelOnlyUITests/ScrubQueueTests.swift). They wait for FSEvents,
  so they take a few seconds each.
- Rows the user added are never removed automatically; neither are rows
  already saved. See `ScrubQueue.removeVanishedImages(under:)`.
