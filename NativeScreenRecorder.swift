// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 16bryxn
import SwiftUI
import ScreenCaptureKit
import AVFoundation
import AVKit
import AppKit
import UniformTypeIdentifiers

@main
struct NativeScreenRecorderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            Unsized { RecorderView(recorder: appDelegate.recorder) }
                .frame(minWidth: 430, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
        }
        .defaultSize(width: 430, height: 339)
        .windowResizability(.contentMinSize)   // the window's height is set by WindowFit alone (top edge pinned)
    }
}

/// Unsaved recordings never stay on the Mac: quitting asks first, then clears the holder.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let recorder = Recorder()

    /// The dev snapshot (--snapshot out.png sample.mp4): it never touches the holder (your real recordings).
    var snapshotting: Bool { CommandLine.arguments.contains("--snapshot") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--snapshot"), i + 2 < a.count else {
            Holder.clearLeftovers()   // anything left from a crash or force quit
            return
        }
        // dev: draws a sample recording's card from a temporary copy, then quits (the holder is left alone)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("nsr-snapshot", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let copy = tmp.appendingPathComponent("Screen Recording 2026-12-29 19.14.49.mp4")
        try? FileManager.default.removeItem(at: copy)
        try? FileManager.default.copyItem(at: URL(fileURLWithPath: a[i + 2]), to: copy)
        recorder.clips = [Clip(url: copy)]
        Task {
            try? await Task.sleep(for: .seconds(2))
            let r = ImageRenderer(content: ClipCard(clip: recorder.clips[0], recorder: recorder).frame(width: 374).padding(28).background(Color(nsColor: .windowBackgroundColor)))
            r.scale = 2
            if let img = r.nsImage, let t = img.tiffRepresentation, let rep = NSBitmapImageRep(data: t),
               let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: a[i + 1])) }
            exit(0)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let unsaved = recorder.clips.filter { !$0.saved }.count
        guard unsaved > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = unsaved == 1 ? "You have an unsaved recording" : "You have \(unsaved) unsaved recordings"
        alert.informativeText = "If you quit now, they're deleted. Save them first to keep them."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit and Delete")
        alert.buttons[1].hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !snapshotting { Holder.clearLeftovers() }
    }
}

/// Where recordings wait until you save them (inside the app's caches, not your folders).
enum Holder {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        // a plain, readable spot, so a dragged recording's path reads cleanly:
        // ~/Library/Caches/Native Screen Recorder/Recordings/Screen Recording ….mp4
        let d = base.appendingPathComponent("Native Screen Recorder/Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    static func clearLeftovers() {
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
    }

    static var movies: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
    }
}

/// One finished recording in the holder.
@MainActor
final class Clip: ObservableObject, Identifiable {
    let id = UUID()
    /// The file right now: in the holder until saved, then wherever you saved it.
    @Published var url: URL
    @Published var name: String
    @Published var saved = false
    @Published var thumbnail: NSImage?
    @Published var duration: Double = 0

    init(url: URL) {
        self.url = url
        self.name = url.deletingPathExtension().lastPathComponent
        Task { await loadPreview() }
    }

    func loadPreview() async {
        let asset = AVURLAsset(url: url)
        if let d = try? await asset.load(.duration) { duration = d.seconds }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 480, height: 480)
        let at = CMTime(seconds: min(1, max(0, duration / 2)), preferredTimescale: 600)
        if let (cg, _) = try? await gen.image(at: at) {
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            withAnimation(.easeOut(duration: 0.35)) { thumbnail = img }
        }
    }

    /// Rename it. In the holder the file itself is renamed, so a drag or share carries the new name.
    func rename(to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        guard !clean.isEmpty else { name = url.deletingPathExtension().lastPathComponent; return }
        name = clean
        let target = url.deletingLastPathComponent().appendingPathComponent(clean).appendingPathExtension(url.pathExtension)
        guard target != url, !FileManager.default.fileExists(atPath: target.path) else { return }
        if (try? FileManager.default.moveItem(at: url, to: target)) != nil { url = target }
    }
}

