import SwiftUI
import WebKit

/// The last events of the preview player, kept in the app (Settings, Playback, Preview log) and in Documents/preview-log.txt, so a clip
/// that does not play on a device can be explained.
@MainActor
enum PreviewLog {
    private(set) static var lines: [String] = []
    private static let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()

    static func add(_ text: String) {
        lines.append("\(stamp.string(from: Date())) \(text)")
        if lines.count > 80 { lines.removeFirst(lines.count - 80) }
        if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("preview-log.txt"), atomically: true, encoding: .utf8)
        }
    }

    static var text: String { lines.isEmpty ? "Nothing yet." : lines.joined(separator: "\n") }
}

/// A short muted clip of a title's trailer, played behind the artwork (Home hero, details page). It fades in once the clip is really
/// playing and muted, runs about 20 seconds and fades out. Anything that goes wrong (no trailer, no connection, a refused embed,
/// Low Power Mode) simply leaves the still picture. Turn it off in Settings, Playback.
///
/// One YouTube player is loaded in the background when the app starts and is only handed the next video, so a clip starts within
/// about a second instead of waiting for YouTube's player to load for every title.
struct PreviewClip: View {
    let ref: MediaRef
    /// The trailer when the caller already has it (the details page); otherwise it is looked up (and kept, so it is ready before it is needed).
    var key: String?
    /// Only the page that is showing plays (the Home hero has several).
    var active = true
    /// How long to stay on a title before its clip starts, so scrolling past does not start one.
    var settle = 0.5

    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @State private var owner = UUID()
    @State private var appeared = false
    @State private var playing = false

    static let length = 24
    private static let trailerStart = 6
    private static let giveUp = 16.0

    private var allowed: Bool { settings.previews && active && appeared && scenePhase == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled }

    var body: some View {
        ZStack {
            if allowed {
                PreviewSlot(owner: owner)
                    .opacity(playing ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .overlay(alignment: .topLeading) {
                        // A tiny marker for the UI tests: the clip is on screen.
                        if playing { Color.clear.frame(width: 1, height: 1).accessibilityIdentifier("preview-playing") }
                    }
            }
        }
        .onAppear { appeared = true }
        .onDisappear { appeared = false }
        .task(id: PreviewKey(ref: ref, key: key, allowed: allowed)) { await start() }
    }

    private struct PreviewKey: Hashable { let ref: MediaRef; let key: String?; let allowed: Bool }

    private func stop() {
        withAnimation(.easeOut(duration: 0.7)) { playing = false }
        PreviewPlayer.shared.stop(owner: owner)
    }

    private func start() async {
        playing = false
        guard allowed else {
            if appeared, active { PreviewLog.add("not allowed: setting \(settings.previews) scene \(scenePhase == .active) lowPower \(ProcessInfo.processInfo.isLowPowerModeEnabled)") }
            return
        }
        try? await Task.sleep(for: .seconds(settle))
        guard !Task.isCancelled else { return }
        let found: String?
        if let key { found = key } else { found = await settings.tmdb.trailerKey(ref) }
        guard !Task.isCancelled else { return }
        guard let found else { PreviewLog.add("no trailer for \(ref.id)"); return }
        PreviewLog.add("play \(found) for \(ref.id)")
        PreviewPlayer.shared.play(key: found, start: Self.trailerStart, end: Self.trailerStart + Self.length, owner: owner,
                                  onPlaying: { withAnimation(.easeIn(duration: 0.8)) { playing = true } },
                                  onDone: { stop() })
        // No playing clip by then: remove it, the picture stays.
        try? await Task.sleep(for: .seconds(Self.giveUp))
        if !Task.isCancelled, !playing { PreviewLog.add("gave up on \(found)"); PreviewPlayer.shared.stop(owner: owner) }
    }
}

/// Where the shared player is drawn. Only the clip that is playing holds the player; the rest are empty.
private struct PreviewSlot: UIViewRepresentable {
    let owner: UUID

    func makeCoordinator() -> Coordinator { Coordinator(owner: owner) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        view.clipsToBounds = true
        view.isUserInteractionEnabled = false
        PreviewPlayer.shared.attach(to: view, owner: owner)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        PreviewPlayer.shared.release(owner: coordinator.owner)
    }

    final class Coordinator { let owner: UUID; init(owner: UUID) { self.owner = owner } }
}

/// The one YouTube player behind every preview clip.
@MainActor
final class PreviewPlayer: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    static let shared = PreviewPlayer()

    /// YouTube draws a pause symbol in the middle of the picture as a clip starts; the clip is shown after it has gone.
    static let revealDelay = 0.0

