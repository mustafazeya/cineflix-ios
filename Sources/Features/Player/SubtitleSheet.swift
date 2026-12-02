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

/// Turning subtitles on picks the best file by itself. With subtitles on, the sheet is only for changing the delay, turning them off or
/// choosing another file.
struct SubtitleSheet: View {
    let request: PlaybackRequest
    let controller: SubtitleController
    /// Reads the video's sound, to tell which file fits it and how it is timed.
    let autosync: SubtitleAutoSync
    /// The video's real length in seconds, 0 while unknown.
    var duration: () -> Double = { 0 }

    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var results: [SubtitleResult] = []
    @State private var loading = true
    @State private var message: String?
    @State private var language = "ALL"
    @State private var downloading: String?
    @State private var picking = false
    @State private var firstSearch = true

    private var languages: [String] { SubtitleChooser.languages(settings.subLangs) }

    private var chooser: SubtitleChooser {
        SubtitleChooser(request: request, controller: controller, autosync: autosync, subdlKey: settings.subdlKey, duration: duration)
    }

    /// The file in use is not offered again.
    private var others: [SubtitleResult] {
        results.filter { !(controller.isOn && $0.name == controller.name && $0.lang == controller.lang) }
    }

    var body: some View {
        NavigationStack {
            List {
                if controller.isOn {
                    Section {
                        Text("\(controller.lang) \u{00B7} \(controller.name)").font(.subheadline)
                        HStack(spacing: 8) {
                            Text("Delay \(String(format: "%+.1fs", controller.offset))").foregroundStyle(Theme.text2)
                            Spacer()
                            ForEach([(-5.0, "-5"), (-0.5, "-0.5"), (0.5, "+0.5"), (5.0, "+5")], id: \.0) { d in
                                Button(d.1) { nudge(d.0) }.buttonStyle(.glass).controlSize(.small)
                            }
                        }
                        Button("Turn off", role: .destructive) {
                            controller.clear()
                            SubtitleStore.forget(SubtitleStore.key(request.ref, season: request.season, episode: request.episode))
                            SubtitleStore.setWanted(request, false)
                            dismiss()
                        }
                    }
                }

                Section {
                    if loading || picking {
                        HStack { ProgressView(); Text(picking ? "Finding subtitles..." : "Searching...").foregroundStyle(Theme.dim) }
                    } else if let message {
                        Text(message).foregroundStyle(Theme.dim)
                    }
                    if !picking {
                        ForEach(others) { r in
                            Button { Task { await choose(r) } } label: {
                                HStack(spacing: 12) {
                                    Text(r.lang)
                                        .font(.system(size: 12, weight: .bold)).tracking(0.6)
                                        .frame(minWidth: 34)
                                        .padding(.vertical, 3)
                                        .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                    Text(r.name + (r.hi ? "  (HI)" : "")).font(.subheadline).foregroundStyle(.white).lineLimit(2)
                                    Spacer()
                                    if downloading == r.id { ProgressView() }
                                }
                            }
                            .disabled(downloading != nil)
                            .accessibilityIdentifier("subtitle-result")
                        }
                    }
                } header: {
                    HStack {
                        Text(controller.isOn ? "Other subtitles" : "Subtitles")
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

    /// With subtitles off, and whenever the language is changed, the best file is picked by itself.
    private func search() async {
        let pickNow = firstSearch ? !controller.isOn : true
        firstSearch = false
        loading = true
        message = nil
        results = []
        let langs = language == "ALL" ? languages : [language]
        do {
            results = try await chooser.search(languages: langs)
            if results.isEmpty { message = "No subtitles found." }
        } catch {
            message = error.localizedDescription
        }
        loading = false
        if pickNow, !results.isEmpty { await pick() }
    }

    private func choose(_ r: SubtitleResult) async {
        downloading = r.id
        defer { downloading = nil }
        do {
            let file = try await chooser.download(r)
            chooser.use(file, r, SubtitleSync.verdict(file.cues, duration: duration()))
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }

    /// The best file for the video is put on (see `SubtitleChooser`).
    private func pick() async {
        picking = true
        message = nil
        defer { picking = false }
        switch await chooser.bestMatch(results) {
        case .applied: dismiss()
        case .failed(let note): message = note
        }
    }

    private func nudge(_ delta: Double) {
        controller.nudge(delta)
        SubtitleStore.remember(request, controller)
    }
}
