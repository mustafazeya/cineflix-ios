import Foundation

/// Starts a page player by itself (see `clockScript`, which runs this in every frame of the page).
nonisolated enum PageAutoPlay {
    /// Defines `autoPlay()`, to be called every 250 ms. It does nothing while `window.__cfMute` is set (the page is out of sight and the
    /// app presses its play button itself), in the first 3 seconds after the page opens, or once a video of the page has played
    /// (`window.__cfPlayed`).
    static let js = """
  // A page player often waits for a tap on its big play button (always so for the next episode, which was not started by a touch). Once the
  // page is in sight, until its video has played once, it is told to play and the page's play buttons are pressed (every 1.5 s, 14 times at
  // most). Every frame does this for itself, so frames of another site are covered too. A deliberate pause afterwards is never undone.
  var PLAY_BUTTONS = '.vjs-big-play-button, .jw-display-icon-display, .jw-icon-display, .plyr__control--overlaid, .ytp-large-play-button, ' +
    '[class*="big-play" i], [class*="play-button" i], [class*="playbutton" i], [class*="play-btn" i], [class*="play_btn" i], [class*="btn-play" i], ' +
    '[class*="play-icon" i], [id*="play" i][role="button"], button[aria-label*="play" i], [role="button"][aria-label*="play" i], button[title*="play" i]';
  window.__cfAuto = true;
  document.addEventListener('playing', function () { window.__cfPlayed = true; }, true);
  function clickPlay(doc, level) {
    var list;
    try { list = doc.querySelectorAll(PLAY_BUTTONS); } catch (e) { list = []; }
    for (var i = 0; i < list.length; i++) {
      var el = list[i];
      var label = (el.getAttribute('aria-label') || '') + ' ' + (el.getAttribute('title') || '') + ' ' + (el.className && el.className.baseVal === undefined ? el.className : '');
      if (/pause|replay|playlist|player-container|playback-rate|speed/i.test(label)) continue;
      var r = el.getBoundingClientRect();
      if (r.width < 8 || r.height < 8) continue;
      var st = doc.defaultView && doc.defaultView.getComputedStyle(el);
      if (st && (st.visibility === 'hidden' || st.display === 'none' || st.opacity === '0')) continue;
      try { el.click(); return true; } catch (e) { /* try the next one */ }
    }
    if (level >= 3) return false;
    var frames;
    try { frames = doc.querySelectorAll('iframe, frame'); } catch (e) { return false; }
    for (var f = 0; f < frames.length; f++) {
      var inner = null;
      try { inner = frames[f].contentDocument; } catch (e) { inner = null; }
      // A frame this script runs in presses its own buttons.
      if (inner && !(frames[f].contentWindow && frames[f].contentWindow.__cfAuto) && clickPlay(inner, level + 1)) return true;
    }
    return false;
  }
  function biggestVideo() {
    var best = null, area = -1;
    document.querySelectorAll('video').forEach(function (v) {
      var r = v.getBoundingClientRect(), a = r.width * r.height;
      if (a > area) { area = a; best = v; }
    });
    return best;
  }
  var born = Date.now(), kicks = 0, kickAt = 0, kickDone = false;
  function autoPlay() {
    if (window.__cfPlayed || kickDone || window.__cfMute) return;
    var v = biggestVideo();
    if (v && !v.paused && !v.ended && v.readyState >= 2) { window.__cfPlayed = true; return; }
    // A page that starts by itself is left alone: nothing happens in the first 3 seconds after it opens.
    if (Date.now() - born < 3000) return;
    var t = Date.now();
    if (t - kickAt < 1500) return;
    kickAt = t;
    if (++kicks > 14) { kickDone = true; return; }
    if (v) { try { var pr = v.play(); if (pr && pr.catch) pr.catch(function () { /* needs a click */ }); } catch (e) {} }
    if (!v || v.paused || !v.currentSrc) {
      var hit = clickPlay(document, 0);
      if (!hit && v && kicks >= 4 && v.paused) { try { v.click(); } catch (e) {} }
    }
  }
"""
}