@MainActor
final class Recorder: NSObject, ObservableObject, SCRecordingOutputDelegate {
    @Published var isRecording = false
    @Published var status = "Ready"
    /// Finished recordings, newest first.
    @Published var clips: [Clip] = []

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var recordingFile: URL?

    func start() {
        guard !isRecording else { return }

        Task {
            do {
                status = "Requesting screen permission…"

                let content = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: true
                )

                guard let display = content.displays.first else {
                    throw RecorderError.noDisplay
                }

                let filter = SCContentFilter(
                    display: display,
                    excludingApplications: [],
                    exceptingWindows: []
                )

                let config = SCStreamConfiguration()

                // 60 FPS screen capture.
                config.width = display.width
                config.height = display.height
                config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
                config.queueDepth = 5

                // Direct macOS system-audio capture — no BlackHole.
                config.capturesAudio = true
                config.sampleRate = 48_000
                config.channelCount = 2

                // Don't capture audio generated by this recorder itself.
                config.excludesCurrentProcessAudio = true

                // SDR output.
                config.captureDynamicRange = .SDR

                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
                let name = "Screen Recording \(formatter.string(from: Date())).mp4"
                // into the holder: nothing lands in your folders until you press Save
                let outputURL = Holder.dir.appendingPathComponent(name)

                let outputConfig = SCRecordingOutputConfiguration()
                outputConfig.outputURL = outputURL
                outputConfig.outputFileType = .mp4
                outputConfig.videoCodecType = .h264

                let recording = SCRecordingOutput(
                    configuration: outputConfig,
                    delegate: self
                )

                let newStream = SCStream(
                    filter: filter,
                    configuration: config,
                    delegate: nil
                )

                try newStream.addRecordingOutput(recording)
                self.stream = newStream
                self.recordingOutput = recording
                self.recordingFile = outputURL

                status = "Starting…"
                try await newStream.startCapture()

                isRecording = true
                status = "Recording system audio + screen"

            } catch {
                status = "Error: \(error.localizedDescription)"
                isRecording = false
                stream = nil
                recordingOutput = nil
                recordingFile = nil
            }
        }
    }

    func stop() {
        guard let stream else { return }

        Task {
            status = "Finishing file…"

            do {
                try await stream.stopCapture()
            } catch {
                status = "Stop error: \(error.localizedDescription)"
            }

            self.stream = nil
            self.recordingOutput = nil
            self.isRecording = false
            // the file is finished when the recording output says so (recordingOutputDidFinishRecording);
            // if that never comes, take it anyway after a few seconds
            try? await Task.sleep(for: .seconds(3))
            self.finish()
        }
    }

    /// The file is done: it goes in the holder (once, whichever of stop / the delegate gets here first).
    private func finish() {
        guard let file = recordingFile else { return }
        recordingFile = nil
        guard FileManager.default.fileExists(atPath: file.path) else {
            status = "The recording didn't save"
            return
        }
        withAnimation(.smooth(duration: 0.4)) { clips.insert(Clip(url: file), at: 0) }
        status = "Done: save it to keep it"
    }

    /// Save a recording: a save panel that starts in Movies (or wherever you choose), with its name.
    func save(_ clip: Clip) {
        let panel = NSSavePanel()
        panel.directoryURL = Holder.movies
        panel.nameFieldStringValue = clip.name + "." + clip.url.pathExtension
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.title = "Save Recording"
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                _ = try FileManager.default.replaceItemAt(dest, withItemAt: clip.url)
            } else {
                try FileManager.default.moveItem(at: clip.url, to: dest)
            }
            clip.url = dest
            clip.name = dest.deletingPathExtension().lastPathComponent
            clip.saved = true
            status = "Saved: \(dest.lastPathComponent)"
        } catch {
            status = "Couldn't save: \(error.localizedDescription)"
        }
    }

    /// Apply an edit (trim and/or drop the audio). Writes a new file in the holder and swaps it in:
    /// an unsaved recording's old file is replaced; a saved one is left untouched where you saved it, and the
    /// edited version waits here, unsaved, until you save it.
    func applyEdit(_ clip: Clip, range: CMTimeRange, removeAudio: Bool) async throws {
        let src = AVURLAsset(url: clip.url)
        let comp = AVMutableComposition()
        for type in removeAudio ? [AVMediaType.video] : [.video, .audio] {
            for t in try await src.loadTracks(withMediaType: type) {
                guard let ct = comp.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try ct.insertTimeRange(range, of: t, at: .zero)
                ct.preferredTransform = try await t.load(.preferredTransform)
            }
        }
        guard let export = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetPassthrough) else {
            throw RecorderError.cantEdit
        }
        let base = clip.saved ? clip.name + " (edited)" : clip.name
        let out = Holder.dir.appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        try await export.export(to: out, as: .mp4)
        var final = Holder.dir.appendingPathComponent(base).appendingPathExtension("mp4")
        if !clip.saved { try? FileManager.default.removeItem(at: clip.url) }   // its old file, in the holder
        var n = 2
        while FileManager.default.fileExists(atPath: final.path) {
            final = Holder.dir.appendingPathComponent("\(base) \(n)").appendingPathExtension("mp4"); n += 1
        }
        try FileManager.default.moveItem(at: out, to: final)
        clip.url = final
        clip.name = final.deletingPathExtension().lastPathComponent
        clip.saved = false
        clip.duration = 0
        await clip.loadPreview()
        status = "Edited: save it to keep it"
    }

    /// Take it out of the holder, no questions. An unsaved one goes to the Trash (so a slip can be undone
    /// from there); a saved one stays where you saved it.
    func remove(_ clip: Clip) {
        if !clip.saved {
            try? FileManager.default.trashItem(at: clip.url, resultingItemURL: nil)
        }
        withAnimation(.smooth(duration: 0.3)) { clips.removeAll { $0.id == clip.id } }
        if clips.isEmpty, !isRecording { status = "Ready" }
    }

    nonisolated func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            self.status = "Recording system audio + screen"
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            self.isRecording = false
            self.finish()
        }
    }

    nonisolated func recordingOutput(
        _ recordingOutput: SCRecordingOutput,
        didFailWithError error: any Error
    ) {
        Task { @MainActor in
            self.isRecording = false
            self.status = "Recording error: \(error.localizedDescription)"
            self.stream = nil
            self.recordingOutput = nil
        }
    }

    enum RecorderError: LocalizedError {
        case noDisplay, cantEdit

        var errorDescription: String? {
            switch self {
            case .noDisplay:
                return "No display was found."
            case .cantEdit:
                return "This recording can't be edited."
            }
        }
    }
}

