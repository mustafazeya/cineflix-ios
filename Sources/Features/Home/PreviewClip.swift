import SwiftUI
import WebKit

/// A short muted clip of a title's trailer, played behind the artwork (Home hero, details page). It fades in once the clip is really
/// playing and muted, runs about 20 seconds and fades out. Anything that goes wrong (no trailer, no connection, a refused embed,
/// Low Power Mode) simply leaves the still picture. Turn it off in Settings, Playback.
struct PreviewClip: View {
    let ref: MediaRef
    /// The trailer when the caller already has it (the details page); otherwise it is looked up.
    var key: String?
    /// Only the page that is showing plays (the Home hero has several).
    var active = true
    var delay = 1.6

    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @State private var videoKey: String?
    @State private var playing = false

    static let length = 24
    private static let trailerStart = 6
    private static let giveUp = 20.0

    private var allowed: Bool { settings.previews && active && scenePhase == .active && !ProcessInfo.processInfo.isLowPowerModeEnabled }

    var body: some View {
        ZStack {
            if let videoKey, allowed {
                PreviewWeb(key: videoKey, start: Self.trailerStart, length: Self.length,
                           onPlaying: { withAnimation(.easeIn(duration: 1.0)) { playing = true } },
                           onDone: { stop() })
                    .opacity(playing ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .overlay(alignment: .topLeading) {
                        // A tiny marker for the UI tests: the clip is on screen.
                        if playing { Color.clear.frame(width: 1, height: 1).accessibilityIdentifier("preview-playing") }
                    }
            }
        }
        .task(id: PreviewKey(ref: ref, key: key, allowed: allowed)) { await start() }
    }

    private struct PreviewKey: Hashable { let ref: MediaRef; let key: String?; let allowed: Bool }

    private func stop() {
        withAnimation(.easeOut(duration: 0.7)) { playing = false }
        Task {
            try? await Task.sleep(for: .seconds(0.8))
            videoKey = nil
        }
    }

    private func start() async {
        playing = false
        videoKey = nil
        guard allowed else { return }
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled else { return }
        let found: String?
        if let key { found = key } else { found = await settings.tmdb.trailerKey(ref) }
        guard !Task.isCancelled, let found else { return }
        videoKey = found
        // No playing clip by then: remove it, the picture stays.
        try? await Task.sleep(for: .seconds(Self.giveUp))
        if !Task.isCancelled, !playing { videoKey = nil }
    }
}

private struct PreviewWeb: UIViewRepresentable {
    let key: String
    let start: Int
    let length: Int
    let onPlaying: () -> Void
    let onDone: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPlaying: onPlaying, onDone: onDone) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakPreviewHandler(context.coordinator), name: "preview")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .black
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false
        // The page's address gives the YouTube player a valid origin; without one, embeds fail with error 153.
        web.loadHTMLString(Self.html(key: key, start: start, end: start + length), baseURL: URL(string: "https://www.zeyamustafa.online/"))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.finished = true
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.stopLoading()
        web.pauseAllMediaPlayback()
        web.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let onPlaying: () -> Void
        let onDone: () -> Void
        var finished = false
        private var shown = false
        init(onPlaying: @escaping () -> Void, onDone: @escaping () -> Void) { self.onPlaying = onPlaying; self.onDone = onDone }

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !finished, let body = message.body as? [String: Any] else { return }
            if body["error"] != nil { finished = true; onDone(); return }
            let state = (body["state"] as? NSNumber)?.intValue ?? -2
            // Only a clip that is playing and muted is ever shown.
            // The player flashes its own pause button when it starts, so the clip is shown a few seconds later.
            if state == 1, (body["muted"] as? Bool) == true, !shown {
                shown = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in if self?.finished == false { self?.onPlaying() } }
            }
            if state == 0 { finished = true; onDone() }
        }
    }

    private static func html(key: String, start: Int, end: Int) -> String {
        let safe = key.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}
        /* The video fills the frame whatever its shape (like background-size: cover), a little larger so the player's own
           title strip and logo fall outside it. */
        #p{position:absolute;left:50%;top:50%;width:max(100vw,177.78vh);height:max(56.25vw,100vh);border:0;transform:translate(-50%,-52%) scale(1.15)}</style></head>
        <body><div id="p"></div>
        <script>
        function post(m){try{window.webkit.messageHandlers.preview.postMessage(m)}catch(e){}}
        var player;
        function onYouTubeIframeAPIReady(){
          player=new YT.Player('p',{videoId:'\(safe)',playerVars:{autoplay:1,mute:1,controls:0,disablekb:1,fs:0,rel:0,playsinline:1,iv_load_policy:3,modestbranding:1,start:\(start),end:\(end),origin:'https://www.zeyamustafa.online'},
            events:{onReady:function(e){e.target.mute();e.target.playVideo()},
                    onStateChange:function(e){post({state:e.data,muted:player.isMuted()})},
                    onError:function(e){post({error:e.data})}}});
        }
        </script>
        <script src="https://www.youtube.com/iframe_api"></script></body></html>
        """
    }
}

private final class WeakPreviewHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
