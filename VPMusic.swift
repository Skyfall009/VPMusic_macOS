import SwiftUI
import AppKit
import AVFoundation
import Combine
import MediaPlayer



private enum VPStyle {
    static let ink = Color(red: 0.14, green: 0.19, blue: 0.24)
    static let muted = Color(red: 0.43, green: 0.49, blue: 0.56)
    static let accent = Color(red: 0.08, green: 0.52, blue: 0.73)
    static let pale = Color(red: 0.91, green: 0.94, blue: 0.96)
    static let border = Color(red: 0.76, green: 0.80, blue: 0.84)
    static let charcoal = Color(red: 0.12, green: 0.17, blue: 0.21)
}

struct MusicTrack: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    let title: String
    let artist: String?
    let album: String?
    var details: String { [artist, album].compactMap { $0 }.joined(separator: " • ") }
    var displayTitle: String { ([title] + [artist, album].compactMap { $0 }).joined(separator: " • ") }

    init(url: URL) {
        self.url = url
        let asset = AVURLAsset(url: url)
        let metadata = asset.commonMetadata
        func tag(_ key: AVMetadataKey) -> String? {
            AVMetadataItem.metadataItems(from: metadata, withKey: key, keySpace: .common)
                .compactMap { $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
        }
        title = tag(.commonKeyTitle) ?? url.lastPathComponent
        artist = tag(.commonKeyArtist)
        album = tag(.commonKeyAlbumName)
    }
    var fileType: String { url.pathExtension.uppercased() }
}

@MainActor
final class MusicPlayer: NSObject, ObservableObject {
    @Published private(set) var tracks: [MusicTrack] = []
    @Published private(set) var folderURL: URL?
    @Published private(set) var includeSubfolders = false
    @Published private(set) var currentIndex: Int?
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published var errorMessage: String?
    @Published var volume: Double = 0.80 {
        didSet {
            engine.mainMixerNode.outputVolume = Float(volume)
            UserDefaults.standard.set(volume, forKey: "VPMusic.volume")
        }
    }
    @Published var eqVisible = false
    @Published private(set) var eqEnabled: Bool = true
    @Published private(set) var eqGains: [Float] = [0, 0, 0, 0, 0]

    static let eqFrequencies: [Float] = [60, 230, 910, 3600, 14000]
    static let eqLabels = ["60", "230", "910", "3.6k", "14k"]
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let equalizer = AVAudioUnitEQ(numberOfBands: 5)
    private var audioFile: AVAudioFile?
    private var playbackOffset: TimeInterval = 0
    private var playbackGeneration = 0
    private var playbackSampleRate: Double = 44100

    private let defaults = UserDefaults.standard
    private static let extensions: Set<String> = ["mp3", "wav", "wave", "m4a", "aif", "aiff", "caf"]

    var currentTrack: MusicTrack? {
        guard let currentIndex, tracks.indices.contains(currentIndex) else { return nil }
        return tracks[currentIndex]
    }

    override init() {
        super.init()
        if defaults.object(forKey: "VPMusic.volume") != nil {
            volume = defaults.double(forKey: "VPMusic.volume")
        }
        configureEQ()
        engine.attach(playerNode)
        engine.attach(equalizer)
        engine.mainMixerNode.outputVolume = Float(volume)
        includeSubfolders = defaults.bool(forKey: "VPMusic.includeSubfolders")
        restoreLastFolder()
        installMediaKeys()
        updateNowPlaying()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose your music folder"
        panel.message = "VPMusic plays MP3, WAV and other common audio files in this folder."
        panel.prompt = "Open Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if let folderURL { panel.directoryURL = folderURL }
        let checkbox = NSButton(checkboxWithTitle: "Include subfolders", target: nil, action: nil)
        checkbox.state = includeSubfolders ? .on : .off
        checkbox.sizeToFit()
        panel.accessoryView = checkbox
        panel.isAccessoryViewDisclosed = true
        if panel.runModal() == .OK, let url = panel.url {
            includeSubfolders = checkbox.state == .on
            defaults.set(includeSubfolders, forKey: "VPMusic.includeSubfolders")
            openFolder(url, remember: true)
        }
    }