struct RecorderView: View {
    @ObservedObject var recorder: Recorder

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: recorder.isRecording
                  ? "record.circle.fill"
                  : "rectangle.dashed.badge.record")
                .font(.system(size: 42))
                .foregroundStyle(recorder.isRecording ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                .contentTransition(.opacity)   // a quiet crossfade, no bounce
                .frame(width: 56, height: 50)   // both symbols in the same box: nothing below it moves

            Text("Native Screen Recorder")
                .font(.title2.bold())

            Text("ScreenCaptureKit • Direct system audio")
                .foregroundStyle(.secondary)

            // one steady row: the words morph from one status to the next instead of jumping,
            // and the row keeps its place so nothing around it shifts
            HStack(spacing: 10) {
                Circle()
                    .fill(recorder.isRecording ? Color.red : Color.gray)
                    .frame(width: 10, height: 10)

                // a fixed slot; each message fades in on the spot where the last one fades out (nothing slides,
                // nothing morphs), so longer or shorter words never move anything
                ZStack(alignment: .leading) {
                    Text(shownStatus)
                        .font(.callout)
                        .lineLimit(1)
                        .id(shownStatus)
                        .transition(.opacity)
                }
                .frame(width: 230, height: 20, alignment: .leading)
                .clipped()
            }
            .frame(height: 20)
            .onChange(of: recorder.status) { _, new in showStatus(new) }
            .onAppear { shownStatus = recorder.status }

            Button {
                if recorder.isRecording {
                    recorder.stop()
                } else {
                    recorder.start()
                }
            } label: {
                // both labels always laid out in the same spot; only their opacity changes, so the text can't shift
                ZStack {
                    Text("Start Recording").opacity(recorder.isRecording ? 0 : 1)
                    Text("Stop Recording").opacity(recorder.isRecording ? 1 : 0)
                }
                .frame(width: 150)
                .animation(.easeInOut(duration: 0.25), value: recorder.isRecording)
            }
            .buttonStyle(.borderedProminent)
            .tint(recorder.isRecording ? .red : .accentColor)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: [])

            if !recorder.clips.isEmpty {
                // sized to its cards (up to three, then it scrolls), so the window opens tall enough to show them
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(recorder.clips) { clip in
                            ClipCard(clip: clip, recorder: recorder)
                                .transition(.asymmetric(
                                    insertion: .opacity,
                                    removal: .opacity))
                        }
                    }
                }
                .frame(height: CGFloat(min(recorder.clips.count, 3)) * (ClipCard.height + 8) - 8)
            }

            Text("Captures the entire main display at 60 FPS with stereo system audio. Recordings wait here until you save them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
        }
        .padding(28)
        .frame(width: 430)
        .fixedSize(horizontal: false, vertical: true)
        // the window follows the content's height, growing and shrinking downward from a pinned top edge,
        // so the button and everything above it stay exactly where they are
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { WindowFit.want($0) }
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .animation(.smooth(duration: 0.4), value: recorder.clips.count)
        .animation(.smooth(duration: 0.35), value: recorder.isRecording)
    }

    /// The status as shown. Quick steps in a row ("Requesting…", "Starting…", "Recording…") are paced so
    /// each one is readable and they glide from one to the next instead of flickering.
    @State private var shownStatus = ""
    @State private var lastShown = Date.distantPast
    @State private var pending: String?

    private func showStatus(_ s: String) {
        let wait = 0.45 - Date().timeIntervalSince(lastShown)
        if wait <= 0 {
            withAnimation(.easeInOut(duration: 0.25)) { shownStatus = s }
            lastShown = Date()
        } else {
            let first = pending == nil
            pending = s
            guard first else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(wait))
                if let p = pending { pending = nil; withAnimation(.easeInOut(duration: 0.25)) { shownStatus = p }; lastShown = Date() }
            }
        }
    }
}

