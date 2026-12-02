#if os(iOS)
import AVFAudio
import Speech
import SwiftUI

/// System IME and on-device dictation share a local draft. Only Insert forwards it to the Mac.
struct MiniPadDraftSheet: View {
    let dictation: Bool
    let onCommit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var draft = MobileTextSession()
    @StateObject private var voice = MiniPadDictation()
    @State private var editing = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if editing {
                    if let message = voice.message {
                        Text(verbatim: message).font(.footnote).foregroundStyle(.secondary)
                    }
                    MobileTextEditor(session: draft)
                        .accessibilityLabel("Draft")
                } else {
                    HStack {
                        Image(systemName: "waveform")
                        Text(voice.status)
                        Spacer()
                        if voice.phase == .listening {
                            Button("Stop") { voice.finish() }
                                .accessibilityIdentifier("miniPadStopDictation")
                        }
                    }
                    .foregroundStyle(.secondary)
                    ScrollView {
                        Text(verbatim: voice.text).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding()
            .navigationTitle(dictation ? "Dictation" : "System Keyboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Insert") { draft.commit() }
                        .disabled(!editing || !draft.canCommit || draft.draft.utf16.count > 4000 || draft.draft.contains("\0"))
                        .accessibilityIdentifier("miniPadInsertDraft")
                }
            }
        }
        .task {
            draft.onCommit = { value, _ in
                onCommit(value)
                dismiss()
            }
            if dictation {
                await voice.start()
            } else {
                openEditor("")
            }
        }
        .onChange(of: voice.phase) { _, phase in
            if phase == .complete { openEditor(voice.text) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { voice.cancel(); draft.cancel(); dismiss() }
        }
        .onDisappear {
            voice.cancel()
            draft.onCommit = { _, _ in }
            draft.cancel()
        }
    }

    private func openEditor(_ value: String) {
        draft.beginEditing(value)
        editing = true
    }
}

@MainActor
private final class MiniPadDictation: ObservableObject {
    enum Phase { case preparing, listening, finishing, complete }
    @Published private(set) var phase = Phase.preparing
    @Published private(set) var text = ""
    @Published private(set) var message: String?

    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var sessionState: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private var generation = 0
    private var finalizeTimeout: Task<Void, Never>?

    var status: String {
        switch phase {
        case .preparing: return "Preparing microphone…"
        case .listening: return "Listening…"
        case .finishing: return "Finishing…"
        case .complete: return ""
        }
    }

    func start() async {
        generation += 1
        let current = generation
        let locale = UITextInputMode.activeInputModes.compactMap(\.primaryLanguage).first { $0 != "emoji" }
            .map { Locale(identifier: $0) } ?? Locale.autoupdatingCurrent
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition,
              recognizer.isAvailable else {
            complete("On-device dictation is unavailable. You can use the system keyboard.")
            return
        }
        self.recognizer = recognizer
        let permission = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard current == generation, !Task.isCancelled else { return }
        guard permission == .authorized else {
            complete("Allow Speech Recognition in Settings to use dictation.")
            return
        }
        let canRecord = await AVAudioApplication.requestRecordPermission()
        guard current == generation, !Task.isCancelled else { return }
        guard canRecord else {
            complete("Allow microphone access in Settings to use dictation.")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            sessionState = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0 && format.sampleRate > 0 else {
                complete("No microphone is available. You can still type below.")
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            self.request = request
            Self.installTap(input, format: format, request: request)
            tapInstalled = true
            recognizer.queue = .main
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let transcription = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self, current == generation else { return }
                    if let transcription { text = transcription }
                    if final || failed {
                        complete(failed && text.isEmpty ? "No speech was recognized. You can still type below." : nil)
                    }
                }
            }
            engine.prepare()
            try engine.start()
            phase = .listening
        } catch {
            complete("Dictation could not start. You can still type below.")
        }
    }

    // The audio render callback runs on a real-time audio thread, outside the main actor.
    private nonisolated static func installTap(_ node: AVAudioInputNode, format: AVAudioFormat,
                                                request: SFSpeechAudioBufferRecognitionRequest) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    func finish() {
        guard phase == .listening else { return }
        phase = .finishing
        stopCapture()
        let current = generation
        finalizeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, generation == current else { return }
            complete(nil)
        }
    }

    private func stopCapture() {
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        request?.endAudio()
        request = nil
        if let (category, mode, options) = sessionState {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try? session.setCategory(category, mode: mode, options: options)
            sessionState = nil
        }
    }

    func cancel() {
        generation += 1
        finalizeTimeout?.cancel()
        finalizeTimeout = nil
        stopCapture()
        recognition?.cancel()
        recognition = nil
        recognizer = nil
    }

    private func complete(_ message: String?) {
        cancel()
        self.message = message
        phase = .complete
    }
}
#endif
