import Foundation

/// Finds the subtitle file for the video in front of the viewer and puts it on. Used by the subtitle sheet (turning subtitles on, changing
/// the language) and, with the sheet closed, for the next episode of a series that has its subtitles on.
@MainActor
struct SubtitleChooser {
    let request: PlaybackRequest
    let controller: SubtitleController
    let autosync: SubtitleAutoSync
    let subdlKey: String
    /// The video's real length in seconds, 0 while unknown.
    var duration: () -> Double = { 0 }
    /// Runs with nobody asking (the next episode of a series with subtitles): it puts nothing on, and replaces nothing, when subtitles are
    /// on by the time it has a file, or the file was changed meanwhile (a saved choice, one picked by hand).
    var quiet = false

    /// Downloads at most this many files (SubDL limits them per day).
    static let tries = 4

    enum Outcome {
        case applied
        /// Nothing was put on; the message, when there is one, tells why.
        case failed(String?)
    }

    static func languages(_ setting: String) -> [String] {
        let list = setting.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        return list.isEmpty ? ["EN"] : list
    }

    func search(languages: [String]) async throws -> [SubtitleResult] {
        try await SubDL(key: subdlKey).search(request.ref, season: request.season, episode: request.episode, languages: languages, title: request.title)
    }

    func download(_ r: SubtitleResult) async throws -> (text: String, cues: [SubtitleCue]) {
        try await SubDL(key: subdlKey).download(r, season: request.season, episode: request.episode)
    }

    /// A file picked by hand (or by length): the stretch its length asks for, then it is remembered.
    func use(_ file: (text: String, cues: [SubtitleCue]), _ r: SubtitleResult, _ verdict: SubtitleSync.Verdict) {
        var scale = 1.0
        if case .stretch(let k) = verdict { scale = k }
        controller.load(text: file.text, cues: file.cues, name: r.name, lang: r.lang, scale: scale)
        remember()
    }

    /// The file with the speed and delay that fit the video's sound.
    private func useAligned(_ cand: Candidate, _ fit: AlignResult) {
        controller.load(text: cand.file.text, cues: cand.file.cues, name: cand.result.name, lang: cand.result.lang, offset: fit.offset, scale: fit.ratio)
        remember()
    }

    /// Saves the choice with the title, and a series whose subtitles are on keeps them on for its other episodes.
    func remember() {
        SubtitleStore.remember(request, controller)
        SubtitleStore.setWanted(request, true)
    }

    private struct Candidate {
        var file: (text: String, cues: [SubtitleCue])
        var result: SubtitleResult
        var verdict: SubtitleSync.Verdict
        var fit: AlignResult?
    }

    /// Picks the file for the video. Up to 4 results are downloaded in order. When the video's sound can be read, each file is matched
    /// against it and the one that fits best is used with its own delay and speed: files of one episode come from different cuts, and only
    /// one fits the video in front of the viewer. A very clear match is taken at once. Otherwise the first file whose length fits the video
    /// is used, else the first readable one: the viewer can pick another.
    func bestMatch(_ results: [SubtitleResult]) async -> Outcome {
        guard !autosync.choosing else { return .failed(nil) }
        autosync.choosing = true
        defer { autosync.choosing = false }
        let known = duration()
        let generation = controller.generation
        func free() -> Bool { !quiet || (!controller.isOn && controller.generation == generation) }
        var seen: [Candidate] = []
        var spare: Candidate?
        var lastError: Error?
        var limitHit = false
        var soundKnown = true
        // The sound is read while the files download.
        let early = Task { await autosync.windows() }
        for r in results.prefix(Self.tries) {
            if Task.isCancelled { return .failed(nil) }
            do {
                let file = try await download(r)
                let verdict = known > 0 ? SubtitleSync.verdict(file.cues, duration: known) : .ok
                var cand = Candidate(file: file, result: r, verdict: verdict)
                var wins: [SpeechWindow]?
                if soundKnown {
                    var got = await early.value
                    if case .unavailable = got { got = await autosync.windows() }
                    switch got {
                    case .ready(let w): wins = w
                    case .pending: soundKnown = false
                    case .unavailable: break
                    }
                }
                if let wins {
                    let cues = file.cues
                    let extra = autosync.extraRatio(for: cues)
                    cand.fit = await Task.detached(priority: .utility) { SubtitleAlign.solve(wins, cues, extraRatio: extra) }.value
                    if let fit = cand.fit, fit.ok, fit.S >= 0.45, fit.z >= 6 {
                        guard free() else { return .failed(nil) }
                        useAligned(cand, fit)
                        return .applied
                    }
                } else if case .ok = verdict {
                    guard free() else { return .failed(nil) }
                    use(file, r, verdict)
                    return .applied
                } else if case .stretch = verdict {
                    guard free() else { return .failed(nil) }
                    use(file, r, verdict)
                    return .applied
                }
                seen.append(cand)
                if case .tooLong = verdict, spare == nil { spare = cand }
            } catch SubtitleError.limit {
                limitHit = true
                break
            } catch {
                lastError = error
            }
        }
        guard free() else { return .failed(nil) }
        if let best = seen.filter({ $0.fit?.ok == true }).max(by: { $0.fit!.S < $1.fit!.S }), let fit = best.fit {
            useAligned(best, fit)
            return .applied
        }
        if let fits = seen.first(where: { cand in
            switch cand.verdict { case .ok, .stretch: true; default: false }
        }) {
            use(fits.file, fits.result, fits.verdict)
            return .applied
        } else if let spare {
            use(spare.file, spare.result, .ok)
            return .applied
        } else if limitHit {
            return .failed(SubtitleError.limit.localizedDescription)
        } else if let lastError, case SubtitleError.badKey = lastError {
            return .failed(lastError.localizedDescription)
        }
        return .failed("Could not load subtitles. Pick one.")
    }
}
