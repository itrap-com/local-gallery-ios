# IOS-0001: Clean Duplicates and similar photos

## Status

**Proposed**, 2026-12-16. Implemented in the same change; merging it accepts it.

iOS decisions are numbered `IOS-0001` and up, so they never collide with the Android app's ADR numbers.

## Context

Android has Clean Duplicates: identical copies (CAP-089), similar photos (CAP-090), and favorites and
collections that follow the copy that stays (CAP-091). iOS needs the same, with three differences:

- **PhotoKit has no file size to ask for.** The public property starts with iOS 27, and Gallery
  supports iOS 18. Android skips most files by comparing sizes first. iOS needs another way.
- **Android's similar-photo hash doesn't separate pages of text.** It is a 64-bit dHash (9 x 8 cells,
  each compared with its neighbour) that accepts up to 6 differing bits. In the tests below it called
  69 % of all pairs of different document pages similar. People photograph documents, receipts and
  whiteboards, so that would offer to delete pages that exist only once.
- **Android chains neighbours.** If A looks like B and B looks like C, all three share a group, even
  when A and C look nothing alike.

## Decision

### Identical copies

A scan reads as little as it can, in three steps. Each step only looks at items that still match
another one:

1. the same kind (photo or video) and pixel size
2. the same first 64 KB of the original (SHA-256)
3. the same content: SHA-256 over every file PhotoKit lists for the item, which can be the original,
   a Live Photo's motion, a RAW version, the edited versions and the edits themselves

An edited photo is therefore never identical to its original. No kind of file is skipped: a skipped one
could make two different items look identical.

### Similar photos

Each photo gets a **look**: a 16 x 16 grid in which every cell is clearly brighter than its
surroundings (up to 7 x 7 cells), clearly darker, or neither. "Clearly" means by more than half the
picture's own spread, and by more than one brightness level. Two looks are similar when:

- their clear cells agree by at least 67 %, with one grid moved by up to one cell
- their average colors differ by at most 32 of 255 in each channel
- their shapes differ by at most 3 %
- and, if either is a screenshot, they agree by at least 85 % without moving

Every photo in a group is similar to the copy the scan suggests keeping. Nothing is chained.

### Review and deletion

- **Nothing goes without the owner.** Identical copies start selected, as on Android. Similar photos
  start unselected. Both can be compared full screen.
- **The suggestion to keep** goes to the copy that carries the most (a favorite, then one in an album
  or collection, then a Live Photo), then the most pixels, then the oldest. One tap picks another.
- **Picking another copy never selects a similar photo.** Identical copies trade places, so the one
  that stayed until then is selected instead. A similar photo is a photo of its own, and only the owner
  selects it.
- **The library is read again right before deleting.** A group in which the kept copy is gone, or the
  kept or a selected copy changed after the scan, is left alone, and Gallery says so.
- **When the kept copy is gone, nothing in its group stays selected.** The others were selected because
  that copy would stay, and similar photos may not look like the one that takes its place.
- **iOS asks once**, for everything selected.
- **The kept copy takes over** the deleted ones' places in Gallery's favorites and collections.
  Gallery doesn't add the kept copy to albums in Photos; the screen says that a deleted copy leaves
  them.
- **Left out of every scan:** items hidden in Gallery, bursts (deleting a burst's cover would affect
  all of its shots), shared albums, and items iOS won't let Gallery delete.

## Measurements

Made on a desktop computer with the Swift code in `Core/` (its Android counterpart was rebuilt in
Python from the Android source). The pictures are system wallpapers and generated pages and chats; no
personal photos were used. Android's column comes from a separate random sample of the same generators.

**Different pictures called similar (lower is better)**

| pictures | Android's rule | this rule |
|---|---|---|
| wallpapers (3,987 pairs) | 0.6 % | 0.25 %: 10 pairs, all one artwork in several sizes |
| pages of text (44,850 pairs) | 68.7 % | 0.02 % |
| pages of text, photographed (44,850 pairs) | 22.1 % | 0.00 % |
| chat screenshots (44,850 pairs each, light and dark) | 0.1 % / 0.0 % | 0.00 % / 0.00 % |

**The same picture, changed (higher is better)**

| change | Android's rule | this rule |
|---|---|---|
| JPEG quality 35, or resized to 25 % | 100 % | 100 % |
| noise | 97.8 % | 100 % |
| 15 % darker | 100 % | 97.8 % |
| turned by 1 degree | 97.8 % | 100 % |
| framed 2 / 4 / 7 % differently | 60 / 24 / 10 % | 98 / 90 / 91 % |
| zoomed by 8 % | 42 % | 77 % |
| subject moved, framing and light changed | not measured | 98.9 % |
| one page photographed twice | 30 % | 74.7 % |
| chat saved again at half size | 96 % | 100 % |

Comparing 50,000 photos with each other took 5 to 20 seconds, depending on how alike they are.

**Not measured:** real camera photos, and speed on an iPhone. The limits may need tuning once the
owner has tried them on a real library. They are four constants in `PictureLook.swift`. Raise
`ScanCache.formatVersion` only when the look itself is computed differently.

## Consequences

- The first scan for identical copies opens most files once, because most photos from one phone have
  the same pixel size. Later scans read only new and changed items.
- After a scan for similar photos, Gallery reads the found copies in full to show their sizes.
- A scan needs Gallery in front. iOS suspends it in the background, and no background mode was added.
  About once a minute the scan saves what it has read, so little is lost if iOS ends Gallery.
- **iCloud Shared Library:** deleting a shared item removes it for the other people too. PhotoKit
  doesn't say which items are shared, so the review can't warn about it.
- The two apps can disagree about which photos are similar. Android could adopt this rule; that is a
  decision for its own repository.
- **The look is not the portable hash.** The shared organization backup proposed in the dossier
  (`10-architecture-inputs.md`) wants one 64-bit hash that both apps compute the same way. It is still
  to be specified, and this look is never exported.

## Privacy Impact

- **No new permission, network use, entitlement or dependency.** CryptoKit is part of iOS.
- **Nothing is downloaded.** An original that is only in iCloud can't be checked for identical copies,
  and the result says how many items that affects. Similar photos work from the small version iOS
  already keeps on the phone.
- **Stored:** for each checked item its identifier, the time it last changed, SHA-256 hashes, its size
  and its look (the two grids, average color, shape, and whether it is a screenshot). No names, places,
  albums or pictures. The file is in the caches folder with complete file protection, isn't part of
  backups, and iOS may delete it at any time.
- **Forgotten:** items that were deleted, hidden or are no longer visible leave the file at the next
  scan. Settings > Clear Scan Data deletes it at once.
- Nothing is logged.

## Alternatives Considered

- **Android's dHash.** Same results on both platforms, but it fails on text, as measured above.
- **Vision feature prints.** Apple's own comparison, and it runs on the device. Its results depend on
  the revision an iOS version offers (two so far), nothing about it can be tested on Linux, and nobody
  could say why two photos matched.
- **The Duplicates album in Photos.** PhotoKit has no way for apps to read it.
- **The size from `PHAssetResource`'s undocumented `fileSize`.** It would save reading, but it is not
  public API.
- **Grouping by chaining neighbours**, as on Android. Rejected for the reason in the context above.