    func reloadFolder() {
        guard let folderURL else { return }
        let oldTrack = currentTrack?.url
        let wasPlaying = isPlaying
        openFolder(folderURL, remember: false)
        if let oldTrack,
           let index = tracks.firstIndex(where: { $0.url == oldTrack }) {
            loadTrack(at: index, autoplay: wasPlaying)
        }
    }

    private func restoreLastFolder() {
        var restored: URL?
        if let bookmark = defaults.data(forKey: "VPMusic.folderBookmark") {
            var stale = false
            restored = try? URL(resolvingBookmarkData: bookmark,
                                options: [.withoutUI],
                                relativeTo: nil,
                                bookmarkDataIsStale: &stale)
        }
        if restored == nil, let path = defaults.string(forKey: "VPMusic.folderPath") {
            restored = URL(fileURLWithPath: path, isDirectory: true)
        }
        if let restored, FileManager.default.fileExists(atPath: restored.path) {
            openFolder(restored, remember: true)
        }
    }

    private func openFolder(_ url: URL, remember: Bool) {
        do {
            let files: [URL]
            if includeSubfolders {
                guard let enumerator = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else { throw CocoaError(.fileReadUnknown) }
                files = enumerator.compactMap { $0 as? URL }
            } else {
                files = try FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
            }
            let music = files.filter { file in
                guard Self.extensions.contains(file.pathExtension.lowercased()) else { return false }
                return (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.sorted {
                let comparison = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                return comparison == .orderedSame ? $0.path < $1.path : comparison == .orderedAscending
            }

            stop()
            audioFile = nil
            tracks = music.map { MusicTrack(url: $0) }
            folderURL = url
            currentIndex = nil
            currentTime = 0
            duration = 0

            if remember {
                defaults.set(url.path, forKey: "VPMusic.folderPath")
                if let bookmark = try? url.bookmarkData(options: [],
                                                        includingResourceValuesForKeys: nil,
                                                        relativeTo: nil) {
                    defaults.set(bookmark, forKey: "VPMusic.folderBookmark")
                }
            }

            let rememberedName = defaults.string(forKey: "VPMusic.lastTrack")
            let rememberedPath = defaults.string(forKey: "VPMusic.lastTrackPath")
            let rememberedIndex = tracks.firstIndex { $0.url.path == rememberedPath }
                ?? (rememberedPath == nil ? tracks.firstIndex { $0.url.lastPathComponent == rememberedName } : nil)
            if !tracks.isEmpty {
                loadTrack(at: rememberedIndex ?? 0, autoplay: false)
            }
        } catch {
            errorMessage = "Could not read that folder: \(error.localizedDescription)"
        }
    }

    private func configureEQ() {
        let stored = defaults.array(forKey: "VPMusic.eqGains") as? [Double]
        if let stored, stored.count == Self.eqFrequencies.count {
            eqGains = stored.map { Float(min(12, max(-12, $0))) }
        }
        if defaults.object(forKey: "VPMusic.eqEnabled") != nil {
            eqEnabled = defaults.bool(forKey: "VPMusic.eqEnabled")
        }
        for (index, band) in equalizer.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = Self.eqFrequencies[index]
            band.bandwidth = 1.0
            band.gain = eqGains[index]
            band.bypass = false  // The EQ switch bypasses the entire unit.
        }
        equalizer.bypass = !eqEnabled
    }

    func setEQGain(_ gain: Float, at index: Int) {
        guard eqGains.indices.contains(index) else { return }
        let clamped = min(12, max(-12, gain))
        eqGains[index] = clamped
        equalizer.bands[index].gain = clamped
        defaults.set(eqGains.map(Double.init), forKey: "VPMusic.eqGains")
    }

    func setEQEnabled(_ enabled: Bool) {
        eqEnabled = enabled
        equalizer.bypass = !enabled
        defaults.set(enabled, forKey: "VPMusic.eqEnabled")
    }

    func resetEQ() {
        for index in eqGains.indices { setEQGain(0, at: index) }
    }

    private func configureAudioGraph(for file: AVAudioFile) throws {
        playbackGeneration += 1
        playerNode.stop()
        engine.stop()
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(equalizer)
        engine.connect(playerNode, to: equalizer, format: file.processingFormat)
        engine.connect(equalizer, to: engine.mainMixerNode, format: file.processingFormat)
        engine.mainMixerNode.outputVolume = Float(volume)
        engine.prepare()
        try engine.start()
    }

    // Segments are rescheduled on seeks so playback and the EQ stay in sync.
    private func schedule(from seconds: TimeInterval, resume: Bool) {
        guard let audioFile else { return }
        playbackGeneration += 1
        let generation = playbackGeneration
        playerNode.stop()
        let startFrame = min(audioFile.length, max(0, AVAudioFramePosition(seconds * playbackSampleRate)))
        playbackOffset = Double(startFrame) / playbackSampleRate
        currentTime = playbackOffset
        let remaining = audioFile.length - startFrame
        guard remaining > 0 else {
            isPlaying = false
            updateNowPlaying()
            return
        }
        // AVAudioPlayerNode's segment frame count is UInt32. Files larger than
        // that are handled by scheduling the next segment at completion.
        let count = AVAudioFrameCount(min(remaining, AVAudioFramePosition(UInt32.max)))
        playerNode.scheduleSegment(audioFile, startingFrame: startFrame,
                                   frameCount: count, at: nil,
                                   completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == generation else { return }
                if AVAudioFramePosition(count) < remaining {
                    self.schedule(from: Double(startFrame + AVAudioFramePosition(count)) / self.playbackSampleRate,
                                  resume: true)
                } else {
                    self.next()
                }
            }
        }
        if resume { playerNode.play() }
        isPlaying = resume
        updateNowPlaying()
    }

