import SwiftUI

private enum RelayPage: Hashable, Sendable {
    case controls, applications, settings
}

private struct PageNavigation {
    enum Phase { case measuring, resizing, sliding, settling }

    let id = UUID()
    let source: RelayPage
    let destination: RelayPage
    var phase = Phase.measuring

    var direction: CGFloat { destination == .controls ? -1 : 1 }
}

private struct PageHeightPreference: PreferenceKey {
    static let defaultValue: [RelayPage: CGFloat] = [:]
    static func reduce(value: inout [RelayPage: CGFloat], nextValue: () -> [RelayPage: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newest in newest })
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: RelayViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedPage = RelayPage.controls
    @State private var navigation: PageNavigation?
    @State private var navigationProgress: CGFloat = 0
    @State private var pageHeights: [RelayPage: CGFloat] = [:]
    @State private var contentHeight: CGFloat?
    @State private var isVisible = false

    private var page: RelayPage {
        if viewModel.isShowingApplications { return .applications }
        if viewModel.isShowingSettings { return .settings }
        return .controls
    }

    private var visiblePages: [RelayPage] {
        if let navigation { return [navigation.source, navigation.destination] }
        return [displayedPage]
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(visiblePages, id: \.self) { visiblePage in
                pageContent(visiblePage)
                    .frame(width: 248, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: PageHeightPreference.self,
                                value: [visiblePage: geometry.size.height])
                        }
                    }
                    .offset(x: offset(for: visiblePage))
                    .opacity(opacity(for: visiblePage))
                    .allowsHitTesting(navigation == nil)
                    .accessibilityHidden(navigation != nil)
                    .transition(.identity)
            }
        }
        // The popover supplies the outer boundary. An inner clip cuts off the
        // glass controls' shadows and focus rings, even when nothing is moving.
        .frame(width: 280, height: contentHeight, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        // The hosting view changes size with the native popover. Keep the
        // canvas at its top edge instead of centering it in that changing space.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onPreferenceChange(PageHeightPreference.self, perform: measurePages)
        .onChange(of: page) { _, destination in navigate(to: destination) }
        .onAppear {
            isVisible = true
            resetNavigation(to: page)
        }
        .onDisappear {
            isVisible = false
            resetNavigation(to: page)
        }
    }

    @ViewBuilder
    private func pageContent(_ page: RelayPage) -> some View {
        switch page {
        case .applications:
            ApplicationPickerView(viewModel: viewModel, isActive: navigation == nil)
        case .settings:
            SettingsView(viewModel: viewModel) { viewModel.isShowingSettings = false }
        case .controls:
            relayControls
        }
    }

    private func offset(for page: RelayPage) -> CGFloat {
        guard let navigation, !reduceMotion else { return 0 }
        let position = page == navigation.source ? -navigationProgress : 1 - navigationProgress
        return position * 280 * navigation.direction
    }

    private func opacity(for page: RelayPage) -> Double {
        guard let navigation else { return 1 }
        // Keep the destination invisible while measuring it. Normal navigation
        // then moves complete pages; Reduce Motion uses a stationary dissolve.
        if navigation.phase == .measuring || navigation.phase == .resizing {
            return page == navigation.source ? 1 : 0
        }
        guard reduceMotion else { return 1 }
        return Double(page == navigation.source ? 1 - navigationProgress : navigationProgress)
    }

    private func navigate(to destination: RelayPage) {
        guard isVisible else { resetNavigation(to: destination); return }
        // A new request during a transition is handled when that motion ends.
        guard navigation == nil, destination != displayedPage else { return }
        withoutAnimation {
            navigationProgress = 0
            navigation = PageNavigation(source: displayedPage, destination: destination)
        }
    }

    private func measurePages(_ heights: [RelayPage: CGFloat]) {
        var measured = pageHeights
        for (page, height) in heights where height > 0 {
            if abs(height - (measured[page] ?? 0)) > 0.5 { measured[page] = height }
        }
        if measured != pageHeights { withoutAnimation { pageHeights = measured } }

        guard let pending = navigation else {
            if let height = heights[displayedPage] { resizeCanvas(to: height) {} }
            return
        }
        guard pending.phase == .measuring,
              let sourceHeight = heights[pending.source],
              let destinationHeight = heights[pending.destination] else { return }

        // Make room before sliding, then hold this height until both pages have
        // stopped moving. Resizing and horizontal navigation must not overlap.
        withoutAnimation { navigation?.phase = .resizing }
        resizeCanvas(to: max(sourceHeight, destinationHeight)) {
            slidePages(for: pending.id)
        }
    }

    private func slidePages(for navigationID: UUID) {
        guard let pending = navigation, pending.id == navigationID, isVisible else { return }
        withoutAnimation { navigation?.phase = .sliding }
        var transaction = Transaction(animation: .easeInOut(duration: reduceMotion ? 0.14 : 0.24))
        transaction.addAnimationCompletion(criteria: .removed) {
            guard navigation?.id == pending.id else { return }
            withoutAnimation { navigation?.phase = .settling }
            resizeCanvas(to: pageHeights[pending.destination] ?? contentHeight ?? 0) {
                guard navigation?.id == pending.id else { return }
                resetNavigation(to: pending.destination)
                if page != displayedPage { navigate(to: page) }
            }
        }
        withTransaction(transaction) { navigationProgress = 1 }
    }

    private func resizeCanvas(to height: CGFloat, completion: @escaping () -> Void) {
        guard height > 0, abs(height - (contentHeight ?? 0)) > 0.5 else { completion(); return }
        guard isVisible, !reduceMotion, contentHeight != nil else {
            withoutAnimation { contentHeight = height }
            completion()
            return
        }
        var transaction = Transaction(animation: .easeInOut(duration: 0.24))
        transaction.addAnimationCompletion(criteria: .removed, completion)
        withTransaction(transaction) { contentHeight = height }
    }

    private func resetNavigation(to page: RelayPage) {
        withoutAnimation {
            displayedPage = page
            navigation = nil
            navigationProgress = 0
            contentHeight = pageHeights[page]
        }
    }

    private func withoutAnimation(_ changes: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, changes)
    }

    private var relayControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "airpodsmax")
                    .font(.system(size: 24))
                    .foregroundStyle(.tint)
                Text("Spatial Relay").font(.headline)
                Spacer()
                Button { viewModel.isShowingSettings = true } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 18, height: 18)
                }
                .relayButtonStyle()
                .controlSize(.small)
                .help("Settings")
                .accessibilityLabel("Settings")
            }
            .frame(height: 28)

            VStack(alignment: .leading, spacing: 12) {
                Button { viewModel.isShowingApplications = true } label: {
                    HStack(spacing: 8) {
                        Image(nsImage: viewModel.sourceIcon)
                            .renderingMode(.original)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 20, height: 20)
                            .accessibilityHidden(true)
                        Text(viewModel.configuration.source.name)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                }
                .relayButtonStyle()
                .controlSize(.large)
                .disabled(viewModel.isBusy)
                .help("Choose source application")
                .accessibilityLabel("Choose source application: \(viewModel.configuration.source.name)")

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "headphones").frame(width: 20)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(viewModel.outputName).font(.callout)
                        if let sampleRate = viewModel.outputSampleRate {
                            Text(sampleRate).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                ProgressView(value: viewModel.isRelaying ? viewModel.meterLevel : 0)
                    .tint(.accentColor)
                    .accessibilityLabel("Source audio level")
                if viewModel.isBusy {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Switching audio")
                        .transition(.opacity)
                }
                Toggle("Spatial Audio relay", isOn: Binding(
                    get: { viewModel.isRelaying },
                    set: { enabled in
                        if enabled != viewModel.isRelaying { viewModel.toggleRelay() }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!viewModel.canToggleRelay)
            }
            .animation(.easeInOut(duration: 0.16), value: viewModel.isBusy)
            .animation(.easeInOut(duration: 0.16), value: viewModel.isRelaying)

            if let message = viewModel.message {
                Label(message.text, systemImage: message.kind == .error ? "exclamationmark.triangle" : "info.circle")
                    .font(.callout)
                    .foregroundStyle(message.kind == .error ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = viewModel.shortcutError {
                Text(error).font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Button(action: viewModel.refresh) { Image(systemName: "arrow.clockwise") }
                    .disabled(viewModel.isBusy || viewModel.isRelaying)
                    .help("Refresh audio devices")
                    .accessibilityLabel("Refresh audio devices")
                Spacer()
                Button("Quit", action: viewModel.quitApplication)
            }
            .relayButtonStyle()
            .controlSize(.small)
        }
        .onAppear { viewModel.refresh() }
    }
}

extension View {
    @ViewBuilder
    func relayButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent) }
            else { buttonStyle(.glass) }
        } else {
            if prominent { buttonStyle(.borderedProminent) }
            else { buttonStyle(.bordered) }
        }
    }
}
