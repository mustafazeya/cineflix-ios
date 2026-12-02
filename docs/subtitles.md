# Subtitles

CineFlix searches subtitles on the internet through [SubDL](https://subdl.com), so your own player page needs no subtitle code.

## Setup

1. Get a free API key at [subdl.com/panel/api](https://subdl.com/panel/api).
2. Put it in `Config/Secrets.xcconfig` as `SUBDL_KEY`, or enter it under **My Stuff > Settings > Subtitles**.
3. Set the languages to look for, for example `EN` or `EN,SV`. The first language is listed first.

## Using it

While a title plays, tap the **subtitles** button. With subtitles off, CineFlix picks the best file by itself: it tries the first 4
results in order (at most 4 downloads, because SubDL limits them per day) and uses the first whose length fits the video. When none fits,
the first readable one is used anyway. The sheet then closes.

With subtitles on, the sheet shows the file in use, **Delay** buttons (-5, -0.5, +0.5, +5 seconds), **Turn off**, and the other files to
choose from. Changing the language picks the best file in that language straight away. Results are sorted by your language order, then
regular before hearing-impaired.

## Subtitles on the next episode

A series whose subtitles were switched on keeps them on for its other episodes. The flag is kept per series on the device (the 30
most recent series) and is cleared by **Turn off** in the sheet. When an episode opens with no saved choice of its own, CineFlix picks
the best file by itself, as if subtitles were turned on in the sheet, with the sheet closed: it waits until the video's length is
known (3 seconds at the earliest, 15 at the latest), polls every second and gives up after a minute. It does nothing when subtitles
are already on (a saved choice, or one picked by hand) and replaces nothing that appears while it works. The aligner above then sets
the file's delay and speed like for any other file. Delay changes by hand are still respected.

## Pages that wait for a tap

A server page (shown in the web view) often shows a big play button that has to be tapped, always for the next episode, which was not
started by a touch. Once the page is in sight, CineFlix starts it by itself, in every frame of the page: it does nothing in the first
3 seconds after the page opens (a page that starts by itself is left alone), then every 1.5 seconds, 14 times at most, it calls
`play()` on the page's video and presses the page's visible play buttons (not pause, replay, playlist or speed controls). After 4
tries with no button found it taps the video. It stops for good once a video of the page has played, so a pause by the viewer is
never undone. Code: `Sources/Features/Player/PageAutoPlay.swift`, run by the page hook in `PlayerScreen.swift`.

## Checking a file against the video

A file is checked against the video's real length (10 minutes or more, once the length is known):

- A file that ends up to 1.5% (plus 3 seconds) after the video's end is left alone (another cut or the end credits).
- A file that outlasts the video by more than that is scaled by 0.999, 0.96 or 0.95904 (the first whose end fits), which is a frame-rate
  difference. The scale is remembered with the title.
- A file far too long, or ending before 45% of a video of 20 minutes or more, does not count as fitting.
- For episodes with no result made for that exact episode, a second search by the show's name is added to the list.

The rules are in `Sources/Core/SubtitleSync.swift` and are the same in the TV app. The sound-based alignment below comes on top.

## Aligning by the video's sound

Subtitles from SubDL are often cut or timed differently from the video you actually have, and different servers give different cuts.
CineFlix fixes that by listening to the video's own sound (the speech band, 300 to 3400 Hz). It compares when people speak with when
the lines are shown, at every delay from -2 minutes to +2 minutes and at the usual frame-rate speeds, and then:

- **Picks the file that fits.** When the best file is chosen by itself, the first 4 results are downloaded in order and each is matched
  with the sound. A file that matches very clearly is used at once (the others are not downloaded). Otherwise the best match of the 4
  is used. When no file matches, the rule above applies (the first whose length fits, else the first readable one).
- **Sets its delay and speed.** The delay and the speed (frame rate) that fit the sound are applied, also when you pick a file by hand
  and when a remembered file is opened again. Nothing appears on screen and nothing is asked.
- **Leaves your own fix alone.** Once you change the delay with the buttons, that file is never aligned again, and this is remembered
  with the title.

Where the sound comes from:

1. **From the file, without playing it**, when the address is a video file. The kind of file is recognised by its first bytes, not by
   its name. Three stretches of 100 seconds (at 12%, 40% and 68% of the video, the first not before 1 minute) are fetched with range
   requests, using the same Referer, User-Agent and cookies as the player, decoded by iOS and measured. Only the sound is fetched, a
   few megabytes per file (at most 28 MB per stretch for files that need a search):
   - **MP4, MOV and M4V** go through AVFoundation, with the file's index telling where the sound is (AAC, AC-3 and whatever iOS decodes;
     MP3 inside an MP4 is not exposed by iOS and is left to listening; a file with no usable index that would cost over 96 MB is given up).
   - **Matroska and WebM** (`.mkv`, `.webm`) are read through the file's Cues (time index): AAC, MP3, Opus and FLAC. Vorbis cannot be
     decoded on iOS.
   - **MPEG-TS** (`.ts`, `.m2ts`) is searched by byte position and checked against the time stamps in the stream: AAC and MP3.
   - **FLV** (AAC, MP3) and **AVI** (MP3, AAC, read through its `idx1` index).
   - AC-3, E-AC-3 and DTS in these containers, Vorbis, WMV/ASF, MPEG-PS, a file with no index and a video shorter than 10 minutes are
     not read this way, and neither is an HLS playlist: the player is listened to instead (next).
2. **From the app's own player**, when the file cannot be read (HLS, or a file of the kinds listed above as not read). While the video plays, the loudness of the speech
   band is measured on the sound the player is already playing (an audio tap before the volume: what you hear is not changed). One
   window of up to 150 seconds is matched, after 60 seconds of sound and again every 40 seconds; a seek closes the window. This needs
   the video to be playing in the app's own player.

Limits: a page player that hides its stream (shown inside the page, with no address the app can play) is not aligned, because the app
cannot hear it. Servers that refuse range requests, protected streams and videos with no readable audio track are left as they were.
Only level numbers are kept, only while the player is open, and nothing is recorded or sent anywhere.

The code is in `Sources/Core/AutoSync/`: `SubtitleAlign.swift` (the match, the same numbers as `js/autosync.js` in the TV app),
`AudioWindows.swift` (picks the reader), `RangeAssetLoader.swift` and `MP4Layout.swift` (MP4 and MOV), `ContainerAudio.swift`,
`MatroskaAudio.swift`, `TransportStreamAudio.swift`, `FLVAndAVIAudio.swift` and `AudioDecode.swift` (the other containers, decoded
in memory with AudioToolbox), `SpeechTap.swift` and `SpeechListener.swift`
(listening to the player) and `SubtitleAutoSync.swift` (what ties it together). `Tests/` has unit tests with real data from an episode, and an integration test that reads real files of every
kind from a local server (set `TEST_RUNNER_CF_MEDIA_BASE` and `TEST_RUNNER_CF_CUES` for `xcodebuild test`; it is skipped without them).

## Fitting the video

Files differ: another cut, another frame rate, or the wrong file from a pack. CineFlix compares the last subtitle line with the video's real length
(checked only for videos of 10 minutes or more, and only once the length is known).

- **Small excess is left alone**: a file that ends up to 1.5% (plus 3 seconds) after the video's end is a different cut or has credits, not a frame-rate change, so it is not touched.
- **Stretch**: a file that outlasts the video by more than that is scaled by 0.999, 0.96 or 0.95904 (the first whose end lands within 3 seconds after the video's end and not under 95% of its length). The sheet shows "Timing stretched to fit the video
  length" and an **Undo stretch** / **Stretch to fit** button. The scale is remembered with the title.
- **Too long** (no scale fits) or **too short** (ends before 45% of a video of 20 minutes or more): the file is still applied when you pick it, with a note to try another.
- **Best match** (top of the list): tries the first 4 results in order, applies the first that is fine or can be stretched, and stops. If none of the 4 fit,
  nothing is applied. It never downloads more than 4 files per tap, to spare the SubDL daily limit. With an unknown video length it applies the first file that loads.
- **Sync to this line**: at the moment a line is spoken, tap it. The delay is set so the nearest line within 10 seconds starts here.
- **Fix drift**: some releases are cut differently, so one delay cannot fit the whole episode. Set the delay (the delay buttons or Sync to this line) near the
  start, play on, set it again near the end (at least 5 minutes later, with the delay differing by at least 0.3 s), then tap **Fix drift**. CineFlix computes one
  stretch and delay that fit both points, remembers them, and **Undo stretch** goes back to no stretch. Two points are kept, an earlier and a later one: adjusting again within 2 minutes of a point refines that point; changing
  the stretch or loading another file starts over.
- For episodes with no result made for that exact episode, a second search by the show's name is added to the list.

The rules are in `Sources/Core/SubtitleSync.swift` and are the same in the TV app.

## How the clock works

Subtitles follow the real video clock and nothing else.

- They **stop when the video pauses**, stalls, buffers or ends, and they **jump when you seek**.
- If the clock goes quiet for more than one second the text stops rather than guessing.
- The native player (MP4 and HLS) uses the AVPlayer time. For a web player page, CineFlix reads the page's biggest `<video>`, in any nested frame,
  so no change to your page is needed.

## TV series: season packs

For episodes, SubDL often only has a zip containing a whole season.

- Results made for your exact episode come first. Full-season zips follow, labelled "Full season zip, episode N picked for you".
- When you choose one, CineFlix opens the zip and loads only the file for the episode you are watching. It recognises common names
  such as `S01E03`, `1x03`, `[3.10]`, `Episode 3` and `03 - Title`.
- If a pack has no file for your episode you get a message to try another result, and a wrong episode is never loaded.

## Details

- Search: `GET https://api.subdl.com/api/v1/subtitles` with the TMDB id, `type`, and for series `season_number` and `episode_number`.
- Download: `https://dl.subdl.com{url}`. The API key is stripped from download links; it is not needed to download.
- Formats: SRT, WebVTT and ASS/SSA (`.srt`, `.vtt`, `.ass`, `.ssa`, also names like `.ass.ass`), zipped or plain. Legacy encodings are guessed from the language.
  HTML italics are rendered; ASS styling, drawings and override codes are removed. In a zip with the same episode as both SRT and ASS, the SRT is used.
- ASS files from Asian releases often hold two languages in one line. Unless the subtitle language is ZH, JA or KO, the lines with Chinese, Japanese or Korean characters are dropped.
- A rejected key shows "SubDL did not accept your API key". SubDL's daily download limit shows a clear message.
- The 12 most recent choices are remembered on the device. The code is in `Sources/Core/Subtitles.swift` and `Sources/Features/Player/`.