/// A finished recording: drag the thumbnail anywhere, share it, rename it, save it, or remove it.
struct ClipCard: View {
    @ObservedObject var clip: Clip
    let recorder: Recorder
    @State private var editing = ""
    @FocusState private var nameFocused: Bool
    @State private var hovering = false
    @State private var showEditor = false
    static let height: CGFloat = 92

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            thumb
                // an AppKit drag of the file's URL: the drop gets the real file and its clean path
                // (SwiftUI's onDrag hands over a temporary copy in its own cache instead)
                .overlay(FileDragSource(url: clip.url, image: clip.thumbnail))
                .help("Drag the recording anywhere")

            VStack(alignment: .leading, spacing: 5) {
                TextField("Name", text: $editing)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .focused($nameFocused)
                    .onSubmit { clip.rename(to: editing); editing = clip.name }
                    .onChange(of: nameFocused) { _, focused in
                        if !focused { clip.rename(to: editing); editing = clip.name }
                    }

                if clip.saved {
                    // the folder name opens it in Finder (keeps the button row short enough to fit)
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([clip.url])
                    } label: {
                        Label("Saved in \(clip.url.deletingLastPathComponent().lastPathComponent)", systemImage: "folder")
                            .labelStyle(TightLabel())
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                    .help("Show in Finder")
                } else {
                    Text("Not saved yet")
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                }

                HStack(spacing: 8) {
                    Button("Save…") {
                        clip.rename(to: editing)
                        recorder.save(clip)
                        editing = clip.name
                    }
                    .buttonStyle(.borderedProminent)
                    .help(clip.saved ? "Save another copy" : "Save it to a folder")

                    Button {
                        showEditor = true
                    } label: { Label("Edit", systemImage: "scissors") }
                    .help("Edit: trim it, or remove the audio")

                    ShareLink(item: clip.url) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .help("Share")

                    Spacer()

                    Button(role: .destructive) {
                        recorder.remove(clip)
                    } label: { Text("Remove") }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .help(clip.saved ? "Take it off this list (your saved file stays)" : "Move it to the Trash")
                }
                .controlSize(.small)
            }
        }
        .padding(8)
        .frame(height: Self.height)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))
        .onAppear { editing = clip.name }
        .sheet(isPresented: $showEditor) {
            ClipEditor(clip: clip, recorder: recorder) { showEditor = false; editing = clip.name }
        }
    }

    private var thumb: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let img = clip.thumbnail {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                } else {
                    Rectangle().fill(Color.primary.opacity(0.1))
                        .overlay(Image(systemName: "film").foregroundStyle(.secondary))
                }
            }
            .frame(width: 104, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                .foregroundStyle(Color.accentColor.opacity(hovering ? 0.9 : 0)))   // only while you point at it
            .overlay(alignment: .topLeading) {
                Label("Drag me", systemImage: "hand.draw")
                    .font(.system(size: 8.5, weight: .bold))
                    .labelStyle(TightLabel())
                    .padding(.horizontal, 4).padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.accentColor))
                    .foregroundStyle(.white)
                    .padding(3)
            }
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
            }

            if clip.duration > 0 {
                Text(Self.time(clip.duration))
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Capsule().fill(.black.opacity(0.6)))
                    .foregroundStyle(.white)
                    .padding(4)
            }
        }
    }

    static func time(_ s: Double) -> String {
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}