    func loadTrack(at index: Int, autoplay: Bool = true) {
        guard tracks.indices.contains(index) else { return }
        let track = tracks[index]
        do {
            let file = try AVAudioFile(forReading: track.url)
            try configureAudioGraph(for: file)
            audioFile = file
            playbackSampleRate = file.processingFormat.sampleRate
            duration = playbackSampleRate > 0 ? Double(file.length) / playbackSampleRate : 0
            currentIndex = index
            defaults.set(track.url.lastPathComponent, forKey: "VPMusic.lastTrack")
            defaults.set(track.url.path, forKey: "VPMusic.lastTrackPath")
            schedule(from: 0, resume: autoplay)
        } catch {
            isPlaying = false
            errorMessage = "Can't play \(track.url.lastPathComponent): \(error.localizedDescription)"
            updateNowPlaying()
        }
    }

    func play() {
        if audioFile == nil, !tracks.isEmpty { loadTrack(at: 0, autoplay: false) }
        guard audioFile != nil else { return }
        if currentTime >= duration && duration > 0 {
            schedule(from: 0, resume: true)
        } else {
            if !engine.isRunning {
                do { try engine.start() }
                catch { errorMessage = "Audio could not start: \(error.localizedDescription)"; return }
            }
            playerNode.play()
            isPlaying = true
            updateNowPlaying()
        }
    }

