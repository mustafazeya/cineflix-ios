import WebKit

/// Keeps pop-ups and ads out of a server's player page.
///
/// - Pop-ups: `window.open` and links that open a new window do nothing. `window.open` still hands back a window that is already closed,
///   because many players refuse to play when it returns nothing (the TV app does the same).
/// - Redirects: once the page has loaded, it cannot send the whole player to another site (ads often do this from a hidden frame).
/// - Ads: requests to well-known ad networks are blocked before they leave the phone, in every frame.
enum AdBlock {
    /// Runs in every frame, before the page's own scripts.
    static let popupScript = """
    (function () {
      var closed = { closed: true, close: function () {}, focus: function () {}, blur: function () {}, postMessage: function () {}, document: null, location: { href: 'about:blank' } };
      try { Object.defineProperty(window, 'open', { value: function () { return closed; }, writable: false, configurable: false }); } catch (e) { window.open = function () { return closed; }; }
      document.addEventListener('click', function (e) {
        var a = e.target && e.target.closest ? e.target.closest('a[target]') : null;
        if (a && /^_(blank|new)$/i.test(a.target)) { e.preventDefault(); e.stopImmediatePropagation(); }
      }, true);
    })();
    """

    /// Ad and pop-up networks. A request to these hosts, or to anything under them, is blocked.
    private static let hosts = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "adservice.google.com", "2mdn.net", "adnxs.com",
        "amazon-adsystem.com", "criteo.com", "criteo.net", "taboola.com", "outbrain.com", "revcontent.com", "mgid.com", "adskeeper.com",
        "popads.net", "popcash.net", "propellerads.com", "propellerclick.com", "onclickads.net", "onclickmega.com", "onclkds.com",
        "adsterra.com", "highperformanceformat.com", "profitablecpmrate.com", "effectiveratecpm.com", "exoclick.com", "exosrv.com",
        "juicyads.com", "clickadu.com", "hilltopads.net", "hilltopads.com", "trafficjunky.net", "adcash.com", "richads.com", "a-ads.com",
        "ad-maven.com", "admaven.com", "monetag.com", "bidgear.com", "pushails.com", "pushwhy.com", "adspyglass.com", "adk2.com",
        "trafficstars.com", "tsyndicate.com", "adxpansion.com", "popunderjs.com", "ero-advertising.com", "plugrush.com", "adsco.re",
        "betteradsystem.com", "bebi.com", "ntvpforever.com", "yllix.com", "zeroredirect1.com", "acscdn.com", "pubfuture-ad.com"
    ]

    private static var rules: String {
        let entries = hosts.map { host -> String in
            let escaped = host.replacingOccurrences(of: ".", with: "\\\\.")
            return "{\"trigger\":{\"url-filter\":\"^https?://([^/:]+\\\\.)?\(escaped)[:/]\"},\"action\":{\"type\":\"block\"}}"
        }
        return "[" + entries.joined(separator: ",") + "]"
    }

    private static var compiled: WKContentRuleList?

    /// Adds the block list to a web view's content controller, compiling it the first time. `then` runs once the list is in place.
    @MainActor
    static func install(in controller: WKUserContentController, then: @escaping () -> Void) {
        if let compiled { controller.add(compiled); then(); return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "cineflix-ads", encodedContentRuleList: rules) { list, _ in
            DispatchQueue.main.async {
                if let list { compiled = list; controller.add(list) }
                then()
            }
        }
    }

    /// Compiles the list ahead of time so a page does not wait for it.
    @MainActor
    static func warm() { install(in: WKUserContentController()) {} }

    /// True when a main-frame navigation to `url` would take the player to a different site than `page`.
    static func leavesSite(_ url: URL, from page: URL) -> Bool {
        guard let a = url.host()?.lowercased(), let b = page.host()?.lowercased() else { return false }
        func site(_ h: String) -> String { h.split(separator: ".").suffix(2).joined(separator: ".") }
        return site(a) != site(b)
    }
}