/// The editor: play it, trim it with the same handles as QuickTime, and keep or drop the audio.
struct ClipEditor: View {
    @ObservedObject var clip: Clip
    let recorder: Recorder
    let done: () -> Void
    @State private var player: AVPlayer?
    @State private var removeAudio = false
    @State private var trimmed: CMTimeRange?
    @State private var working = false
    @State private var error: String?
    @State private var view: AVPlayerView?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit \u{201C}\(clip.name)\u{201D}").font(.headline)

            PlayerBox(player: player, view: $view)
                .frame(width: 560, height: 315)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 14) {
                Button {
                    trim()
                } label: { Label("Trim…", systemImage: "timeline.selection") }
                .disabled(player == nil || working)

                Button {
                    preview()
                } label: { Label("Preview", systemImage: "play.fill") }
                .disabled(player == nil || working)
                .help("Play it the way it will come out")

                Toggle("Remove audio", isOn: $removeAudio)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .onChange(of: removeAudio) { _, off in player?.isMuted = off }   // hear it as it'll be

                Spacer()

                Text(summary)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if clip.saved {
                Text("Your saved file stays as it is. The edited copy waits here until you save it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { player?.pause(); done() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") { apply() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || (trimmed == nil && !removeAudio))
            }
        }
        .padding(20)
        .onAppear { player = AVPlayer(url: clip.url) }
        .onDisappear { player?.pause() }
    }

    private var summary: String {
        guard let r = trimmed else { return ClipCard.time(clip.duration) }
        return "\(ClipCard.time(r.start.seconds))\u{2013}\(ClipCard.time(r.end.seconds)) of \(ClipCard.time(clip.duration))"
    }

    /// Play the edit from its start (after a trim the player stops at the trim's end by itself).
    private func preview() {
        guard let player else { return }
        player.isMuted = removeAudio
        player.seek(to: trimmed?.start ?? .zero, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in player.play() }
        }
    }

    /// The player's own trim bar (drag the yellow handles, then Trim).
    private func trim() {
        guard let view, view.canBeginTrimming else { return }
        view.beginTrimming { result in
            guard result == .okButton, let item = player?.currentItem else { return }
            let start = item.reversePlaybackEndTime.isValid ? item.reversePlaybackEndTime : .zero
            let end = item.forwardPlaybackEndTime.isValid ? item.forwardPlaybackEndTime : item.duration
            trimmed = CMTimeRange(start: start, end: end)
        }
    }

    private func apply() {
        player?.pause()
        working = true; error = nil
        Task {
            do {
                let asset = AVURLAsset(url: clip.url)
                let whole = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
                try await recorder.applyEdit(clip, range: trimmed ?? whole, removeAudio: removeAudio)
                done()
            } catch {
                self.error = "Couldn't apply the edit: \(error.localizedDescription)"
                working = false
            }
        }
    }
}

