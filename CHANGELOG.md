# Changelog

All notable changes are recorded here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and the project uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Fixed
- A server page whose video sits in a frame of another site now continues at the position saved on another device (Continue Watching synced from the TV). The seek used to look only at the page itself, so such a page started from the beginning
- Subtitles come on by themselves whenever a movie or episode opens (the best file is picked with the sheet closed). Turn off in the sheet ends it for that movie or series. Before, it only happened for a series whose subtitles had been picked after the last update

### Changed
- Subtitle sheet simplified. With subtitles off it picks the best file by itself (the first of the first 4 results whose length fits the video, else the first readable one). With subtitles on it shows the file in use, the delay buttons, Turn off and the other files. Best match, Sync to this line, Fix drift, the stretch buttons and the explanatory lines are gone. Changing the language picks the best file in that language

### Added
- A server page that waits for a tap on its big play button starts by itself, which matters most for the next episode: once the page is in sight, and not before 3 seconds after it opened, CineFlix calls play() on the page's video and presses the page's visible play buttons in every frame (every 1.5 seconds, 14 tries at most), and stops for good once a video of the page has played, so a pause is never undone. A page that starts by itself is left alone
- Subtitles come on by themselves for the next episode of a series that has them on (kept per series, cleared by Turn off). An episode with no saved choice picks the best file silently once the video's length is known, and does nothing when subtitles are already on
- Subtitles are aligned with the video's own sound. CineFlix measures when people speak (the 300 to 3400 Hz band) and matches it with when the subtitle lines are shown, at every delay within 2 minutes and at the usual frame-rate speeds. It picks the file that fits the video among the first 4 results (a very clear match is taken at once) and sets that file's delay and speed by itself, also for a file you pick by hand. A delay you set with the buttons is never overridden. The sound is read from the file without playing it, whatever the container (recognised by the file's first bytes): MP4, MOV and M4V through iOS, Matroska and WebM (AAC, MP3, Opus, FLAC), MPEG-TS, FLV and AVI, fetching only the sound of three 100 second stretches (a few megabytes). Where it cannot be read (HLS, WMV, Vorbis, DTS, AC-3 outside MP4, files without an index) the app's own player is listened to while it plays instead. Page players that hide their stream are not aligned
- ASS and SSA subtitles (`.ass`, `.ssa`) are read, so releases that only come as an ASS file now load. Styling and drawings are dropped, and for a language other than Chinese, Japanese or Korean, the Asian-language lines of two-language files are removed
- Subtitles are checked against the video's real length. A file that is a few percent too long (a different frame rate, 23.976 against 25 fps) is stretched to fit automatically with the note "Timing stretched to fit the video length", and the sheet has "Undo stretch" / "Stretch to fit". A file that is far too long or looks incomplete shows a note that says so. The stretch is remembered with the choice
- Episode subtitle search falls back to the show's name when the TMDB id search finds nothing made for the episode itself
- Pop-ups and ads are kept out of a server's player page: `window.open` and new-window links do nothing (the page still gets a closed window back, as many players need), the page cannot send the player to another site once it has loaded, and requests to well-known ad and pop-up networks are blocked
- A server can be set to "Embed page, shown inside a frame (iframe)", for embeds that only run inside an iframe
- Preview clips: a short muted piece of the trailer (about 24 seconds), played by one YouTube player that is loaded in the background when the app starts, so a clip starts about a second after you settle on a title (the first one after opening the app takes a few seconds while the player loads), with YouTube's own pause symbol and controls hidden, plays behind the Home hero and the title page, like a billboard. It starts a moment after you settle on a title, fades in once it is really playing, fades out at the end, and stops when you swipe to another page, leave the screen or put the app in the background. Nothing plays in Low Power Mode, and there is a Preview clips switch under Settings, Playback
- Server fallback: when the server in use cannot play a title (the check fails, the title is not there, or the system player reports an error), the next server in the priority order is tried and the player says "Switched to Garage". The server chosen in Settings stays
- Server priority: the list shows 1, 2, 3 and can be reordered: tap Edit and drag, or swipe right for Up and Down
- Search forgives typos: a swapped, missing, extra or wrong letter ("avangers", "breking bad", "game of thorns") still finds the title. If TMDB's own search finds little, likely corrections of what was typed are searched too, along with a list of popular titles kept on this phone for a week, and everything is ranked by how close the title is
- Movie path and TV path per server (optional): replace the default `/movie/{id}` and `/tv/{id}/{season}/{episode}` part of the stream address, with `{id}`, `{season}` and `{episode}` placeholders. A path starting with `http://` or `https://` is used as the full address instead of the Stream URL. They sync with the server list as `moviePath` and `tvPath`
- Stream URL suffix per server, added exactly as typed after the title part: `{server}/movie/{id}{suffix}` and `{server}/tv/{id}/{season}/{episode}{suffix}` (for example `?server=2` or `/hindi`). It is part of the server list that syncs with the account
- Several media servers: Settings lists every server you added, with a name, Stream URL, catalog URL, token and stream type each. Tap one to make it the active server, add more with Add server, swipe to delete. Swipe right to move one up or down: the order is the priority. With a CineFlix account the list, the order and the active server are shared by every device and profile of the account, the newest change wins. An existing single server becomes the first entry
- Long-press a Continue Watching card to mark the title watched or remove it from the row; single episodes can be marked watched or not
- Kids profiles with a maximum rating (G, PG, PG-13), a content filter built on US ratings, and an optional 4 to 6 digit PIN; a PIN-protected
  kids profile asks for it before the person switches profile, signs out or opens Settings
- Thumbs up and thumbs down on title pages (synced as `rating` items) and up to two "Because you watched" rows on Home
- Next episode card like Netflix: in the last 30 seconds of an episode (or at its end) a card shows the next episode with a 10 second countdown, Play now and Watch credits; a Next episode button is always in the player; season rollover; new Autoplay next episode setting
- Resume for My Videos and MEGA files: the player remembers the position of a saved link or a MEGA file (about every 5 seconds, never in the first 10 seconds, forgotten after 95%) and every device on the profile resumes at the same place. Synced as `resume` items (`v:<videoId>`, `m:<videoId>:<nodeId>`). My Videos and MEGA folder rows show a thin progress bar and "Resume 12:34", with a "Start over" action. Autoplay to the next MEGA file uses that file's own saved position. Existing accounts download everything once more after updating, so older data is picked up
- Media server pages play in the app's own player by themselves: a page that plays through MediaSource or a blob: address only sends sound to AirPlay. The page is opened out of sight and watched for the stream it loads (XMLHttpRequest, fetch, `src`, `<source>`, hls.js `loadSource`), then that stream plays in AVPlayer, fetched through the phone with the page's Referer, User-Agent and cookies, so AirPlay and Chromecast show the picture. The page is shown only when no stream appears within 12 seconds (it may need a tap on its play button) or when the stream cannot be played, and the player then says why
- Server page streams are found by what they are: video element addresses with no file name, addresses named in the page's own JSON, loads the browser makes for a video element, and playlists under any name. The app presses the page's play button while the page is out of sight, waits up to 45 seconds for a busy page, and shows a note of what the page loaded when nothing playable turned up
- Player buttons fade out a few seconds after the last touch and come back on a touch, a pause, or the next-episode card; the system player's own close and AirPlay buttons are no longer covered by duplicates
- Chromecast: a Cast button on Home and in the player; what you play goes to the TV and the phone becomes its remote (seek, play/pause, volume, subtitles, next episode). MEGA files and other links are served to the TV from the phone. AirPlay button in the player for normal video links

### Fixed
- A subtitle file only slightly longer than the video (up to about 1.5%) is no longer squashed to fit, which used to add minutes of drift. Stretching is kept for real frame-rate differences
- A season pack zip whose only file is `.ass` no longer fails with "No subtitle file inside the download"
- A server whose embed only answers a request that says it is for a frame (vidbolt.pro gives the app's own check a 404) is no longer skipped for the next server. On a 404 the address is asked again the way a frame would; a page then means the title is there and it is shown in a frame, and a second 404 still falls back to the next server
- The player page is now shown even when the server check takes more than half a second
- A server's embed page can no longer be sent to another site by the page itself. vidbolt.pro did this for pages it does not recognise (it moved its frame through ad sites to a full-screen ad), which hid the player and looked like the server being skipped. Frames inside the embed are left alone
- A server set to "Embed page, shown inside a frame" keeps the page's own player and controls (servers, episodes, quality, subtitles): the app's player no longer takes over, and the page is shown at once
- Embed pages that only run inside a frame (they answer "404 Not Found" when opened on their own, such as vidbolt.pro) are now shown inside a frame when that is detected
- "Stream server error (403)" when switching to a server that refuses the app's own pre-check (servers that guard against hot-linking): such a server is now opened as a web page, where it answers itself. A new server starts with the stream type of the one in use
- Switching the active server could be undone by another device when this phone's clock was off: versions of the shared server list now come from the sync server's clock, and an edit made here that is not sent yet always wins

## [1.0.0] - 2026-11-02

First public release.

### Added
- Home with hero carousel, rows, Top 10 and Continue Watching; title pages with seasons, cast and trailers
- Browse filters: type, sort, genre, year or decade, actor, minimum rating, hide watched
- Search, My List, Already Watched and Settings
- Native AVPlayer playback (MP4 and HLS) with resume, Picture in Picture, AirPlay and auto next episode
- In-app web view for servers that return their own player page, with no change needed on the page
- Subtitle search through SubDL with a real-clock subtitle engine, per-title memory, delay, and season pack handling for series
- Scripts to install on paired iPhones and a LaunchAgent for the daily reinstall on a free Apple team
- Documentation in `docs/`