    func pause() {
        refreshPlaybackTime()
        playerNode.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func togglePlayback() { isPlaying ? pause() : play() }

    func stop() {
        playbackGeneration += 1
        playerNode.stop()
        isPlaying = false
        playbackOffset = 0
        currentTime = 0
        updateNowPlaying()
    }

    func next() {
        guard !tracks.isEmpty else { return }
        loadTrack(at: ((currentIndex ?? -1) + 1) % tracks.count)
    }

    func previous() {
        guard !tracks.isEmpty else { return }
        if currentTime > 3.0 { seek(to: 0); return }
        let index = (currentIndex ?? 0) - 1
        loadTrack(at: index < 0 ? tracks.count - 1 : index)
    }

    func seek(to time: Double) {
        guard audioFile != nil, duration > 0 else { return }
        schedule(from: min(max(time, 0), duration), resume: isPlaying)
    }

    func refreshPlaybackTime() {
        guard isPlaying else { return }
        if let render = playerNode.lastRenderTime,
           let playback = playerNode.playerTime(forNodeTime: render) {
            currentTime = min(duration, playbackOffset + Double(playback.sampleTime) / playback.sampleRate)
        }
        if Int(currentTime) % 3 == 0 { updateNowPlaying() }
    }

    // Registers Apple's play/pause, next and previous commands. These are used by
    // the Touch Bar, keyboard media keys and Control Center when macOS routes them
    // to VPMusic. Other active media apps can take priority at the OS level.
    private func installMediaKeys() {
        let commands = MPRemoteCommandCenter.shared()
        commands.playCommand.isEnabled = true
        commands.pauseCommand.isEnabled = true
        commands.togglePlayPauseCommand.isEnabled = true
        commands.nextTrackCommand.isEnabled = true
        commands.previousTrackCommand.isEnabled = true
        commands.changePlaybackPositionCommand.isEnabled = true

        commands.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }
        commands.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        commands.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayback() }
            return .success
        }
        commands.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        commands.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        commands.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let event = event as? MPChangePlaybackPositionCommandEvent {
                let position = event.positionTime
                Task { @MainActor in self?.seek(to: position) }
                return .success
            }
            return .commandFailed
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist ?? "",
            MPMediaItemPropertyAlbumTitle: track.album ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
    }

}


private func clockString(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "0:00" }
    let value = Int(seconds)
    return "\(value / 60):\(String(format: "%02d", value % 60))"
}

private enum DarkUI {
    static let background = Color(red: 0.075, green: 0.075, blue: 0.080)
    static let panel = Color(red: 0.125, green: 0.125, blue: 0.132)
    static let raised = Color(red: 0.165, green: 0.165, blue: 0.175)
    static let divider = Color(red: 0.23, green: 0.23, blue: 0.245)
    static let muted = Color(red: 0.58, green: 0.59, blue: 0.62)
    static let bright = Color(red: 0.95, green: 0.96, blue: 0.97)
    static let blue = Color(red: 0.23, green: 0.49, blue: 0.95)
}

private struct TransportButton: View {
    let icon: String
    let tip: String
    var prominent: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: prominent ? 17 : 15, weight: .semibold))
                .foregroundColor(prominent ? .white : DarkUI.bright)
                .frame(width: prominent ? 42 : 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 7).fill(prominent ? DarkUI.blue : DarkUI.raised))
        }
        .buttonStyle(.plain)
        .help(tip)
    }
}

// Keep AppKit's mouse tracking in the same orientation as the visible track.
private struct EQSlider: NSViewRepresentable {
    @Binding var value: Double

    func makeCoordinator() -> Coordinator { Coordinator($value) }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider(value: value, minValue: -12, maxValue: 12,
                              target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        slider.isVertical = true
        slider.isContinuous = true
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.value = $value
        slider.isEnabled = context.environment.isEnabled
        if slider.floatValue != Float(value) {
            slider.doubleValue = value
        }
    }

    final class Coordinator: NSObject {
        var value: Binding<Double>

        init(_ value: Binding<Double>) { self.value = value }

        @objc func changed(_ slider: NSSlider) {
            value.wrappedValue = slider.doubleValue
        }
    }
}

