import SwiftUI

struct SettingsView: View {
    @ObservedObject var viewModel: RelayViewModel
    @StateObject private var recorder: ShortcutRecorder
    @State private var error: String?
    @State private var isSaving = false
    let close: () -> Void

    init(viewModel: RelayViewModel, close: @escaping () -> Void) {
        self.viewModel = viewModel
        self.close = close
        _recorder = StateObject(wrappedValue: ShortcutRecorder(shortcut: viewModel.configuration.shortcut) { [weak viewModel] recording in
            viewModel?.setShortcutRecording?(recording)
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Button { recorder.stop(); close() } label: {
                    Image(systemName: "chevron.left").frame(width: 14, height: 18)
                }
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .help("Back to controls")
                .accessibilityLabel("Back to controls")
                Text("Settings").font(.headline)
                Spacer()
            }
            .frame(height: 28)

            VStack(alignment: .leading, spacing: 8) {
                Text("Toggle shortcut").font(.subheadline.weight(.semibold))
                HStack {
                    Button(action: recorder.start) {
                        Text(recorder.isRecording ? "Press keys…" : recorder.candidate?.displayName ?? "Record shortcut…")
                            .font(.system(.body, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .controlSize(.large)
                    .accessibilityLabel("Record toggle shortcut")
                    Button {
                        if recorder.isRecording { recorder.stop() }
                        else { recorder.clear() }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .disabled(!recorder.isRecording && recorder.candidate == nil)
                    .help(recorder.isRecording ? "Cancel recording" : "Clear shortcut")
                    .accessibilityLabel(recorder.isRecording ? "Cancel recording" : "Clear shortcut")
                }
                Text("Use ⌘, ⌥ or ⌃. Escape cancels.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let recorderError = recorder.error {
                    Text(recorderError).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Reset") {
                    recorder.stop()
                    recorder.candidate = RelayConfiguration.default.shortcut
                    error = nil
                }
                .help("Reset shortcut to ⌥⌘S")
                Spacer()
                Button(isSaving ? "Saving…" : "Save", action: save)
                    .relayButtonStyle(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || recorder.isRecording || viewModel.isBusy)
            }
        }
        .relayButtonStyle()
        .disabled(isSaving)
        .onDisappear { recorder.stop() }
    }

    private func save() {
        recorder.stop()
        error = nil
        isSaving = true
        viewModel.saveConfiguration(RelayConfiguration(source: viewModel.configuration.source, shortcut: recorder.candidate)) { failure in
            isSaving = false
            if let failure { error = failure.localizedDescription }
            else { close() }
        }
    }
}
