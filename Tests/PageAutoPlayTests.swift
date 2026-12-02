import XCTest
import WebKit
import UIKit

/// The script that starts a page player by itself, run in a real web view with pages that wait for a tap on their play button.
@MainActor
final class PageAutoPlayTests: XCTestCase {
    private var window: UIWindow?

    private func makeWeb() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsInlineMediaPlayback = true
        let wrapper = "(function(){ if (window.__cfMute === undefined) window.__cfMute = false; \(PageAutoPlay.js)\n setInterval(autoPlay, 250); })();"
        config.userContentController.addUserScript(WKUserScript(source: wrapper, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 480, height: 320), configuration: config)
        // In a visible window, so the web content is a foreground process and may play video.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 480, height: 320))
        window.addSubview(web)
        window.makeKeyAndVisible()
        self.window = window
        return web
    }

    private func load(_ web: WKWebView, _ html: String, base: String = "http://127.0.0.1:8190/") async throws {
        web.loadHTMLString(html, baseURL: URL(string: base))
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(100))
            if !web.isLoading { break }
        }
    }

    private func number(_ web: WKWebView, _ js: String) async -> Double {
        ((try? await web.evaluateJavaScript(js)) as? NSNumber)?.doubleValue ?? -1
    }

    private let buttons = """
    <style>.b { display:block; width:80px; height:40px; background:#444 }</style>
    <div id="hidden" class="vjs-big-play-button b" style="display:none" onclick="clicks.hidden++"></div>
    <div id="replay" class="b" role="button" aria-label="Replay" title="replay" onclick="clicks.replay++"></div>
    <div id="pause" class="plyr__control--overlaid b" aria-label="Pause" onclick="clicks.pause++"></div>
    <div id="tiny" class="big-play-x" style="width:2px;height:2px" onclick="clicks.tiny++"></div>
    <div id="play" class="jw-icon-display b" aria-label="Play" onclick="clicks.play++"></div>
    <script>var clicks = { hidden: 0, replay: 0, pause: 0, tiny: 0, play: 0 };</script>
    """

    func testPressesOnlyAVisiblePlayButton() async throws {
        let web = makeWeb()
        try await load(web, "<html><body>\(buttons)</body></html>")
        // Nothing happens in the first 3 seconds after the page opens.
        try await Task.sleep(for: .seconds(2))
        let v1 = await number(web, "clicks.play")
        XCTAssertEqual(v1, 0)
        try await Task.sleep(for: .seconds(2.5))
        let v2 = await number(web, "clicks.play")
        XCTAssertGreaterThanOrEqual(v2, 1)
        let v3 = await number(web, "clicks.hidden")
        XCTAssertEqual(v3, 0)
        let v4 = await number(web, "clicks.replay")
        XCTAssertEqual(v4, 0)
        let v5 = await number(web, "clicks.pause")
        XCTAssertEqual(v5, 0)
        let v6 = await number(web, "clicks.tiny")
        XCTAssertEqual(v6, 0)
    }

    func testFramesPressTheirOwnButtons() async throws {
        let web = makeWeb()
        let inner = buttons.replacingOccurrences(of: "\"", with: "&quot;")
        try await load(web, "<html><body><iframe id=f srcdoc=\"<html><body>\(inner)</body></html>\" width=300 height=200></iframe></body></html>")
        try await Task.sleep(for: .seconds(4.5))
        let n = await number(web, "document.getElementById('f').contentWindow.clicks.play")
        XCTAssertGreaterThanOrEqual(n, 1)
        let v7 = await number(web, "document.getElementById('f').contentWindow.clicks.replay")
        XCTAssertEqual(v7, 0)
    }

    func testDoesNothingWhilePageIsOutOfSight() async throws {
        let web = makeWeb()
        try await load(web, "<html><body>\(buttons)<script>window.__cfMute = true;</script></body></html>")
        // The wrapper sets __cfMute = false at the start; the page sets it back to true, as the app does for a page out of sight.
        try await Task.sleep(for: .seconds(4.5))
        let v8 = await number(web, "clicks.play")
        XCTAssertEqual(v8, 0)
    }

    /// Needs a real video: serve any mp4 with Range support and set `TEST_RUNNER_CF_PAGE_VIDEO=http://127.0.0.1:8190/video.mp4`.
    func testStopsOncePlayedAndKeepsADeliberatePause() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["CF_PAGE_VIDEO"] != nil, "CF_PAGE_VIDEO is not set")
        let src = env["CF_PAGE_VIDEO"]!
        let web = makeWeb()
        // The page's player refuses play() until its big button is pressed, like a page that wants a tap.
        let html = """
        <html><body>
        <video id="v" src="\(src)" width="320" height="180" muted playsinline></video>
        <div id="big" class="vjs-big-play-button" style="width:80px;height:80px;background:#444" onclick="allowed = true; clicks++; document.getElementById('v').play()"></div>
        <script>
        var allowed = false, clicks = 0, refused = 0;
        var orig = HTMLMediaElement.prototype.play;
        HTMLMediaElement.prototype.play = function () { if (!allowed) { refused++; return Promise.reject(new Error('NotAllowedError')); } return orig.call(this); };
        </script></body></html>
        """
        try await load(web, html)
        var playing = false
        for _ in 0..<60 {
            try await Task.sleep(for: .milliseconds(250))
            if await number(web, "(function(){var v=document.getElementById('v');return !v.paused && v.currentTime > 0.3 ? 1 : 0})()") == 1 { playing = true; break }
        }
        XCTAssertTrue(playing, "the video did not start by itself")
        let v9 = await number(web, "clicks")
        XCTAssertEqual(v9, 1)
        let v10 = await number(web, "refused")
        XCTAssertGreaterThanOrEqual(v10, 1)
        // A pause by the viewer stays.
        _ = try? await web.evaluateJavaScript("document.getElementById('v').pause()")
        try await Task.sleep(for: .seconds(4))
        let v11 = await number(web, "document.getElementById('v').paused ? 1 : 0")
        XCTAssertEqual(v11, 1)
        let v12 = await number(web, "clicks")
        XCTAssertEqual(v12, 1)
    }

    /// A page that starts by itself is left alone: no click and no play() call, even though it has a play button.
    func testLeavesAPageThatStartsByItselfAlone() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["CF_PAGE_VIDEO"] != nil, "CF_PAGE_VIDEO is not set")
        let src = env["CF_PAGE_VIDEO"]!
        let web = makeWeb()
        let html = """
        <html><body>
        <video id="v" src="\(src)" width="320" height="180" muted autoplay playsinline></video>
        <div class="vjs-big-play-button" style="width:80px;height:80px;background:#444" onclick="clicks++"></div>
        <script>
        var clicks = 0, calls = 0;
        var orig = HTMLMediaElement.prototype.play;
        HTMLMediaElement.prototype.play = function () { calls++; return orig.call(this); };
        </script></body></html>
        """
        try await load(web, html)
        try await Task.sleep(for: .seconds(6))
        let v13 = await number(web, "document.getElementById('v').paused ? 1 : 0")
        XCTAssertEqual(v13, 0, "the page's own autoplay did not start")
        let v14 = await number(web, "clicks")
        XCTAssertEqual(v14, 0)
        let v15 = await number(web, "calls")
        XCTAssertEqual(v15, 0)
    }
}