    private var web: WKWebView?
    private var owner: UUID?
    private var expectedKey: String?
    private var onPlaying: (() -> Void)?
    private var onDone: (() -> Void)?
    private var revealed = false
    /// The player page has loaded, so its functions can be called. A clip asked for before that waits.
    private var pageLoaded = false
    private var waiting: String?
    /// YouTube's player has been created inside the page (its script can fail to load, for instance with no connection at launch).
    private var playerReady = false
    private var reloads = 0
    private var lastReload = Date.distantPast

    /// Loads the player in the background (YouTube's script, the player itself), so the first clip does not wait for it.
    func warm() { _ = view() }

    private func view() -> WKWebView {
        if let web { return web }
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // No AirPlay or Picture in Picture for a background clip: their controls are what the system draws over the picture.
        config.allowsAirPlayForMediaPlayback = false
        config.allowsPictureInPictureMediaPlayback = false
        config.userContentController.add(WeakPreviewHandler(self), name: "preview")
        // Inside YouTube's own frame: hide everything the player draws over the picture (its pause symbol, title strip, logo), so the
        // clip can be shown the moment it plays.
        config.userContentController.addUserScript(WKUserScript(source: Self.hideChrome, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // The desktop player has no touch overlay: the mobile one draws a pause symbol over the picture as a clip starts.
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .black
        web.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"
        web.navigationDelegate = self
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false
        // The page's address gives the YouTube player a valid origin; without one, embeds fail with error 153.
        web.loadHTMLString(Self.html, baseURL: URL(string: "https://www.zeyamustafa.online/"))
        PreviewLog.add("player created, lowPower \(ProcessInfo.processInfo.isLowPowerModeEnabled)")
        self.web = web
        return web
    }

    /// Starts the player page again (its process was ended by the system, or YouTube's script never loaded).
    private func reload(_ why: String) {
        guard let web, Date().timeIntervalSince(lastReload) > 2 else { return }
        lastReload = Date()
        reloads += 1
        PreviewLog.add("reload \(reloads): \(why)")
        pageLoaded = false
        playerReady = false
        web.loadHTMLString(Self.html, baseURL: URL(string: "https://www.zeyamustafa.online/"))
    }

    func attach(to container: UIView, owner: UUID) {
        let web = view()
        self.owner = owner
        if pageLoaded, !playerReady, Date().timeIntervalSince(lastReload) > 8 { reload("player not ready when shown") }
        if web.superview !== container {
            web.removeFromSuperview()
            web.frame = container.bounds
            web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(web)
        }
    }

    func play(key: String, start: Int, end: Int, owner: UUID, onPlaying: @escaping () -> Void, onDone: @escaping () -> Void) {
        guard self.owner == owner else { return }
        let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        expectedKey = safe
        revealed = false
        heardPlayer = false
        self.onPlaying = onPlaying
        self.onDone = onDone
        run("cfLoad('\(safe)',\(start),\(end))")
        // Nothing heard from the player: it is dead or never started, so start it again and ask once more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.expectedKey == safe, !self.revealed, !self.heardPlayer else { return }
            self.reload("no answer for \(safe)")
            self.run("cfLoad('\(safe)',\(start),\(end))")
        }
    }

    /// Something came back from the player for the current clip.
    private var heardPlayer = false

    private func run(_ script: String) {
        if pageLoaded {
            view().evaluateJavaScript(script) { [weak self] _, error in
                if let error { Task { @MainActor in PreviewLog.add("script failed: \(error.localizedDescription)"); self?.reload("script failed") } }
            }
        } else { waiting = script }
    }

    nonisolated func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated {
            pageLoaded = true
            PreviewLog.add("page loaded")
            if let script = waiting { waiting = nil; web.evaluateJavaScript(script) { _, _ in } }
        }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
        MainActor.assumeIsolated { reload("web content process ended") }
    }

