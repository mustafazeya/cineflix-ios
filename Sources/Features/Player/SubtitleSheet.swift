import SwiftUI

/// Draws the current subtitle line above the player.
struct SubtitleOverlay: View {
    let controller: SubtitleController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            if let line = controller.cue(at: context.date) {
                Text(SubtitleParser.styled(line))
                    .font(.system(size: 19, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 6))
                    .padding(.horizontal, 40)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 92)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

/// Search SubDL for the title being played, pick a subtitle, adjust its delay.
struct SubtitleSheet: View {
    let request: PlaybackRequest
    let controller: SubtitleController
    /// The video's real length in seconds, 0 while unknown.
    var duration: () -> Double = { 0 }

    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var results: [SubtitleResult] = []
    @State private var loading = true
    @State private var message: String?
    @State private var language = "ALL"
    @State private var downloading: String?
    @State private var note: String?
    @State private var trying: Int?

    private var languages: [String] {
        let list = settings.subLangs.uppercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        return list.isEmpty ? ["EN"] : list
    }

    private var storeKey: String { SubtitleStore.key(request.ref, season: request.season, episode: request.episode) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(request.title + (request.subtitle.map { " \u{00B7} \($0)" } ?? ""))
                        .font(.footnote).foregroundStyle(Theme.dim)
                    Text(controller.clockSeen ? "Synced with the video" : "Waiting for the video. Subtitles appear once it plays.")
                        .font(.footnote).foregroundStyle(Theme.dim)
                    if let shown = note ?? (controller.isOn && controller.scale != 1 ? Self.stretchNote : nil) {
                        Text(shown).font(.footnote).foregroundStyle(Theme.dim).accessibilityIdentifier("subtitle-note")
                    }
                }

                if controller.isOn {
                    Section("On") {
                        Text("\(controller.lang) \u{00B7} \(controller.name)").font(.subheadline)
                        HStack(spacing: 8) {
                            Text("Delay").foregroundStyle(Theme.text2)
                            Spacer()
                            ForEach([(-5.0, "-5"), (-0.5, "-0.5"), (0.5, "+0.5"), (5.0, "+5")], id: \.0) { d in
                                Button(d.1) { nudge(d.0) }.buttonStyle(.glass).controlSize(.small)
                            }
                        }
                        LabeledContent("Current delay", value: String(format: "%+.1fs", controller.offset))
                        if controller.clockSeen {
                            Button("Sync to this line") { syncToLine() }
                                .accessibilityIdentifier("subtitle-sync-line")
                        }
                        if controller.scale != 1 {
                            Button("Undo stretch") { setScale(1) }.accessibilityIdentifier("subtitle-undo-stretch")
                        } else if case .stretch(let k) = SubtitleSync.verdict(controller.baseCues, duration: duration()) {
                            Button("Stretch to fit") { setScale(k) }.accessibilityIdentifier("subtitle-stretch")
                        }
                        Button("Turn off", role: .destructive) {
                            controller.clear()
                            SubtitleStore.forget(storeKey)
                            dismiss()
                        }
                    }
                }

