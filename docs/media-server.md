# Media server

CineFlix plays video only from a server you control. The contract is the same as in the TV app, so one server works for both.
The full specification, with request and response examples and a zero-dependency reference server, is in the TV repository:

**[cineflix-webos / docs / media-server-api.md](https://github.com/mustafazeya/cineflix-webos/blob/main/docs/media-server-api.md)**

## Summary

```
{Stream URL}/movie/{tmdbId}
{Stream URL}/tv/{tmdbId}/{season}/{episode}
{Stream URL or Catalog URL}/catalog          (optional)
```

- Each stream URL returns a video (MP4 or HLS, directly or by redirect) or a web page with its own player. A `404` means "not available".
- `/catalog` returns `{ "items": [ { "tmdbId": 10378, "type": "movie", "addedAt": "..." } ] }` and gives Available badges and Recently Added.
  A `404` there means every title is treated as playable.
- A catalog server can also offer `GET /streams/movie/{id}` and `/streams/tv/{id}/{season}/{episode}` with several sources and subtitles.
- Use your server's network address, not `localhost`, because `localhost` on the phone means the phone.

## Custom paths per server

By default the app adds `/movie/{id}` and `/tv/{id}/{season}/{episode}` to the Stream URL. In Settings, under Active server, a server can
instead have its own **movie path** and **TV path**. Both are optional and may use `{id}`, `{season}` and `{episode}`:

- Empty: the default path above.
- Starts with `/` (or any text that is not an address): added to the Stream URL, for example `/embed/tv/{id}/{season}/{episode}`.
- Starts with `http://` or `https://`: used as the whole address instead of the Stream URL, for example
  `https://x.example/player?tmdb={id}&s={season}&e={episode}`. The access token is only added for your own Stream and Catalog servers.

The suffix field is still added at the end, as typed. The paths are saved with the server and sync with the account as `moviePath` and `tvPath`.

## Player pages

If the stream URL returns an HTML page, the app opens it in an in-app web view with its own player. CineFlix reads the page's `<video>`
element, including inside nested frames, to follow the real playback state. That gives resume and Continue Watching, next episode, and
subtitles in step with the video, **with no change to your page**.

The optional [page bridge](https://github.com/mustafazeya/cineflix-webos/blob/main/docs/player-pages.md#the-optional-page-bridge)
(`tools/makeflix-page-bridge.js` in the TV repository) works on iPhone too: it reports progress and the end of playback with the same messages
(`source: 'makeflix-page'`).

## AirPlay and pages that play through MediaSource

Many player pages feed hls.js or MediaSource into a `blob:` address. The iPhone can send the sound of such a page to AirPlay but not the
picture. So the app opens a page from your server out of sight (muted, behind a loading screen) and watches which stream address it loads
(an HLS master playlist, an `.m3u8`, or a `.mp4`, `.webm` or `.mov` file). Once found, that stream plays in the native player by itself, at
the saved position, fetched through the phone with the page's Referer, User-Agent and cookies, so AirPlay and Chromecast show the picture.
There is nothing to tap. The app also presses the page's own play button (muted, out of sight), because many players only load the video once
play is pressed. A stream is recognised by what it is, not by its name: an address given to a video element, an address named inside one of
the page's own JSON answers, and anything the browser loads for a video element are all looked at (first bytes only, with what the page sent), so
playlists called `.txt` or nothing at all, and files with no ending, are found. A page that is still busy is given up to 45 seconds; one that
has gone quiet is shown after about 12. Then the page itself is shown, with a small selectable note saying what it loaded (requests, the state
of its video, any iframe, whether it assembles the video in pieces). If a stream does not play, the player says why (for example `HTTP 403 from
your-server master.m3u8`) and falls back to the page player on its own. A file of a few hundred bytes is ignored: it is the first piece of a stream
the page assembles itself, which only the page can play.

This works for streams a plain player can fetch. A stream that needs a token the page builds in JavaScript on every request, is protected
(DRM) or is only reachable through the page's own scripts will not play natively. AirPlay hands the address to the Apple TV, which fetches
it by itself, so a server that insists on the page's Referer or cookie may not play on the receiver even when it plays on the phone.

## Codecs

H.264 or HEVC video with AAC audio in MP4 or HLS plays natively through AVPlayer, with Picture in Picture and AirPlay.
