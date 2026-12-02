import XCTest

/// The same shape as the app's SubtitleCue (Sources/Core/Subtitles.swift), which has dependencies a logic test does not need.
nonisolated struct SubtitleCue: Hashable, Sendable {
    let start: Double
    let end: Double
    let text: String
}

/// The automatic alignment must give the same numbers as solve() in the TV app (js/autosync.js).
final class SubtitleAlignTests: XCTestCase {
    private struct Vectors: Decodable {
        struct Window: Decodable { var t0: Double; var sp: String }
        var windows: [Window]
        var files: [String: [[Double]]]
    }

    private func vectors() throws -> (wins: [SpeechWindow], files: [String: [SubtitleCue]]) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "autosync-vectors", withExtension: "json"))
        let v = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        let wins = v.windows.map { SpeechWindow(sp: $0.sp.utf8.map { $0 == 49 ? 1 : 0 }, t0: $0.t0) }
        let files = v.files.mapValues { $0.map { SubtitleCue(start: $0[0], end: $0[1], text: "") } }
        return (wins, files)
    }

    func testRealEpisodeFiles() throws {
        let (wins, files) = try vectors()

        let ion = try XCTUnwrap(SubtitleAlign.solve(wins, files["ION10"]!))
        XCTAssertTrue(ion.ok)
        XCTAssertEqual(ion.ratio, 1)
        XCTAssertEqual(ion.offset, 12.5, accuracy: 0.001)
        XCTAssertEqual(ion.S, 0.617136, accuracy: 0.0001)
        XCTAssertEqual(ion.z, 7.698, accuracy: 0.001)

        let viki = try XCTUnwrap(SubtitleAlign.solve(wins, files["VIKI"]!))
        XCTAssertTrue(viki.ok)
        XCTAssertEqual(viki.ratio, 1)
        XCTAssertEqual(viki.offset, 11.4, accuracy: 0.001)
        XCTAssertEqual(viki.S, 0.526104, accuracy: 0.0001)

        let blu = try XCTUnwrap(SubtitleAlign.solve(wins, files["BluRay"]!))
        XCTAssertFalse(blu.ok)

        // A single window is enough when it is clear: the first one alone gives the same delay.
        let one = try XCTUnwrap(SubtitleAlign.solve([wins[0]], files["ION10"]!))
        XCTAssertEqual(one.offset, 12.5, accuracy: 0.3)
    }

    func testSpeechOfNeedsEnoughVariedSound() {
        XCTAssertNil(SubtitleAlign.speechOf([Double](repeating: 0.05, count: 599)))
        XCTAssertNil(SubtitleAlign.speechOf([Double](repeating: 0.05, count: 800)))
        // 30 bins loud, 30 quiet, repeated: the loud ones are speech.
        let levels = (0..<900).map { ($0 / 30) % 2 == 0 ? 0.08 : 0.001 }
        let sp = SubtitleAlign.speechOf(levels)
        XCTAssertEqual(sp?[15], 1)
        XCTAssertEqual(sp?[45], 0)
    }

    func testListenerClosesAWindowOnSeek() {
        var listener = SpeechListener()
        var tried: [SpeechWindow] = []
        func feed(_ bins: Range<Int>) {
            for b in bins { if let w = listener.add(bin: b, level: (b / 30) % 2 == 0 ? 0.08 : 0.001) { tried.append(w) } }
        }
        feed(2000..<2599)
        XCTAssertTrue(tried.isEmpty)
        feed(2599..<2600)
        XCTAssertEqual(tried.count, 1)
        XCTAssertEqual(tried[0].t0, 200, accuracy: 0.001)
        XCTAssertEqual(tried[0].sp.count, 600)
        // A jump to 10 minutes later closes the window; it had grown past what was tried.
        feed(2600..<2800)
        feed(6000..<6001)
        XCTAssertEqual(tried.count, 2)
        XCTAssertEqual(tried[1].sp.count, 800)
        XCTAssertEqual(listener.first, 6000)
    }
}