struct MainView: View {
    @StateObject private var model = MusicPlayer()
    private let ticker = Timer.publish(every: 0.3, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if model.eqVisible {
                Rectangle().fill(DarkUI.divider).frame(height: 1)
                equalizerPanel
            }
            Rectangle().fill(DarkUI.divider).frame(height: 1)
            songHeader
            Rectangle().fill(DarkUI.divider).frame(height: 1)
            if model.tracks.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 33, weight: .ultraLight))
                        .foregroundColor(DarkUI.muted)
                    Text(model.folderURL == nil ? "Open a folder to play music" : "No audio files found")
                        .font(.system(size: 13))
                        .foregroundColor(DarkUI.muted)
                    Button("Open Folder") { model.chooseFolder() }
                        .buttonStyle(.plain)
                        .foregroundColor(DarkUI.blue)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.tracks.enumerated()), id: \.element.id) { index, track in
                                songRow(track: track, index: index)
                                    .id(track.id)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .onAppear {
                        if let selected = model.currentTrack { proxy.scrollTo(selected.id) }
                    }
                }
            }
            Rectangle().fill(DarkUI.divider).frame(height: 1)
            footer
        }
        .background(DarkUI.background)
        .preferredColorScheme(.dark)
        .frame(minWidth: 500, minHeight: 300)
        .onReceive(ticker) { _ in model.refreshPlaybackTime() }
        .alert("VPMusic", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var toolbar: some View {
        VStack(spacing: 11) {
            HStack(spacing: 8) {
                Button { model.chooseFolder() } label: {
                    Label("Open Folder", systemImage: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DarkUI.bright)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 7).fill(DarkUI.raised))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: .command)
                .help("Choose music folder (⌘O)")

                TransportButton(icon: "backward.end.fill", tip: "Previous") { model.previous() }
                    .disabled(model.tracks.isEmpty)
                TransportButton(icon: model.isPlaying ? "pause.fill" : "play.fill",
                                tip: model.isPlaying ? "Pause" : "Play", prominent: true) {
                    model.togglePlayback()
                }
                .disabled(model.tracks.isEmpty)
                TransportButton(icon: "forward.end.fill", tip: "Next") { model.next() }
                    .disabled(model.tracks.isEmpty)

                Spacer(minLength: 10)
                Button { withAnimation(.easeInOut(duration: 0.15)) { model.eqVisible.toggle() } } label: {
                    Text("EQ")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundColor(model.eqVisible ? DarkUI.blue : DarkUI.bright)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 7).fill(DarkUI.raised))
                }
                .buttonStyle(.plain)
                .help("Show or hide equalizer")
                Image(systemName: "speaker.fill")
                    .font(.system(size: 11))
                    .foregroundColor(DarkUI.muted)
                Slider(value: $model.volume, in: 0...1)
                    .tint(DarkUI.blue)
                    .frame(width: 94)
                    .help("Volume")
            }
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.currentTrack?.title ?? "No song selected")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(DarkUI.bright)
                        .lineLimit(1)
                    if let track = model.currentTrack, !track.details.isEmpty {
                        Text(track.details)
                            .font(.system(size: 10))
                            .foregroundColor(DarkUI.muted)
                            .lineLimit(1)
                    }
                }
                .frame(width: 168, alignment: .leading)
                .help(model.currentTrack?.displayTitle ?? "No song selected")
                Text(clockString(model.currentTime))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(DarkUI.muted)
                Slider(value: Binding(
                    get: { model.currentTime },
                    set: { model.seek(to: $0) }
                ), in: 0...max(1, model.duration))
                    .tint(DarkUI.blue)
                    .disabled(model.currentTrack == nil)
                Text(clockString(model.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(DarkUI.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(DarkUI.panel)
    }

    private var equalizerPanel: some View {
        VStack(spacing: 9) {
            HStack(spacing: 10) {
                Text("EQUALIZER")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(1.1)
                    .foregroundColor(DarkUI.muted)
                Toggle("On", isOn: Binding(
                    get: { model.eqEnabled },
                    set: { model.setEQEnabled($0) }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                Spacer()
                Button("Flat") { model.resetEQ() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(DarkUI.blue)
                    .help("Reset all EQ bands to 0 dB")
            }
            HStack(alignment: .center, spacing: 0) {
                Text("+12")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(DarkUI.muted)
                    .frame(width: 26, alignment: .leading)
                ForEach(0..<MusicPlayer.eqFrequencies.count, id: \.self) { index in
                    VStack(spacing: 4) {
                        EQSlider(value: Binding(
                            get: { Double(model.eqGains[index]) },
                            set: { model.setEQGain(Float($0), at: index) }
                        ))
                        .frame(width: 20, height: 100)
                        .frame(width: 44, height: 104)
                        .disabled(!model.eqEnabled)
                        Text(MusicPlayer.eqLabels[index])
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(DarkUI.muted)
                    }
                    .frame(maxWidth: .infinity)
                }
                Text("−12")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(DarkUI.muted)
                    .frame(width: 26, alignment: .trailing)
            }
            .tint(DarkUI.blue)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(DarkUI.panel)
    }

    private var songHeader: some View {
        HStack(spacing: 9) {
            Text("SONGS")
                .font(.system(size: 10, weight: .semibold))
                .tracking(1.2)
                .foregroundColor(DarkUI.muted)
            Text("\(model.tracks.count)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(DarkUI.muted)
            Spacer()
            Text((model.folderURL?.lastPathComponent ?? "No folder") + (model.includeSubfolders && model.folderURL != nil ? " (+ subfolders)" : ""))
                .font(.system(size: 11))
                .foregroundColor(DarkUI.muted)
                .lineLimit(1)
            Button { model.reloadFolder() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
                    .foregroundColor(DarkUI.muted)
            }
            .buttonStyle(.plain)
            .disabled(model.folderURL == nil)
            .help("Refresh folder")
        }
        .padding(.horizontal, 15)
        .frame(height: 37)
        .background(DarkUI.background)
    }

    private func songRow(track: MusicTrack, index: Int) -> some View {
        let active = model.currentIndex == index
        return Button { model.loadTrack(at: index) } label: {
            HStack(spacing: 12) {
                Text(String(format: "%02d", index + 1))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(active ? DarkUI.blue : DarkUI.muted)
                    .frame(width: 28, alignment: .trailing)
                Image(systemName: active && model.isPlaying ? "speaker.wave.2.fill" : "music.note")
                    .font(.system(size: 11))
                    .foregroundColor(active ? DarkUI.blue : DarkUI.muted)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 12, weight: active ? .semibold : .regular))
                        .foregroundColor(DarkUI.bright)
                        .lineLimit(1)
                    if !track.details.isEmpty {
                        Text(track.details)
                            .font(.system(size: 11))
                            .foregroundColor(DarkUI.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(track.fileType)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(DarkUI.muted)
            }
            .padding(.horizontal, 12)
            .frame(height: track.details.isEmpty ? 34 : 48)
            .frame(maxWidth: .infinity)
            .background(active ? DarkUI.blue.opacity(0.19) : (index.isMultiple(of: 2) ? DarkUI.background : DarkUI.panel.opacity(0.50)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(track.displayTitle + "\n" + track.url.path)
    }

    private var footer: some View {
        HStack {
            Circle().fill(model.isPlaying ? DarkUI.blue : DarkUI.muted)
                .frame(width: 6, height: 6)
            Text(model.isPlaying ? "PLAYING" : "READY")
            Spacer()
            Text("VPMusic")
        }
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundColor(DarkUI.muted)
        .padding(.horizontal, 15)
        .frame(height: 28)
        .background(DarkUI.panel)
    }
}

@main
struct VPMusicApp: App {
    var body: some Scene {
        WindowGroup {
            MainView()
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About VPMusic") {
                    let credits = NSMutableAttributedString(string: "Developed by Fryenet\n")
                    let website = NSAttributedString(string: "fryenet.com", attributes: [
                        .link: URL(string: "https://fryenet.com")!
                    ])
                    credits.append(website)
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    credits.addAttributes([
                        .paragraphStyle: paragraph,
                        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
                    ], range: NSRange(location: 0, length: credits.length))
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .applicationName: "VPMusic",
                        .credits: credits
                    ])
                }
            }
            CommandGroup(replacing: .newItem) { }
        }
    }
}