    nonisolated func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated { PreviewLog.add("page failed: \(error.localizedDescription)") }
    }

    nonisolated func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated {
            PreviewLog.add("page failed: \(error.localizedDescription)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.reload("page did not load") }
        }
    }

    /// Stops the clip of this owner (the player stays loaded for the next one).
    func stop(owner: UUID) {
        guard self.owner == owner else { return }
        expectedKey = nil
        onPlaying = nil
        onDone = nil
        waiting = nil
        if pageLoaded { web?.evaluateJavaScript("cfStop()") { _, _ in } }
    }

    /// The owner's view is gone. Only the current owner may take the player down with it.
    func release(owner: UUID) {
        guard self.owner == owner else { return }
        stop(owner: owner)
        self.owner = nil
        web?.removeFromSuperview()
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["ready"] != nil { playerReady = true; PreviewLog.add("youtube player ready"); return }
        if body["scriptError"] != nil {
            PreviewLog.add("youtube script did not load")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.reload("youtube script did not load") }
            return
        }
        guard let expectedKey else { return }
        heardPlayer = true
        PreviewLog.add("player says \(body["error"] != nil ? "error \(body["error"] ?? "")" : "state \(body["state"] ?? "")") muted \(body["muted"] ?? "-") id \(body["id"] ?? "-")")
        if body["error"] != nil, (body["id"] as? String) == expectedKey || body["id"] == nil {
            let done = onDone
            self.expectedKey = nil
            done?()
            return
        }
        guard (body["id"] as? String) == expectedKey else { return }
        let state = (body["state"] as? NSNumber)?.intValue ?? -2
        // Only a clip that is playing and muted is ever shown.
        if state == 1, (body["muted"] as? Bool) == true, !revealed {
            revealed = true
            let show = { [weak self] in if self?.expectedKey != nil { self?.onPlaying?() } }
            if Self.revealDelay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + Self.revealDelay, execute: show) } else { show() }
        }
        if state == 0 {
            let done = onDone
            self.expectedKey = nil
            done?()
        }
    }

    private static let hideChrome = """
    (function () {
      if (!/(^|\\.)youtube(-nocookie)?\\.com$/.test(location.hostname)) return;
      var css = '.ytp-large-play-button,.ytp-pause-overlay,.ytp-spinner,.ytp-bezel,.ytp-chrome-top,.ytp-chrome-bottom,.ytp-gradient-top,.ytp-gradient-bottom,.ytp-watermark,.ytp-ce-element,.ytp-cards-teaser,.ytp-endscreen-content,.ytp-youtube-button,.ytp-paid-content-overlay,.ytp-impression-link,.ytp-iv-video-content,.ytp-player-content,.ytp-pause-overlay-container,.ytp-play-button,.ytp-mobile-a11y-play-pause-button{display:none!important;opacity:0!important}';
      // The mobile player: its centre pause symbol, spinner and controls.
      css += '[class*="player-controls"],[class*="ytmCued"],[class*="ytmPlayerControls"],[class*="ytm-player-controls"],[class*="PlayerControls"],.player-controls-spinner,.spinner,button{display:none!important;opacity:0!important;visibility:hidden!important}';
      // The phone's own video controls (a pause symbol in the middle of the picture) as well.
      css += 'video::-webkit-media-controls,video::-webkit-media-controls-panel,video::-webkit-media-controls-overlay-play-button,video::-webkit-media-controls-start-playback-button,video::-webkit-media-controls-play-button,video::-webkit-media-controls-enclosure{display:none!important;-webkit-appearance:none!important;opacity:0!important}';
      var add = function () { var s = document.createElement('style'); s.textContent = css; (document.head || document.documentElement).appendChild(s); };
      add();
      var strip = function () { document.querySelectorAll('video').forEach(function (v) { v.controls = false; v.removeAttribute('controls'); }); };
      strip();
      new MutationObserver(strip).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['controls'] });
    })();
    """

    private static let html = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}
    /* The video fills the frame whatever its shape (like background-size: cover), a little larger so the player's own
       title strip and logo fall outside it. */
    #p{position:absolute;left:50%;top:50%;width:max(100vw,177.78vh);height:max(56.25vw,100vh);border:0;transform:translate(-50%,-52%) scale(1.15)}</style></head>
    <body><div id="p"></div>
    <script>
    function post(m){try{window.webkit.messageHandlers.preview.postMessage(m)}catch(e){}}
    var player=null,ready=false,queued=null;
    function id(){try{return player.getVideoData().video_id}catch(e){return null}}
    function cfLoad(v,s,e){ if(ready){player.mute();player.loadVideoById({videoId:v,startSeconds:s,endSeconds:e})} else {queued=[v,s,e]} }
    function cfStop(){queued=null;if(ready){try{player.stopVideo()}catch(e){}}}
    function onYouTubeIframeAPIReady(){
      player=new YT.Player('p',{playerVars:{autoplay:1,mute:1,controls:0,disablekb:1,fs:0,rel:0,playsinline:1,iv_load_policy:3,modestbranding:1,origin:'https://www.zeyamustafa.online'},
        events:{onReady:function(e){ready=true;post({ready:1});player.mute();if(queued){cfLoad(queued[0],queued[1],queued[2]);queued=null}},
                onStateChange:function(e){post({state:e.data,muted:player.isMuted(),id:id()})},
                onError:function(e){post({error:e.data,id:id()})}}});
    }
    </script>
    <script src="https://www.youtube.com/iframe_api" onerror="post({scriptError:1})"></script></body></html>
    """
}

private final class WeakPreviewHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