/// AppKit's player view (it has the trim handles SwiftUI's VideoPlayer lacks).
struct PlayerBox: NSViewRepresentable {
    let player: AVPlayer?
    @Binding var view: AVPlayerView?

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .inline
        v.showsFullScreenToggleButton = false
        DispatchQueue.main.async { view = v }
        return v
    }

    func updateNSView(_ v: AVPlayerView, context: Context) {
        if v.player !== player { v.player = player }
    }
}

/// Icon and title close together (the badge on the thumbnail).
struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) { configuration.icon; configuration.title }
    }
}

/// Drags a file the AppKit way, so the receiving app gets the original file at its real path.
struct FileDragSource: NSViewRepresentable {
    let url: URL
    let image: NSImage?

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ v: DragView, context: Context) { v.url = url; v.image = image }

    final class DragView: NSView, NSDraggingSource {
        var url: URL?
        var image: NSImage?
        private var downAt: NSPoint?

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with e: NSEvent) { downAt = e.locationInWindow }
        override func mouseDragged(with e: NSEvent) {
            guard let url, let start = downAt, hypot(e.locationInWindow.x - start.x, e.locationInWindow.y - start.y) > 3 else { return }
            downAt = nil
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let icon = image ?? NSWorkspace.shared.icon(forFile: url.path)
            item.setDraggingFrame(bounds, contents: icon)
            beginDraggingSession(with: [item], event: e, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .generic] : []
        }
    }
}

/// Hosts the content without passing its size on to the window. SwiftUI would otherwise resize the window
/// itself while `WindowFit` does, and the two fighting left it too tall, or crashed the app.
struct Unsized<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let v = NSHostingView(rootView: content)
        v.sizingOptions = []
        v.safeAreaRegions = []
        return v
    }
    func updateNSView(_ v: NSHostingView<Content>, context: Context) { v.rootView = content }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<Content>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 430, height: 307))
    }
}

/// Sizes the recorder's window to its content with the top edge held still.
@MainActor
enum WindowFit {
    private static var wanted: CGFloat?

    /// Heights arrive in the middle of a layout pass, when a window mustn't be resized, so the newest one
    /// is applied right after it.
    static func want(_ h: CGFloat) {
        let waiting = wanted != nil
        wanted = h
        guard !waiting else { return }
        DispatchQueue.main.async {
            guard let h = wanted else { return }
            wanted = nil
            height(h)
        }
    }

    private static func height(_ h: CGFloat) {
        guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) && $0.sheetParent == nil && $0.contentView != nil }) else { return }
        var f = w.frame
        // the title bar covers the top of the window, so its height is added on. Leaving it out cut off the last lines
        let want = h.rounded(.up) + f.height - w.contentLayoutRect.height
        guard abs(f.height - want) >= 0.5 else { return }
        f.origin.y += f.height - want   // keep the top where it is
        f.size.height = want
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.3
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1)
            w.animator().setFrame(f, display: true)
        }
    }
}
