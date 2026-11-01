import AppKit
import SwiftUI

struct ApplicationChoice: Identifiable, Equatable, Sendable {
    let source: SourceApplication
    let isRunning: Bool
    var id: String { source.bundleIdentifier.lowercased() }
}

enum ApplicationCatalog {
    static func choices(current: SourceApplication, running: [SourceApplication], installed: [SourceApplication]) -> [ApplicationChoice] {
        let runningIDs = Set(running.map { $0.bundleIdentifier.lowercased() })
        var sources: [String: SourceApplication] = [:]
        // Keep the selected source's identity so selecting it again is a no-op.
        for source in [current] + running + installed where source.isValid {
            let id = source.bundleIdentifier.lowercased()
            if sources[id] == nil { sources[id] = source }
        }
        return sources.map { ApplicationChoice(source: $0.value, isRunning: runningIDs.contains($0.key)) }
            .sorted {
                if $0.isRunning != $1.isRunning { return $0.isRunning }
                let order = $0.source.name.localizedStandardCompare($1.source.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
    }

    static func filter(_ choices: [ApplicationChoice], query: String) -> [ApplicationChoice] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return choices }
        return choices.filter {
            $0.source.name.localizedStandardContains(query) || $0.source.bundleIdentifier.localizedStandardContains(query)
        }
    }

    static func installed(in roots: [URL]) -> [SourceApplication] {
        var sources: [SourceApplication] = []
        for root in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in enumerator {
                guard url.pathExtension.lowercased() == "app" else { continue }
                enumerator.skipDescendants()
                guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else { continue }
                let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ??
                    bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? url.deletingPathExtension().lastPathComponent
                let source = SourceApplication(bundleIdentifier: identifier, name: name, bundlePath: url.standardizedFileURL.path)
                if source.isValid { sources.append(source) }
            }
        }
        return sources
    }
}

@MainActor
private final class ApplicationPickerModel: ObservableObject {
    @Published private(set) var choices: [ApplicationChoice] = []
    @Published private(set) var isLoading = true
    private var icons: [String: NSImage] = [:]

    func load(current: SourceApplication) async {
        let running = NSWorkspace.shared.runningApplications.compactMap { application -> SourceApplication? in
            guard application.activationPolicy == .regular,
                  let identifier = application.bundleIdentifier, let url = application.bundleURL else { return nil }
            return SourceApplication(bundleIdentifier: identifier,
                name: application.localizedName ?? url.deletingPathExtension().lastPathComponent,
                bundlePath: url.standardizedFileURL.path)
        }
        choices = ApplicationCatalog.choices(current: current, running: running, installed: [])
        let installed = await Task.detached(priority: .userInitiated) {
            let roots = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .systemDomainMask, .userDomainMask])
                + [URL(fileURLWithPath: "/System/Applications")]
            return ApplicationCatalog.installed(in: Array(Set(roots)))
        }.value
        guard !Task.isCancelled else { return }
        choices = ApplicationCatalog.choices(current: current, running: running, installed: installed)
        isLoading = false
    }

    func icon(for choice: ApplicationChoice) -> NSImage {
        if let icon = icons[choice.id] { return icon }
        let icon = RelayViewModel.applicationIcon(for: choice.source)
        icons[choice.id] = icon
        return icon
    }
}

struct ApplicationPickerView: View {
    @ObservedObject var viewModel: RelayViewModel
    let isActive: Bool
    @StateObject private var model = ApplicationPickerModel()
    @State private var query = ""
    @State private var error: String?
    @FocusState private var searchFocused: Bool

    private var filteredChoices: [ApplicationChoice] { ApplicationCatalog.filter(model.choices, query: query) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button { viewModel.isShowingApplications = false } label: {
                    Image(systemName: "chevron.left").frame(width: 14, height: 18)
                }
                .relayButtonStyle()
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
                .help("Back to controls")
                .accessibilityLabel("Back to controls")
                Text("Applications").font(.headline)
                Spacer()
                if model.isLoading || viewModel.isBusy { ProgressView().controlSize(.small) }
            }
            .frame(height: 28)

            TextField("Search apps", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit {
                    if let choice = filteredChoices.first { select(choice) }
                }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    let choices = filteredChoices
                    if choices.isEmpty && !model.isLoading {
                        Text("No apps found").foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                    applicationSection("Running", choices: choices.filter(\.isRunning))
                    applicationSection("Applications", choices: choices.filter { !$0.isRunning })
                }
            }
            .frame(height: 250)

            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task {
            await model.load(current: viewModel.configuration.source)
        }
        .onChange(of: isActive, initial: true) { _, active in
            searchFocused = active
        }
    }

    @ViewBuilder
    private func applicationSection(_ title: String, choices: [ApplicationChoice]) -> some View {
        if !choices.isEmpty {
            Text(title).font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 4)
            ForEach(choices) { choice in
                ApplicationPickerRow(source: choice.source, icon: model.icon(for: choice),
                    isSelected: choice.id == viewModel.configuration.source.bundleIdentifier.lowercased()) { select(choice) }
                    .disabled(viewModel.isBusy)
            }
        }
    }

    private func select(_ choice: ApplicationChoice) {
        guard !viewModel.isBusy else { return }
        error = nil
        viewModel.saveConfiguration(RelayConfiguration(source: choice.source, shortcut: viewModel.configuration.shortcut)) { failure in
            if let failure { error = failure.localizedDescription }
            else { viewModel.isShowingApplications = false }
        }
    }
}

private struct ApplicationPickerRow: View {
    let source: SourceApplication
    let icon: NSImage
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(nsImage: icon).resizable().scaledToFit().frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                Text(source.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if isSelected { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(isHovered ? Color.primary.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(source.name)
        .accessibilityValue(isSelected ? "Selected" : "")
    }
}
