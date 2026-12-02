import XCTest

/// The container readers (Matroska/WebM, MPEG-TS, FLV, AVI) and the file-head detection. The pure checks always run. The integration
/// test reads real files over HTTP and only runs when `CF_MEDIA_BASE` points to a server with them (see below).
final class ContainerAudioTests: XCTestCase {
    func testKindIsChosenByTheFirstBytes() {
        func head(_ bytes: [UInt8]) -> [UInt8] { bytes + [UInt8](repeating: 0, count: 400 - bytes.count) }
        XCTAssertEqual(ContainerSniffer.kind(of: head([0, 0, 0, 0x20] + Array("ftypisom".utf8))), .mp4)
        XCTAssertEqual(ContainerSniffer.kind(of: head([0x1A, 0x45, 0xDF, 0xA3])), .matroska)
        var ts = [UInt8](repeating: 0, count: 400)
        for i in stride(from: 0, to: 400, by: 188) { ts[i] = 0x47 }
        XCTAssertEqual(ContainerSniffer.kind(of: ts), .transportStream)
        XCTAssertEqual(ContainerSniffer.kind(of: head(Array("FLV".utf8) + [1])), .flv)
        XCTAssertEqual(ContainerSniffer.kind(of: head(Array("RIFF".utf8) + [0, 0, 0, 0] + Array("AVI LIST".utf8))), .avi)
        XCTAssertEqual(ContainerSniffer.kind(of: head(Array("#EXTM3U\n".utf8))), .playlist)
        XCTAssertEqual(ContainerSniffer.kind(of: head([0x30, 0x26, 0xB2, 0x75])), .unsupported)
        XCTAssertEqual(ContainerSniffer.kind(of: head(Array("ID3".utf8))), .other)
    }

    func testAdtsHeaderMatchesTheTVApp() throws {
        // AAC-LC, 22050 Hz, mono: ASC 0x13 0x88. adts() of js/mp4audio.js in the TV app gives the same 7 bytes for a 100 byte frame.
        let cfg = try XCTUnwrap(AACConfig(asc: [0x13, 0x88]))
        XCTAssertEqual(cfg.objectType, 2)
        XCTAssertEqual(cfg.freqIndex, 7)
        XCTAssertEqual(cfg.channelConfig, 1)
        XCTAssertEqual(cfg.adts(100), [0xff, 0xf1, 0x5c, 0x40, 0x0d, 0x7f, 0xfc])
        XCTAssertNil(AACConfig(asc: [0x13]))
    }

    func testOpusPacketLength() {
        XCTAssertEqual(AudioDecode.opusFrames([0xF8, 1, 2]), 960)       // CELT 20 ms, one frame
        XCTAssertEqual(AudioDecode.opusFrames([0xF9, 1, 2]), 1920)      // two frames
        XCTAssertEqual(AudioDecode.opusFrames([0x08, 1]), 960)          // SILK 20 ms
        XCTAssertNil(AudioDecode.opusCAF(channels: 1, packets: [[0xF8, 1], [0xF0, 1]]))   // different lengths are refused
        XCTAssertNotNil(AudioDecode.opusCAF(channels: 1, packets: [[0xF8, 1], [0xF8, 2]]))
    }

    // MARK: Real files

    /// Serve the long samples (11 minute videos with speech) with Range support and run, for example:
    /// `TEST_RUNNER_CF_MEDIA_BASE=http://127.0.0.1:8085/long/ TEST_RUNNER_CF_CUES=/tmp/as/cues2.json xcodebuild ... test`.
    /// The cues are the lines of the speech in the files. Expected: the unshifted lines fit at +0.1 to +0.2 s, a copy shifted by 9 s at +9.
    func testRealFilesAreAligned() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["CF_MEDIA_BASE"] != nil, "CF_MEDIA_BASE is not set")
        let base = try XCTUnwrap(env["CF_MEDIA_BASE"].flatMap(URL.init(string:)))
        let cuesPath = env["CF_CUES"] ?? "/tmp/as/cues2.json"
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: cuesPath))) as? [[String: Any]])
        let cues = raw.map { SubtitleCue(start: ($0["start"] as! NSNumber).doubleValue, end: ($0["end"] as! NSNumber).doubleValue, text: "") }
        let shifted = cues.map { SubtitleCue(start: $0.start + 9, end: $0.end + 9, text: "") }

        let readable = ["mp4_aac.mp4", "mov_aac.mov", "mp4_ac3.mp4", "mkv_aac.mkv", "mkv_flac.mkv", "mkv_opus.mkv", "webm_opus.webm",
                        "ts_aac.ts", "ts_mp3.ts", "flv_aac.flv", "flv_mp3.flv", "avi_aac.avi", "avi_mp3.avi"]
        for name in readable {
            let counter = HTTPRanges.ByteCounter()
            let source = AudioSource(url: URL(string: name, relativeTo: base)!, headers: ["Referer": "https://example.test/"])
            let wins = await AudioWindows.read(source, bytes: counter)
            let w = try XCTUnwrap(wins, "\(name) could not be read")
            XCTAssertEqual(w.count, 3, name)
            let a = try XCTUnwrap(SubtitleAlign.solve(w, cues))
            XCTAssertTrue(a.ok, name)
            XCTAssertEqual(a.ratio, 1, name)
            XCTAssertEqual(a.offset, 0.15, accuracy: 0.1 + 0.0001, name)
            let b = try XCTUnwrap(SubtitleAlign.solve(w, shifted))
            XCTAssertEqual(b.offset, 9.15, accuracy: 0.1 + 0.0001, name)
            // Only the sound of the windows is fetched, not the whole file.
            XCTAssertLessThan(counter.total, 30 * 1024 * 1024, name)
        }

        // Cannot be decoded here (Vorbis), and playlists: not readable, the player is listened to instead.
        for name in ["mkv_vorbis.mkv", "hls_ts/index.m3u8", "hls_master/master.m3u8"] {
            let none = await AudioWindows.read(AudioSource(url: URL(string: name, relativeTo: base)!))
            XCTAssertNil(none, name)
        }
    }
}