                Section {
                    if loading {
                        HStack { ProgressView(); Text("Searching...").foregroundStyle(Theme.dim) }
                    } else if let message {
                        Text(message).foregroundStyle(Theme.dim)
                    }
                    if !results.isEmpty {
                        Button { Task { await bestMatch() } } label: {
                            HStack {
                                Label("Best match", systemImage: "wand.and.stars")
                                Spacer()
                                if let trying { Text("Trying \(trying) of \(Self.bestTries)...").font(.caption).foregroundStyle(Theme.dim); ProgressView() }
                            }
                        }
                        .disabled(downloading != nil || trying != nil)
                        .accessibilityIdentifier("subtitle-best-match")
                    }
                    ForEach(results) { r in
                        Button { Task { await choose(r) } } label: {
                            HStack(spacing: 12) {
                                Text(r.lang)
                                    .font(.system(size: 12, weight: .bold)).tracking(0.6)
                                    .frame(minWidth: 34)
                                    .padding(.vertical, 3)
                                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.name).font(.subheadline).foregroundStyle(.white).lineLimit(2)
                                    let sub = [r.pack ? "Full season zip, episode \(request.episode ?? 0) picked for you" : nil, r.hi ? "Hearing impaired" : nil, r.author.isEmpty ? nil : r.author].compactMap { $0 }.joined(separator: " \u{00B7} ")
                                    if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(Theme.dim) }
                                }
                                Spacer()
                                if downloading == r.id { ProgressView() }
                            }
                        }
                        .disabled(downloading != nil || trying != nil)
                        .accessibilityIdentifier("subtitle-result")
                    }
                } header: {
                    HStack {
                        Text("Results")
                        Spacer()
                        if languages.count > 1 {
                            Menu {
                                Picker("Language", selection: $language) {
                                    Text("All: " + languages.joined(separator: ", ")).tag("ALL")
                                    ForEach(languages, id: \.self) { Text($0).tag($0) }
                                }
                            } label: {
                                Label(language == "ALL" ? languages.joined(separator: ", ") : language, systemImage: "globe")
                                    .font(.footnote)
                            }
                        } else {
                            Label(languages[0], systemImage: "globe").font(.footnote).foregroundStyle(Theme.dim)
                        }
                    }
                }
            }
            .navigationTitle("Subtitles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: language) { await search() }
        }
        .presentationDetents([.medium, .large])
    }

    private func search() async {
        loading = true
        message = nil
        results = []
        let langs = language == "ALL" ? languages : [language]
        do {
            results = try await SubDL(key: settings.subdlKey).search(request.ref, season: request.season, episode: request.episode, languages: langs, title: request.title)
            if results.isEmpty { message = "No subtitles found for this title in \(langs.joined(separator: ", "))." }
        } catch {
            message = error.localizedDescription
        }
        loading = false
    }

    private static let bestTries = 4
    private static let stretchNote = "Timing stretched to fit the video length"

    private func apply(_ file: (text: String, cues: [SubtitleCue]), _ r: SubtitleResult, verdict: SubtitleSync.Verdict) -> String? {
        var scale = 1.0
        var shown: String?
        switch verdict {
        case .ok: break
        case .stretch(let k): scale = k; shown = Self.stretchNote
        case .tooLong(let excess):
            shown = "This file runs \(max(1, Int((excess / 60).rounded()))) min longer than the video, so its timing may be off. Try another."
        case .tooShort: shown = "This file looks incomplete for this video. Try another."
        }
        controller.load(text: file.text, cues: file.cues, name: r.name, lang: r.lang, scale: scale)
        persist()
        note = shown
        return shown
    }

    private func choose(_ r: SubtitleResult) async {
        downloading = r.id
        defer { downloading = nil }
        do {
            let file = try await SubDL(key: settings.subdlKey).download(r, season: request.season, episode: request.episode)
            if apply(file, r, verdict: SubtitleSync.verdict(file.cues, duration: duration())) == nil { dismiss() }
        } catch {
            message = error.localizedDescription
        }
    }

    /// Tries the first few results in order and applies the first whose length fits the video. At most 4 downloads per tap.
    private func bestMatch() async {
        message = nil
        note = nil
        defer { trying = nil }
        let known = duration()
        var lastError: Error?
        for (i, r) in results.prefix(Self.bestTries).enumerated() {
            trying = i + 1
            do {
                let file = try await SubDL(key: settings.subdlKey).download(r, season: request.season, episode: request.episode)
                let verdict = known > 0 ? SubtitleSync.verdict(file.cues, duration: known) : .ok
                switch verdict {
                case .ok, .stretch:
                    if apply(file, r, verdict: verdict) == nil { dismiss() }
                    return
                case .tooLong, .tooShort: break
                }
            } catch SubtitleError.limit {
                message = SubtitleError.limit.localizedDescription
                return
            } catch {
                lastError = error
            }
        }
        if let lastError, !results.isEmpty, case SubtitleError.badKey = lastError {
            message = lastError.localizedDescription
        } else {
            message = "None of the first \(Self.bestTries) files fit this video's length. Pick one from the list."
        }
    }

    private func syncToLine() {
        if let o = SubtitleSync.lineOffset(cues: controller.cues, position: controller.livePosition(), offset: controller.offset) {
            controller.setOffset(o)
            persist()
            note = nil
        } else {
            note = "No subtitle line is close to this moment."
        }
    }

    private func setScale(_ k: Double) {
        controller.setScale(k)
        persist()
        note = nil
    }

    private func persist() {
        SubtitleStore.save(storeKey, SavedSubtitle(name: controller.name, lang: controller.lang, text: controller.text,
                                                   offset: controller.offset, at: Date(), scale: controller.scale))
    }

    private func nudge(_ delta: Double) {
        controller.nudge(delta)
        persist()
    }
}
