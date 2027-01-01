# IOS-0001: Clean Duplicates and similar photos

## Status

**Proposed**, 2026-12-16; revised 2026-12-17 after measurements on real photos. Implemented in the same
change; merging it accepts it.

iOS decisions are numbered `IOS-0001` and up, so they never collide with the Android app's ADR numbers.

## Context

Android has Clean Duplicates: identical copies (CAP-089), similar photos (CAP-090), and favorites and
collections that follow the copy that stays (CAP-091). iOS needs the same, with these differences:

- **Identical files are the smaller part of the problem.** Most copies come from messengers and cloud
  services, which make them smaller or compress them again. That is what people ask duplicate cleaners
  for, along with a sensible choice of the copy that stays
  ([example](https://github.com/ente/ente/discussions/764)).
- **PhotoKit has no file size to ask for.** The public property starts with iOS 27, and Gallery
  supports iOS 18. Android skips most files by comparing sizes first. iOS needs another way.
- **Android's similar-photo hash doesn't separate pages of text.** It is a 64-bit dHash (9 x 8 cells,
  each compared with its neighbour) that accepts up to 6 differing bits. In the tests below it called
  69 % of all pairs of different document pages similar. People photograph documents, receipts and
  whiteboards, so that would offer to delete pages that exist only once.
- **Android chains neighbours.** If A looks like B and B looks like C, all three share a group, even
  when A and C look nothing alike.

## Decision

There are two scans. **Duplicates** finds one picture that was saved more than once, and suggests what to
delete. **Similar Photos** finds different pictures that look alike, and suggests nothing.

### Duplicates

Each step only looks at what the one before it left over:

1. **A look at every item.** The look is a 16 x 16 grid in which every cell is clearly brighter than its
   surroundings (up to 7 x 7 cells), clearly darker, or neither. "Clearly" means by more than half the
   picture's own spread, and by more than one brightness level. Likely copies agree by at least 90 %,
   their average colors differ by at most 8 of 255, and their shapes by at most 3 %.
2. **The files**, when likely copies have the same pixel size and the same first 64 KB. Two items are
   identical when SHA-256 gives the same result for every file PhotoKit lists: the original, a Live
   Photo's motion, a RAW version, the edited versions and the edits themselves. An edited photo is
   therefore never identical to its original. No kind of file is skipped: a skipped one could make two
   different items look identical.
3. **A closer look** at the other likely copies, with 128 x 128 brightness values and 16 x 16 colors.
   In copies no brightness value differs by more than 12 of 255 and no color by more than 8. In another
   shot of the same scene something has moved, and some values differ by far more. Gallery works these
   values out itself from a version of up to 1024 pixels, and doesn't leave that to iOS: a crude way to
   make a picture smaller moves its edges, differently at every size.

Two kinds of items need extra care:

- **Plain pictures**, such as a photo of the night sky, show too little to compare. Only their files
  count. The same goes for items without a preview.
- **Videos:** only the first frame is compared, and a camera on a wall makes many videos that start and
  last the same. So a video in another file counts only if it also has another pixel size and the same
  length within a quarter of a second.

In a group, every member is a copy of every other one. So the rest are copies of whichever one stays.

### Which copy stays

The scan suggests one, and one tap picks another. It goes by these points, in this order:

1. the most pixels
2. a Live Photo or an animated picture before a still
3. one that knows where it was taken
4. the oldest, by the minute. A copy saved from a message usually has the date it was saved.
5. a favorite, then one in an album or collection
6. the larger file, which is usually the less compressed

Favorites and albums come late, because the copy that stays takes them over.

### What starts selected

**Identical copies and smaller still photos**, when the one that stays has all that Gallery can see in
them. These never start selected:

- a copy that is **older** than the one that stays, by more than a minute. It has the date the picture
  was taken, or is even the original that a larger one was made from.
- a copy that knows **where it was taken**, when the one that stays doesn't
- a smaller **video, Live Photo or animated picture**, because only a still of it was compared
- a smaller photo with **edits, a RAW file or the depth of a Portrait photo**. More pixels don't make up for
  those.
- a copy the owner **chose to keep** before, with Keep All. When another copy joins that group, only the new
  one can start selected.
- another file with as many pixels, or of unknown size. Gallery can't tell which of the two is better, so it
  says "Looks the same" and leaves it to the owner.

Picking another copy to stay applies the same rules again, so a better copy doesn't stay selected.

### Similar photos

Two looks are similar when their shapes differ by at most 3 %, their average colors by at most 48 of 255,
and their grids agree by at least

- **90 %** at any time. That finds one picture edited in two ways. Below it, almost everything in the
  measurements was wrong: two photos of a horizon agree quite well.
- **55 %** when the two were taken within five minutes of each other, also with one grid moved by a cell.
  That finds several tries at one shot. Screenshots always need 90 %, because two of the same app differ
  only in their words.

Every photo in a group is similar to the one the scan suggests keeping. Nothing is chained. That one is a
favorite, or else has the most pixels: these are different photos, so the owner's earlier choice counts more
than quality. No photo starts selected, and picking another one never selects one.

### Review and deletion

- **Nothing goes without the owner.** Copies can be compared full screen, and iOS asks once for everything
  selected.
- **The copy that stays takes over** the others' places: Gallery's favorites and collections, and in Photos
  the owner's albums and the heart. Photos gets all of it in one change with the deletion, so cancelling
  leaves everything as it was. Shared albums are left out, because adding a photo there would show it to
  other people. With limited access iOS doesn't show Gallery any albums, and the screen says so.
- **The tap on Delete settles what goes.** Until iOS has reported back, nothing in the review can be changed,
  so the screen always shows what iOS asks about.
- **The library is read again right before deleting.** A group in which the kept copy is gone, or the
  kept or a selected copy changed after the scan, is left alone, and Gallery says so. Going through many
  albums takes time, so iOS is only asked once another look at the library changes nothing.
- **When the kept copy is gone, nothing in its group stays selected.** The others were selected because
  that copy would stay.
- **Keep All** takes a group out of the review and remembers it, so later scans leave it out until another
  copy joins. It can be undone, and one button brings all of these groups back.
- **Left out of every scan:** items hidden in Gallery, bursts (deleting a burst's cover would affect
  all of its shots), shared albums, and items iOS won't let Gallery delete. Shots the owner picked from a
  burst are photos of their own in Photos, so they count.

## Measurements

Made on a desktop computer with the Swift code in `Core/`. The small versions that iOS would make were
imitated, so results on an iPhone can differ a little. No personal photos were used. Three public
collections stood in for them: INRIA Copydays (157 photos), INRIA Holidays (1,491) and MIRFLICKR
(25,000).

**Is it recognized as the same picture?** (Copydays)

| copy | recognized |
|---|---|
| 4096, 1600, 1280 or 1080 pixels long, as messengers send them | 98.7 % |
| sent on, so compressed twice | 98.7 % |
| same size, compressed harder | 98.7 % |
| 640 pixels long | 98.1 % |
| colors slightly off | 98.7 % |
| sharpened | 86.0 % |
| 320 pixels long | 79.6 % |
| **not a copy** | |
| the next shot, moved by 0.2 % of the width or more | 0 % |
| the next shot, moved by 0.1 % | 7.0 % |
| the next shot, turned by 0.3 degrees | 0.6 % |
| from a tripod, 4 / 8 / 15 % of the picture changed | 1.3 / 1.3 / 1.9 % |
| from a tripod, nothing changed | 98.7 % |
| a black-and-white version | 0 % |

- The missing 1.3 % are two photos that are too plain to tell.
- Two shots from a tripod in which nothing moved can't be told from a copy. Usually they have as many pixels,
  and then neither starts selected. If the camera changed its resolution in between, the smaller one does.
- In the 26,491 photos of the other two collections, the scan calls four pairs the same picture. All four
  are.
- **Originals that are only in iCloud:** iOS keeps a version of about 342 x 256 pixels and hands it out
  only when asked for a small one ([report](https://github.com/mluisbrown/PhotoKitBug), 2016). Compared
  with that, 98.7 % of the 1600-pixel copies and 98.1 % of the 640-pixel copies are recognized.
- **How iOS makes the small versions** isn't documented. Eight ways were tried, from good to crude, for the
  photo and for its copy, in all 64 combinations. On average 96.3 % of the 640-pixel copies are recognized,
  and 79.0 % in the worst combination. If iOS also made the last step, from 1024 pixels to the values that
  are compared, the average would be 95.0 % with a good method, 7.0 % with a simple one and 0.2 % with the
  crudest.

**Are similar photos really similar?**

| | 67 % at any time, as first planned | this rule |
|---|---|---|
| Holidays | 116 pairs, 42 of them from different scenes | 143 pairs taken within five minutes, 2 of them wrong |
| MIRFLICKR | 174 pairs, nearly all wrong | 7 pairs, each one picture edited in two ways |

In Holidays that makes 102 groups with 222 photos, at most 5 in one. Every group shows repeated tries at
one view.

**Are different pages and chats kept apart?** (generated, 44,850 pairs each; pairs called similar)

| | Android's rule | this rule | this rule, within five minutes |
|---|---|---|---|
| scanned pages of text | 68.7 % | 0.00 % | 0.75 % |
| photographed pages of text | 22.1 % | 0.00 % | 0.05 % |
| chat screenshots, light and dark | 0.1 % / 0.0 % | 0.00 % | 0.00 % |

**Speed:** comparing 25,000 photos with each other takes 1.5 seconds for similar photos and 0.2 seconds
for duplicates. Making their looks takes far longer: about a minute for 10,000 items in CI's simulator.
Thousands of shots of one view, as for a time lapse, all need to be compared closely. On a busy computer that
took 1 to 7 seconds for 5,000 of them and 7 to 82 seconds for 10,000. Of more than 10,000, only identical files
are found.

**Not measured:** anything on an iPhone with a real library. The limits are constants in
`PictureLook.swift` and `PictureDetail.swift`. Raise `ScanCache.formatVersion` only when the look itself is
computed differently.

## Consequences

- The first scan makes a look of every item. Later scans only do that for new and changed items. The closer
  look is made anew each time, because it would take 17 KB for each item to keep it.
- At the end, Gallery reads the found copies in full to show their sizes.
- A scan needs Gallery in front. iOS suspends it in the background, and no background mode was added.
  About once a minute the scan saves what it has read, so little is lost if iOS ends Gallery.
- **Space is freed later.** Deleted items stay in Recently Deleted in Photos for up to 30 days. The screen
  says so, and it is also the way back after a mistake.
- **Captions and keywords** that the owner added in Photos go with a deleted copy. Apps can only read them
  from iOS 27 on, and the project doesn't build with that SDK yet.
- **iCloud Shared Library:** deleting a shared item removes it for the other people too. PhotoKit
  doesn't say which items are shared, so the review can't warn about it.
- **Some RAW photos can't be deleted.** With some 48-megapixel ProRAW photos iOS neither asks the owner nor
  reports back, and then ignores every later change until Gallery is opened anew. Apple knows about it
  ([FB18720533](https://developer.apple.com/forums/thread/806349)). When iOS takes longer than 15 seconds, the
  screen says what to do.
- **Once iOS has asked, Gallery can't take the question back.** If another device deletes the copy that was to
  stay while the question is open, a yes deletes the rest too. Recently Deleted still has them.
- **If Gallery is closed after a yes and before iOS has reported back**, the copies that stay don't take over
  the places in Gallery's own favorites and collections. The albums and hearts in Photos are safe, because
  they are part of the same change.
- The two apps can disagree about which photos are copies or similar. Android could adopt this rule; that
  is a decision for its own repository.
- **The look is not the portable hash.** The shared organization backup proposed in the dossier
  (`10-architecture-inputs.md`) wants one 64-bit hash that both apps compute the same way. It is still
  to be specified, and this look is never exported.

## Privacy Impact

- **No new permission, network use, entitlement or dependency.** CryptoKit is part of iOS.
- **Nothing is downloaded.** An original that is only in iCloud can't be read in full, so it never counts as
  identical. The scan compares the small version on the phone instead, and says how many items it couldn't
  check at all.
- **Read, but not stored:** whether an item has a location and whether it is in one of the owner's albums, and
  for likely copies whether they have edits, depth or a RAW file. The scan only notes yes or no.
- **Stored for the next scan:** for each checked item its identifier, the time it last changed, SHA-256
  hashes, its size and its look (the two grids, average color, shape, and whether it is a screenshot). No
  names, places, albums or pictures. The file is in the caches folder with complete file protection, isn't
  part of backups, and iOS may delete it at any time.
- **Stored for good:** the identifiers of groups the owner chose to keep. Like favorites they are in
  Gallery's container with complete file protection, and part of this iPhone's backups.
- **Forgotten:** items that were deleted, hidden or are no longer visible leave the scan file at the next
  scan. Settings > Clear Scan Data deletes it at once. "Show Again" forgets the kept groups.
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
- **Only identical files**, as first planned. It misses what people want to get rid of.
- **Selecting copies that only look the same.** It would save taps, but with as many pixels nobody knows
  which file is better, and a second shot from a tripod looks the same too.
- **Suggesting the sharpest of several tries.** A slight blur changes the measured sharpness by a factor of
  1.36. In one of twenty pairs, two good photos of the same view differ by more than 2.

## Amendment of 2026-12-30: small copies, and edited photos in Similar Photos

Measured again with the same public collections (Copydays from its Facebook mirror, MIRFLICKR-25000 from
LIACS) and 30 kinds of copies and edits made of every Copydays photo. The iOS steps were imitated as
before; the brightness squeeze of `PictureDetail` was copied and agrees with the Swift code to one
level of 255.

### Duplicates: copies under 0.3 megapixels are compared in larger cells

A copy with fewer than 300,000 pixels can't fill the closer look's drawing sharply, and iOS blurs its
edges in a way of its own. Such copies are compared in 64 x 64 cells, with the same limit of 12. Another
shot of a scene has as many pixels as the first, so it is still compared in 128 x 128 cells.

| | before | now |
|---|---|---|
| 320-pixel copy recognized | 85.4 % | 98.7 % (the rest are the two plain photos) |
| next shot, moved by 0.2 to 6 %, or turned by 0.5 degrees | 0 % | 0 % |
| different Copydays photos taken for the same | 0 of 12,246 pairs | 0 |

Comparing every copy in larger cells would have found more sharpened copies too (96 % instead of 86 %),
but it called 10 % of next shots moved by 0.2 % copies. Sharpened copies of the same size stay unfound.

### Similar Photos: edited versions

Edits that the 90 % rule missed are now found: a crop, the square middle that social apps keep, a mirrored
selfie, a photo turned in another app, and strong color filters such as sepia. It takes two steps:

1. **Every look is compared in more ways.** Each look keeps views of its middle as if cropped (90, 80 and
   70 % of it, and its largest square), and is compared mirrored and turned a quarter both ways. Grids
   that agree by 65 % make a possible edit. Color is not compared, because a filter changes it. Pairs that
   are similar by the earlier rule anyway are left out.
2. **A closer look decides.** The two closer looks are lined up: the smaller picture is searched for in the
   larger one, at every share of 60 to 100 % of its height and many places, first coarsely and then finer.
   They are an edit when, lined up, their brightness correlates by 0.95 or more and their fine detail (each
   less a blurred copy of itself) by 0.8 or more. Correlation ignores changes of light, contrast and color.
   The detail rule is what keeps the moon apart from the sun, and a horizon from another horizon.

Edits are never selected, like every similar photo, and an edit joins the group of the photo it was made
from whenever it was taken. In the review it is simply another similar photo.

**Is the edit found?** (157 Copydays photos each)

| edit | before | now |
|---|---|---|
| cropped to 95 % / 85 % | 14.6 % / 0 % | 98.7 % / 98.7 % |
| square middle | 0 % | 97.5 % |
| mirrored / turned a quarter | 0 % / 0 % | 98.7 % / 98.7 % |
| sepia / black and white | 21.0 % / 97.5 % | 98.1 % / 100 % |
| warmer, cooler, brighter, darker, more contrast, faded | 99.4 to 100 % | 99.4 to 100 % |
| next shot moved by 3 % (taken at another time) | 1.3 % | 51.0 % |

**Is anything else found?**

- None of the 174 groups in the Copydays library mixes two different photos.
- Among the 25,000 MIRFLICKR photos, 1,838 pairs need a closer look, and two of them are confirmed. Both
  are one photo edited: a hill village toned and cropped, and fireworks given a white border. A
  prototype that left out the detail rule confirmed 65 pairs there, mostly horizons and the moon next to
  the sun.
- Copydays' own strong attacks (print and scan, paint, heavy crops) are still not found, 1.7 %.

**Speed**, on a desktop computer: comparing 25,000 looks in all these ways takes 14 seconds of
processor time, spread over all cores, about 45 nanoseconds a pair. The 1,838 closer looks of the
MIRFLICKR library took 10 seconds on one core, and run on all cores in the app. The scan reads closer looks
only of photos in possible edits, some hundreds of pairs at a time.

### Consequences

- The look is stored with its views, so `ScanCache.formatVersion` is 2. The first scan after the update
  reads every item again.
- Similar Photos now reads closer looks as Duplicates does, of a few photos in a hundred in the
  measurements. Photos that are only in iCloud are compared by the version on the phone.
- Not measured: anything on an iPhone, and how a real library divides between possible and confirmed
  edits.

### Videos: frames from the middle

Until now a video was compared by its first frame and its length only. A video that started like
another, in another size, was taken for its copy, and a copy in the same size, such as one exported
again, could only be found when its files were identical. Videos were left out of Similar Photos.

- **Duplicates:** of the videos in a group of likely copies, up to 100, the frames at a quarter, half
  and three quarters of their length are read from the video on the iPhone, never from iCloud, and
  compared in 64 x 64 cells. Each video's times come from the shortest length among those it may be a
  copy of, so the frames of two copies are read at the same moments. When all three agree, a copy in the
  same size counts too, shown as "Looks the same" and never selected. When frames can't be read, the rule
  stays as it was. A dark or plain frame has to be the same plain frame.
- **Similar Photos:** videos are grouped with videos, first by how they start, as photos are, and then
  again with the frame in their middle required to look similar too.

Measured on 24 videos made with ffmpeg from Copydays photos (a slow pan over one photo, then over
another), not on real videos:

| | before | now |
|---|---|---|
| compressed again in the same size (CRF 32) | 0 of 24 | 24 of 24 |
| 640 pixels wide | 24 of 24 | 24 of 24 |
| 320 pixels wide | 23 of 24 | 22 of 24 |
| another video that starts the same, in another size | 24 of 24 taken for a copy | 0 of 24 |
| another video, other size (552 pairs) | — | 0 |
| Similar: starts the same, another middle | — | 0 of 24 grouped |
| Similar: compressed again | — | 24 of 24 grouped |

Compared in 128 x 128 cells, only 17 of the 24 videos compressed again were found. A single next shot of
a photo passes the larger cells 1 time in 10, but a copy of a video needs its first frame, three frames
and its length to agree.

Not measured: real videos, iCloud videos (they keep the old rule), how long reading frames takes on an
iPhone, HDR and slow-motion videos. The test library gains a copy of its first video compressed again
and a smaller one, so the simulator run reads frames; its fixture videos are smooth gradients, so the run
shows that reading works, not that copies are found.


### Similar Photos: the sharpest try, and why a photo is in a group

Similar Photos suggested keeping a favorite first, then the photo with the most pixels, then by motion,
albums, place and date. Of several tries at one shot, it could suggest a blurred one.

Now the photos in groups are measured for sharpness: the share of fine edges in all edges of a grey
version 512 pixels long (the Laplacian against the gradient). Light, contrast and compression hardly
change it. A photo counts as clearly sharper at 15 % more. The clearly sharpest is marked "Sharpest" and
those clearly less sharp "Less sharp". When the sharpest ties with the suggested photo on being a favorite
and on pixels, and looks like every other photo of the group, it is suggested instead. A group with a
photo that couldn't be measured, such as one only in iCloud, is left as it was. Measurements are cached.

Measured on 157 Copydays photos, each with versions as the phone would see them:

| version | the photo clearly sharper | the version clearly sharper |
|---|---|---|
| slightly blurred (radius 1/1500 of the photo) | 141 | 0 |
| blurred (1/750) | 156 | 0 |
| shaken | 155 | 0 |
| darker, harder or flatter | 0 | up to 2 |
| JPEG quality 30 | 2 | 0 |

Not measured: real tries at one shot, which differ in more than sharpness. A subject that moved can make
one try look sharper or less sharp without being so. Nothing in Similar Photos is selected, so the
suggestion only decides which photo the others are compared with.

The review also names photos that joined as edited versions: "Edited version" (cropped or in other
colors), "Mirrored" or "Turned".

The CI evidence run builds Debug, where finding edited versions among its 10,000 box pictures took longer
than the four minutes its Similar Photos scan was given (510 closer looks). On a desktop the same work takes
0.3 s optimized and 27 s unoptimized on four cores. The scan is now given eight minutes there.

#### Tiny videos (2026-12-31)

The first evidence run with videos (PR #7) grouped a video with its copy compressed again in the same
size, but not with its copy of 160 x 120 pixels. Copies that small, such as the 176 x 144 videos of old
phones and messengers, keep their colors at half that size, and the edges bleed over several cells.

Now a video under 50,000 pixels is compared in rough cells: brightness in 32 x 32 cells within 20, and
colors in 8 x 8 cells within 14, for its first frame and the three from its middle. Photos keep the
earlier cells, because a photo has only one picture to agree, while a video needs its look, its length
and four frames.

| copies of real videos (pans over Copydays photos) | before | now |
|---|---|---|
| 176 pixels wide, 96 kbit/s | 0 of 24 | 24 of 24 |
| 128 pixels wide, 64 kbit/s | 0 of 24 | 21 of 24 |
| other videos at those sizes, without the look and length | | 0 of 552 each |
| tiles with moving boxes, 160 x 120 (as in the evidence run) | 0 of 20 | 17 of 20 |

A shot moved by 1 % passes one frame in rough cells 10 times in 157, so four frames rarely do. A shot
moved by 0.2 % passes, as it does for other copies. Larger videos are compared as before.

#### Near in time stays at 55 % (2026-12-31)

Most of the 755 Similar groups in the evidence run are unrelated box pictures, because the fixture gives
every picture the same date. A closer look was measured for pairs that pass only near in time, on INRIA
Holidays (1,491 photos in scenes of 2 to 10 shots), counting every pair as near in time:

| rule | pairs of one scene | pairs of different scenes |
|---|---|---|
| today: 55 % within 300 s | 166 | 522 |
| 80 %, or the closer look | 75 | 5 |
| 65 %, or the closer look | 107 | 87 |

The pairs it would lose are real retakes: sunsets seconds apart, boats, the same toys. In a library only
shots within 300 s face the rule, and those are mostly of one scene, so it stays as it is.

#### Shortened videos (2027-01-01)

A clip saved again after its end was cut off, as with "Save Video as New Clip", starts like the video but
is shorter, so its middle is somewhere else and Similar Photos never grouped the two. Now, of videos that
start alike, at most 12 of them, each pair more than a quarter of a second apart in length and not yet in
one group is read at a quarter, half and three quarters of the shorter one's length. When all three frames
of both are alike, at 90 % as for pictures taken at other times, they are grouped, and the review calls
the copy "Shorter" or "Longer". One frame in the middle isn't enough: a clip that starts like another and
then shows something else still matches where both are the same.

| pans over Copydays photos (8 s), copies cut to 6 s | before | now |
|---|---|---|
| end cut off | 0 of 24 | 24 of 24 |
| another video with the same first 4 s, then another photo | 0 of 24 | 0 of 24 (the middle alone: 24 of 24) |
| other videos (552 pairs) | 0 | 0 |
| start cut off (1.5 s) | 0 of 24 | 0 of 24 |

A clip with its start cut off starts with another frame and still isn't found; that would need a search
through the frames of every video that might contain it. Extra frames are read only for the pairs above,
and three for each shorter partner. How long that takes on an iPhone is not measured.

Also measured, with no change: pictures too plain to compare (no clear step in the closer look), whose
copies are found only when their files are identical, are 81 of 25,000 MIRFLICKR photos, 12 of 1,491
Holidays photos and 2 of 157 Copydays originals. None of them has a plain look.
