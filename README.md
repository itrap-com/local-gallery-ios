# Local Gallery for iOS

A private companion to Photos for iPhone: a local-first gallery that reads your photo library and
never sends anything anywhere. It is the iOS sibling of the Android Local Gallery app. The two apps
share privacy rules and file formats, not code.

On the home screen the app is called **Local Gallery**. App Store processing rejects the plain name "Gallery" as already taken (ITMS-90129), so the display name matches the App Store record.

## Privacy

Gallery has no networking code of its own, no account, no analytics and no crash-reporting SDK.
It does not upload photos, videos or metadata.

iOS has no network permission an app can give up, so the claim is backed by checks you can
inspect instead:
- **Every CI build** scans the app binary for networking frameworks and calls. The release
  build's scan is attached to each TestFlight upload's workflow run.
- **The privacy manifest** declares no tracking and no collected data.
- **App Privacy Report** (Settings → Privacy & Security) shows every domain an app contacted, so you
  can check Gallery yourself. It should list none.

TestFlight builds share crash reports with the developer through Apple. That is a system feature
outside Gallery's code.

### What Gallery stores

Everything is in Gallery's own container on this iPhone, with complete file protection:
- **Favorites, hidden items, collections, pinned albums, groups of copies you chose to keep, and
  settings.** These are small lists of identifiers and the names you give your collections. They are
  part of this iPhone's iCloud and computer backups. iOS only promises that an identifier stays the
  same on one iPhone: on a new one, favorites and collections may come up short, and hidden items may
  show again.
- **Scan data from Clean Duplicates:** fingerprints, sizes and dates of change, so the next scan is
  quicker. No names, places, albums or pictures. It isn't part of backups, and Settings → Clear Scan
  Data deletes it.

## Status

**Slice 1:** a read-only timeline of the photos and videos iOS lets Gallery see, grouped by month.
It has designed screens for every access state:
- not yet asked
- full access
- limited (selected photos)
- denied
- restricted
- library unavailable
- empty
- items stored only in iCloud

Gallery never downloads iCloud originals.

**Slice 2:** tap any item to open the full-screen viewer:
- swipe sideways between items, pinch or double-tap to zoom, swipe down to close
- the thumbnail shows at once, then full resolution, capped at 4096 px on the long edge
- HDR stills use the display's extended range in the viewer; the grid stays SDR
- Live Photos play in place
- videos play in the system player with its native controls
- a Details sheet shows type, format, dimensions, length and dates. Location stays hidden until
  you tap Show location, and then appears as coordinates only. Nothing is looked up.

**Slice 3:** three tabs: Library, Albums and Search.
- **Library:** filter to photos or videos, choose the order, and show 2–7 columns from the menu or
  by pinching.
- **Albums:** Favorites; the system collections (Recently Added, Videos, Selfies, Live Photos,
  Screenshots, Panoramas, Slo-mo, Time-lapse, Bursts, Portrait, Animated, RAW, Cinematic, Screen
  Recordings); Gallery's own collections; and your own albums. Each shows its newest item as a cover,
  with a count. Collections and your own albums can be pinned to the front. Shared iCloud albums are
  left out.
- **Browse:** On This Day, This Week, This Month, This Year, Last 30 Days, and photos and videos by
  shape or length.
- **Favorites** are stored only in Gallery on this iPhone, never written to Photos and never
  synced.
- **Search** runs on the device. It understands kinds ("videos", "selfies", "favorites"), dates
  ("2024", "october", "oct 2023", "this week"), shapes and lengths ("square", "short clips"), and the
  names of albums and collections.
- **Select mode:** long-press or tap Select, then share, favorite, hide, collect or delete many items
  at once. Select a whole month from its header.
- **Share without location:** removes GPS from photos without re-compressing them, and location
  metadata from videos. Notes that a photo editor or a drone added to a photo are removed as a whole
  if they name a place. The place in an Android motion photo's clip and the country code that Samsung
  phones add go too. If iOS still finds a location in the copy, the item isn't shared. Not covered:
  places in descriptions, in the private notes of a few cameras or in old, unusual formats, and GPS
  tracks inside some drone and action camera videos. "Share original" sends the file unchanged. Shared
  copies get random file names and are deleted after sharing.
- **Delete** always goes through the iOS confirmation.

**Hidden:** hide items from the viewer or in select mode. They disappear from the Library,
albums, favorites and search. The Hidden album (Albums → Utilities) opens with Face ID or the
passcode, stays locked on a phone without a passcode, and locks again whenever Gallery leaves the
screen. A cover hides it in the app switcher.

Hidden is a view filter, not encryption: the items stay in Photos, and other apps with photo
access can still see them. The Vault, when it ships, is the encrypted option.

**Clean Duplicates** (Albums → Utilities) has two scans:
- **Duplicates:** photos and videos saved more than once, including smaller copies from messages. The
  best one stays. Identical copies and smaller still photos start selected, unless they have something it
  lacks, such as an earlier date, a location or edits.
- **Similar Photos:** different photos that look alike, such as several tries at one shot. Nothing is
  selected until you choose.

Compare the copies full screen, pick the one that stays, and confirm once in the iOS dialog. The copy
that stays takes over the others' places: your albums and favorites in Photos, and your collections and
favorites in Gallery. Keep All leaves a group as it is, also in later scans. Deleted items take up space
until they leave Recently Deleted in Photos.

Hidden items and bursts are left out. Nothing is downloaded. Originals that are only in iCloud are
compared by the small version on this iPhone, and Gallery says how many items it couldn't check.
`docs/adr/IOS-0001-clean-duplicates.md` explains how it decides, what it stores and what was measured.

**Collections** group photos and videos inside Gallery without moving them. Photos doesn't see them.

**Slideshow** plays any album, collection, search or selection: 3, 5 or 10 seconds for each photo,
videos to their end, with shuffle and loop.

**Settings** hold the order, the grid, what Gallery opens on and the slideshow's pace. Screenshots can
be left out of the Library.

**Undo:** for a few seconds, Gallery can take back the last time you favorited or hid something, or put it
into or took it out of a collection.

**Editor (slice 5, in progress):**
- **Crop:** Free, Original, Square, 4:3, 3:4, 16:9 or 9:16, plus rotate, flip and straighten.
- **Adjust:** exposure, brightness, contrast, highlights, shadows, saturation, vibrance, warmth,
  tint, sharpness and vignette.
- **Other tools:** eight filters, auto-enhance, undo and redo, and touch-and-hold to compare with
  the original.
- **Save:** writes the edit and its recipe to Photos, so Photos can revert it and Gallery can
  reopen and adjust it.
- **Save as Copy:** creates a new photo with the original's date and location.

Live Photos are saved as copies only, because an in-place still edit would drop their motion.
Nothing is downloaded from iCloud to edit.

## Building

There is no Mac in this project's loop. GitHub Actions builds and tests on hosted macOS runners
(`.github/workflows/ci.yml`). The platform-free `Core` package also runs on Linux:
`swift test --package-path Core`.

- `LocalGallery.xcodeproj` is generated by `scripts/gen_xcodeproj.py`. Never edit it by hand. Swift
  files added under `LocalGallery/` or `LocalGalleryTests/` are picked up automatically.
- Privacy gates run on every push: `scripts/lint_sources.py`, `check_dependencies.py`,
  `check_privacy_manifest.py`, `check_capabilities.py` and `scan_network_symbols.py`.
- TestFlight uploads: see `docs/testflight-setup.md`.
