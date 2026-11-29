import SwiftUI

#if os(iOS)
import Speech
import AVFoundation

@MainActor
final class SpeechSearchController: NSObject, ObservableObject {
    @Published var transcript = ""
    @Published var isRecording = false
    @Published var errorMessage: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "de_DE"))
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?

    func toggle() {
        isRecording ? stop() : start()
    }

    func start() {
        errorMessage = nil
        transcript = ""
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.errorMessage = "Spracherkennung wurde nicht erlaubt"
                    return
                }
                do {
                    try await self.beginRecording()
                } catch {
                    self.errorMessage = UserMessage.text(error, "Die Aufnahme konnte nicht gestartet werden")
                }
            }
        }
    }

    private func beginRecording() async throws {
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Spracherkennung ist auf diesem Gerät nicht verfügbar"
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        let micGranted = await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
        guard micGranted else {
            errorMessage = "Mikrofonzugriff wurde nicht erlaubt"
            return
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        request = SFSpeechAudioBufferRecognitionRequest()
        guard let request else { return }
        request.shouldReportPartialResults = true
        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            errorMessage = "Audioeingang ist nicht verfügbar"
            self.request = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            return
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        audioEngine.prepare()
        try audioEngine.start()
        isRecording = true
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.transcript = result.bestTranscription.formattedString
                    if result.isFinal { self.stop() }
                }
                if error != nil { self.stop() }
            }
        }
    }

    func stop() {
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

struct VoiceSearchButton: View {
    @Binding var query: String
    @StateObject private var speech = SpeechSearchController()
    @State private var showError = false

    var body: some View {
        Button {
            speech.toggle()
        } label: {
            Image(systemName: speech.isRecording ? "mic.fill" : "mic")
                .foregroundStyle(speech.isRecording ? .red : .primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(speech.isRecording ? "Sprachsuche beenden" : "Sprachsuche starten")
        .onChange(of: speech.transcript) { _, value in
            if !value.isEmpty { query = value }
        }
        .onChange(of: speech.errorMessage) { _, value in
            showError = value != nil
        }
        .alert("Sprachsuche", isPresented: $showError) {
            Button("OK") { speech.errorMessage = nil }
        } message: {
            Text(speech.errorMessage ?? "")
        }
    }
}

#else
struct VoiceSearchButton: View {
    @Binding var query: String
    var body: some View { EmptyView() }
}
#endif
