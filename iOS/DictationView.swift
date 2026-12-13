import SwiftUI
import Speech
import AVFoundation

/// Speak, review and edit, then type it on the Mac. Recognition runs on-device when supported.
@MainActor
final class Dictation: ObservableObject {
    @Published var text = ""
    @Published private(set) var isRecording = false
    @Published var error: String?

    private let recognizer = SFSpeechRecognizer()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var prefix = ""

    func toggle() {
        if isRecording { stop() } else { Task { await start() } }
    }

    func start() async {
        error = nil
        let auth = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard auth == .authorized else { error = "Allow Speech Recognition in Settings."; return }
        guard await AVAudioApplication.requestRecordPermission() else { error = "Allow the microphone in Settings."; return }
        guard let recognizer, recognizer.isAvailable else { error = "Speech recognition isn't available right now."; return }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            self.request = request

            let input = engine.inputNode
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0),
                             block: Self.tapBlock(feeding: request))
            engine.prepare()
            try engine.start()

            prefix = text.isEmpty ? "" : text + " "
            task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(for: self))
            isRecording = true
        } catch {
            self.error = error.localizedDescription
            stop()
        }
    }

    fileprivate func apply(_ transcript: String?, finished: Bool) {
        if let transcript { text = prefix + transcript }
        if finished { stop() }
    }

    // Built outside the main actor: the audio tap and the recognizer call these on background threads.
    private nonisolated static func tapBlock(feeding request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
        { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func resultHandler(for owner: Dictation) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        { [weak owner] result, error in
            let transcript = result?.bestTranscription.formattedString
            let finished = error != nil || (result?.isFinal ?? false)
            Task { @MainActor in owner?.apply(transcript, finished: finished) }
        }
    }

    func stop() {
        guard isRecording || engine.isRunning else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.finish()
        request = nil
        task = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

struct DictationView: View {
    var onSend: (String) -> Void
    @StateObject private var dictation = Dictation()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                TextEditor(text: $dictation.text)
                    .font(.body)
                    .padding(8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                if let error = dictation.error {
                    Text(error).font(.footnote).foregroundStyle(.red)
                }
                Button {
                    dictation.toggle()
                } label: {
                    Label(dictation.isRecording ? "Stop" : "Dictate",
                          systemImage: dictation.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(dictation.isRecording ? .red : .accentColor)
            }
            .padding()
            .navigationTitle("Dictation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dictation.stop(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Type on Mac") {
                        dictation.stop()
                        onSend(dictation.text)
                        dismiss()
                    }
                    .disabled(dictation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { dictation.toggle() }
            .onDisappear { dictation.stop() }
        }
    }
}
