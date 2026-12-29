import SwiftUI
import AVFoundation
import MediaPlayer
import UniformTypeIdentifiers

struct Track: Identifiable, Codable, Equatable {
    let id: UUID
    let title: String
    let bookmarkData: Data
}

enum PlayMode: Int, CaseIterable {
    case sequential = 0
    case repeatOne = 1
    case shuffle = 2
    
    var label: String {
        switch self {
        case .sequential: return "По порядку"
        case .repeatOne: return "Повтор 1 трека"
        case .shuffle: return "Случайные песни"
        }
    }
    
    var iconName: String {
        switch self {
        case .sequential: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }
}

class AudioPlayerManager: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tracks: [Track] = []
    @Published var currentIndex: Int? = nil
    @Published var isPlaying: Bool = false
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
    @Published var playMode: PlayMode = .sequential
    
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private let saveKey = "saved_tracks_v1"
    
    override init() {
        super.init()
        setupAudioSession()
        setupRemoteCommands()
        loadTracks()
    }
    
    private func setupAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Audio session error: \(error)")
        }
    }
    
    func addFiles(urls: [URL]) {
        for url in urls {
            guard url.startAccessingSecurityScopedResource() else { continue }
            defer { url.stopAccessingSecurityScopedResource() }
            
            if let bookmark = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                let title = url.deletingPathExtension().lastPathComponent
                let track = Track(id: UUID(), title: title, bookmarkData: bookmark)
                if !tracks.contains(where: { $0.title == title }) {
                    tracks.append(track)
                }
            }
        }
        saveTracks()
        if currentIndex == nil, !tracks.isEmpty {
            playTrack(at: 0, autoPlay: false)
        }
    }
    
    func removeTrack(at offsets: IndexSet) {
        tracks.remove(atOffsets: offsets)
        saveTracks()
        if tracks.isEmpty {
            stop()
            currentIndex = nil
        }
    }
    
    func playTrack(at index: Int, autoPlay: Bool = true) {
        guard index >= 0 && index < tracks.count else { return }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: tracks[index].bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else { return }
        
        _ = url.startAccessingSecurityScopedResource()
        
        do {
            player = try AVAudioPlayer(contentsOf: url)
            player?.delegate = self
            player?.prepareToPlay()
            currentIndex = index
            duration = player?.duration ?? 0
            currentTime = 0
            updateNowPlayingInfo()
            
            if autoPlay {
                player?.play()
                isPlaying = true
                startTimer()
            } else {
                isPlaying = false
            }
        } catch {
            print("Playback error: \(error)")
        }
    }
    
    func togglePlayPause() {
        guard let player = player else {
            if !tracks.isEmpty { playTrack(at: currentIndex ?? 0, autoPlay: true) }
            return
        }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
        } else {
            player.play()
            isPlaying = true
            startTimer()
        }
        updateNowPlayingInfo()
    }
    
    func stop() {
        player?.stop()
        isPlaying = false
        stopTimer()
    }
    
    func seek(to time: TimeInterval) {
        player?.currentTime = time
        currentTime = time
        updateNowPlayingInfo()
    }
    
    func nextTrack() {
        guard !tracks.isEmpty else { return }
        let current = currentIndex ?? 0
        if playMode == .shuffle && tracks.count > 1 {
            var next = current
            while next == current {
                next = Int.random(in: 0..<tracks.count)
            }
            playTrack(at: next, autoPlay: true)
        } else {
            let next = (current + 1) % tracks.count
            playTrack(at: next, autoPlay: true)
        }
    }
    
    func prevTrack() {
        guard !tracks.isEmpty else { return }
        if (player?.currentTime ?? 0) > 3 {
            seek(to: 0)
            return
        }
        let current = currentIndex ?? 0
        let prev = (current - 1 + tracks.count) % tracks.count
        playTrack(at: prev, autoPlay: true)
    }
    
    func cycleMode() {
        let nextRaw = (playMode.rawValue + 1) % PlayMode.allCases.count
        playMode = PlayMode(rawValue: nextRaw) ?? .sequential
    }
    
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard flag else { return }
        switch playMode {
        case .repeatOne:
            seek(to: 0)
            player.play()
            isPlaying = true
        case .shuffle:
            nextTrack()
        case .sequential:
            if let current = currentIndex, current + 1 < tracks.count {
                playTrack(at: current + 1, autoPlay: true)
            } else {
                isPlaying = false
                stopTimer()
            }
        }
    }
    
    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, let player = self.player else { return }
            self.currentTime = player.currentTime
        }
    }
    
    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
    
    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.togglePlayPause(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.togglePlayPause(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.nextTrack(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.prevTrack(); return .success }
    }
    
    private func updateNowPlayingInfo() {
        guard let idx = currentIndex, idx < tracks.count else { return }
        let info: [String: Any] = [
            MPMediaItemPropertyTitle: tracks[idx].title,
            MPMediaItemPropertyArtist: "Мой Плеер",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    
    private func saveTracks() {
        if let encoded = try? JSONEncoder().encode(tracks) {
            UserDefaults.standard.set(encoded, forKey: saveKey)
        }
    }
    
    private func loadTracks() {
        if let data = UserDefaults.standard.data(forKey: saveKey),
           let decoded = try? JSONDecoder().decode([Track].self, from: data) {
            tracks = decoded
        }
    }
}

struct ContentView: View {
    @StateObject private var manager = AudioPlayerManager()
    @State private var showImporter = false
    
    private let bgMain = Color(red: 0.06, green: 0.07, blue: 0.09)
    private let bgPanel = Color(red: 0.11, green: 0.13, blue: 0.17)
    private let bgCard = Color(red: 0.16, green: 0.19, blue: 0.25)
    private let textIce = Color(red: 0.88, green: 0.94, blue: 1.0)
    private let accentCyan = Color(red: 0.35, green: 0.78, blue: 0.98)
    
    var body: some View {
        NavigationView {
            ZStack {
                bgMain.ignoresSafeArea()
                
                VStack(spacing: 0) {
                    if manager.tracks.isEmpty {
                        Spacer()
                        Text("Нажми + вверху, чтобы добавить музыку из Файлов")
                            .foregroundColor(textIce.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding()
                        Spacer()
                    } else {
                        List {
                            ForEach(Array(manager.tracks.enumerated()), id: \.element.id) { index, track in
                                Button(action: { manager.playTrack(at: index, autoPlay: true) }) {
                                    HStack(spacing: 10) {
                                        Text("\(index + 1). \(track.title)")
                                            .foregroundColor(manager.currentIndex == index ? accentCyan : textIce)
                                            .fontWeight(manager.currentIndex == index ? .bold : .regular)
                                            .lineLimit(1)
                                        Spacer()
                                        if manager.currentIndex == index && manager.isPlaying {
                                            Image(systemName: "waveform")
                                                .foregroundColor(accentCyan)
                                        }
                                    }
                                    .padding(.vertical, 6)
                                }
                                .listRowBackground(manager.currentIndex == index ? bgCard : bgMain)
                                .listRowSeparatorTint(bgCard)
}
.onDelete(perform: manager.removeTrack)
}
.listStyle(.plain)
.scrollContentBackground(.hidden)
}
VStack(spacing: 14) {
Text(manager.currentIndex != nil && manager.currentIndex! < manager.tracks.count ? manager.tracks[manager.currentIndex!].title : "Ничего не играет")
.font(.headline)
.foregroundColor(textIce)
.lineLimit(1)
HStack {
Text(formatTime(manager.currentTime))
.font(.caption.monospacedDigit())
.foregroundColor(textIce.opacity(0.75))
Slider(value: Binding(
get: { manager.currentTime },
set: { manager.seek(to: $0) }
), in: 0...(manager.duration > 0 ? manager.duration : 1))
.tint(accentCyan)
Text(formatTime(manager.duration))
.font(.caption.monospacedDigit())
.foregroundColor(textIce.opacity(0.75))
}
HStack(spacing: 44) {
Button(action: manager.prevTrack) {
Image(systemName: "backward.fill")
.font(.title2)
.foregroundColor(textIce)
}
Button(action: manager.togglePlayPause) {
Image(systemName: manager.isPlaying ? "pause.circle.fill" : "play.circle.fill")
.font(.system(size: 56))
.foregroundColor(accentCyan)
}
Button(action: manager.nextTrack) {
Image(systemName: "forward.fill")
.font(.title2)
.foregroundColor(textIce)
}
}
Button(action: manager.cycleMode) {
HStack(spacing: 8) {
Image(systemName: manager.playMode.iconName)
.font(.body.bold())
Text("Режим: (manager.playMode.label)")
.font(.subheadline.bold())
}
.frame(maxWidth: .infinity)
.padding(.vertical, 12)
.background(bgCard)
.overlay(
RoundedRectangle(cornerRadius: 12)
.stroke(accentCyan.opacity(0.45), lineWidth: 1)
)
.cornerRadius(12)
.foregroundColor(accentCyan)
}
}
.padding()
.background(bgPanel)
}
}
.navigationTitle("Мой Плеер")
.navigationBarTitleDisplayMode(.inline)
.toolbarColorScheme(.dark, for: .navigationBar)
.toolbar {
Button(action: { showImporter = true }) {
Image(systemName: "plus.circle.fill")
.font(.title2)
.foregroundColor(accentCyan)
}
}
.fileImporter(
isPresented: $showImporter,
allowedContentTypes: [.audio],
allowsMultipleSelection: true
) { result in
if case .success(let urls) = result {
manager.addFiles(urls: urls)
}
}
}
.preferredColorScheme(.dark)
}
private func formatTime(_ time: TimeInterval) -> String {
let mins = Int(time) / 60
let secs = Int(time) % 60
return String(format: "%d:%02d", mins, secs)
}
}
@main
struct MyMusicPlayerApp: App {
var body: some Scene {
WindowGroup {
ContentView()
}
}
}
