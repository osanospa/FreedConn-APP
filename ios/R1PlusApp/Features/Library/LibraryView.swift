import SwiftUI

struct LibraryView: View {
    let state: LibraryState
    let retry: () -> Void
    let downloadStates: [String: IntercomDownloadUIState]
    let startDownload: (RemoteIntercomMediaItem) -> Void
    let cancelDownload: (RemoteIntercomMediaItem) -> Void
    let remoteThumbnails: [Int: Data]
    let requestThumbnail: (RemoteIntercomMediaItem) -> Void
    let playRemote: (RemoteIntercomMediaItem) -> Void
    let isUpdating: Bool
    var deleteRemote: (RemoteIntercomMediaItem) -> Void = { _ in }
    var deletingIDs: Set<String> = []
    var deleteAllRemote: () -> Void = {}
    var isDeletingAll: Bool = false
    var formatRemoteCard: () -> Void = {}
    var isFormattingCard: Bool = false
    var canFormatCard: Bool = true
    var deleteLocal: (LocalMediaItem) -> Void = { _ in }
    @State private var presentation: LibraryPresentation
    @State private var selectedDay: Date?
    @State private var playingItem: LocalMediaItem?
    @State private var actionItem: LibraryMediaItem?
    @State private var showFormatConfirmation = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private let presentationStore: LibraryPresentationStore
    private let calendar: Calendar
    private let locale: Locale

    init(
        state: LibraryState,
        retry: @escaping () -> Void,
        downloadStates: [String: IntercomDownloadUIState] = [:],
        startDownload: @escaping (RemoteIntercomMediaItem) -> Void = { _ in },
        cancelDownload: @escaping (RemoteIntercomMediaItem) -> Void = { _ in },
        remoteThumbnails: [Int: Data] = [:],
        requestThumbnail: @escaping (RemoteIntercomMediaItem) -> Void = { _ in },
        playRemote: @escaping (RemoteIntercomMediaItem) -> Void = { _ in },
        isUpdating: Bool = false,
        deleteRemote: @escaping (RemoteIntercomMediaItem) -> Void = { _ in },
        deletingIDs: Set<String> = [],
        deleteAllRemote: @escaping () -> Void = {},
        isDeletingAll: Bool = false,
        formatRemoteCard: @escaping () -> Void = {},
        isFormattingCard: Bool = false,
        canFormatCard: Bool = true,
        deleteLocal: @escaping (LocalMediaItem) -> Void = { _ in },
        presentationStore: LibraryPresentationStore = LibraryPresentationStore(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) {
        self.state = state
        self.retry = retry
        self.downloadStates = downloadStates
        self.startDownload = startDownload
        self.cancelDownload = cancelDownload
        self.remoteThumbnails = remoteThumbnails
        self.requestThumbnail = requestThumbnail
        self.playRemote = playRemote
        self.isUpdating = isUpdating
        self.deleteRemote = deleteRemote
        self.deletingIDs = deletingIDs
        self.deleteAllRemote = deleteAllRemote
        self.isDeletingAll = isDeletingAll
        self.formatRemoteCard = formatRemoteCard
        self.isFormattingCard = isFormattingCard
        self.canFormatCard = canFormatCard
        self.deleteLocal = deleteLocal
        self.presentationStore = presentationStore
        self.calendar = calendar
        self.locale = locale
        _presentation = State(initialValue: presentationStore.load())
    }

    var body: some View {
        NavigationStack {
            Group {
                switch state {
                case .loading:
                    ContentUnavailableView {
                        Label("Loading local library", systemImage: "photo.stack")
                    } description: {
                        Text("Checking media captured on this iPhone.")
                    }
                    .overlay(alignment: .bottom) {
                        ProgressView().controlSize(.large).accessibilityLabel("Loading local captures")
                    }
                case .empty:
                    ContentUnavailableView(
                        "No recordings",
                        systemImage: "video.slash",
                        description: Text("Local captures appear here. Connect to R1-Plus to list intercom recordings.")
                    )
                case let .content(items):
                    libraryContent(localItems: items, remoteItems: [])
                case let .contentWithRemote(localItems, remoteItems):
                    libraryContent(localItems: localItems, remoteItems: remoteItems)
                case let .error(message):
                    ContentUnavailableView {
                        Label("Library unavailable", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again", action: retry).buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if isUpdating || isDeletingAll {
                        ProgressView()
                            .tint(R1Design.accent)
                            .accessibilityLabel("Updating")
                    } else {
                        Button("Refresh", action: retry)
                    }
                }
            }
        }
        .tint(R1Design.accent)
        .fullScreenCover(item: $playingItem) { item in
            NativeVideoPlayerScreen(item: item)
        }
        .confirmationDialog(
            "Format microSD card?",
            isPresented: $showFormatConfirmation,
            titleVisibility: .visible
        ) {
            Button("Formatear SD", role: .destructive) { formatRemoteCard() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This formats the microSD card and erases all recordings. The camera may restart and stop responding for a few seconds; do not disconnect it until it finishes.")
        }
        .confirmationDialog(
            dialogTitle,
            isPresented: Binding(
                get: { actionItem != nil },
                set: { if !$0 { actionItem = nil } }
            ),
            titleVisibility: .visible,
            presenting: actionItem
        ) { item in
            dialogActions(for: item)
        }
    }

    private var dialogTitle: String {
        guard let actionItem else { return "" }
        switch actionItem {
        case let .local(item): return item.title
        case let .remote(item): return LocalMediaDateFormatter.title(for: item.timestamp)
        }
    }

    @ViewBuilder private func dialogActions(for item: LibraryMediaItem) -> some View {
        switch item {
        case let .local(local):
            if LocalMediaKind(pathExtension: local.fileURL.pathExtension) == .video {
                Button("Watch") { playingItem = local }
            }
            Button("Delete", role: .destructive) { deleteLocal(local) }
        case let .remote(remote):
            switch downloadStates[remote.id] {
            case .downloading:
                Button("Cancel download", role: .destructive) { cancelDownload(remote) }
                if !deletingIDs.contains(remote.id) {
                    Button("Delete from card", role: .destructive) { deleteRemote(remote) }
                }
            case .failed:
                Button("Watch") { playRemote(remote) }
                Button("Retry download") { startDownload(remote) }
                if !deletingIDs.contains(remote.id) {
                    Button("Delete from card", role: .destructive) { deleteRemote(remote) }
                }
            case nil:
                Button("Watch") { playRemote(remote) }
                Button("Download") { startDownload(remote) }
                if !deletingIDs.contains(remote.id) {
                    Button("Delete from card", role: .destructive) { deleteRemote(remote) }
                }
            }
        }
    }

    private func libraryContent(localItems: [LocalMediaItem], remoteItems: [RemoteIntercomMediaItem]) -> some View {
        let days = LibraryDayGrouping.groups(
            localItems: localItems,
            remoteItems: remoteItems,
            calendar: calendar,
            locale: locale
        )
        let activeDay = selectedDay.flatMap { selection in days.first { $0.date == selection } } ?? days.first
        return VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Recordings")
                        .font(.title2.bold())
                    Text(remoteItems.isEmpty ? "Local videos · opening frame" : "iPhone and intercom recordings")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                presentationMenu
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 6)

            daySelector(days: days, activeDay: activeDay)
            if let activeDay {
                mediaCollection(activeDay.items, showFormat: canFormatCard)
            } else if canFormatCard {
                ScrollView {
                    formatCardButton.padding()
                }
            }

        }
        .task(id: days.map(\.date)) {
            if selectedDay == nil || !days.contains(where: { $0.date == selectedDay }) {
                selectedDay = days.first?.date
            }
        }
        .frame(maxWidth: 1100)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func daySelector(days: [LibraryDay], activeDay: LibraryDay?) -> some View {
        if let activeDay {
            Picker("Recording day", selection: Binding(
                get: { activeDay.date },
                set: { selectedDay = $0 }
            )) {
                ForEach(days) { day in
                    Text(day.label).tag(day.date)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 10)
            .accessibilityLabel("Recording day")
        }
    }

    @ViewBuilder private func mediaCollection(_ items: [LibraryMediaItem], showFormat: Bool) -> some View {
        if let baseCount = presentation.columnCount {
            let count = horizontalSizeClass == .regular ? baseCount + 2 : baseCount
            ScrollView {
                VStack(spacing: 16) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 12) {
                        ForEach(items) { item in
                            LibraryMediaCell(
                                item: item,
                                presentation: presentation,
                                downloadState: downloadState(for: item),
                                remoteThumbnail: remoteThumbnail(for: item),
                                requestThumbnail: requestThumbnail,
                                select: { actionItem = item }
                            )
                        }
                    }
                    if showFormat { formatCardButton }
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
        } else {
            List {
                ForEach(items) { item in
                    LibraryMediaCell(
                        item: item,
                        presentation: .list,
                        downloadState: downloadState(for: item),
                        remoteThumbnail: remoteThumbnail(for: item),
                        requestThumbnail: requestThumbnail,
                        select: { actionItem = item }
                    )
                }
                if showFormat {
                    formatCardButton
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private var formatCardButton: some View {
        Button { showFormatConfirmation = true } label: {
            HStack(spacing: 8) {
                if isFormattingCard { ProgressView() }
                Text("Formatear SD")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .systemRed))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.plain)
        .disabled(isFormattingCard || isDeletingAll)
        .accessibilityLabel(L10n.text("Formatear SD"))
    }

    private func downloadState(for item: LibraryMediaItem) -> IntercomDownloadUIState? {
        guard case let .remote(remote) = item else { return nil }
        return downloadStates[remote.id]
    }

    private func remoteThumbnail(for item: LibraryMediaItem) -> Data? {
        guard case let .remote(remote) = item else { return nil }
        return remoteThumbnails[remote.listingIndex]
    }

    private var presentationMenu: some View {
        Menu {
            ForEach(LibraryPresentation.allCases, id: \.rawValue) { option in
                Button {
                    presentation = option
                    presentationStore.save(option)
                } label: {
                    Label(option.accessibilityName, systemImage: option.systemImage)
                }
            }
        } label: {
            Image(systemName: presentation.systemImage)
                .frame(width: 44, height: 44)
                .background(R1Design.groupedSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .accessibilityLabel(presentation.accessibilityName)
    }
}

private struct LibraryMediaCell: View {
    let item: LibraryMediaItem
    let presentation: LibraryPresentation
    let downloadState: IntercomDownloadUIState?
    let remoteThumbnail: Data?
    let requestThumbnail: (RemoteIntercomMediaItem) -> Void
    let select: () -> Void
    @State private var thumbnailData: Data?

    private var localItem: LocalMediaItem? {
        if case let .local(item) = item { return item }
        return nil
    }

    private var remoteItem: RemoteIntercomMediaItem? {
        if case let .remote(item) = item { return item }
        return nil
    }

    var body: some View {
        Button(action: select) {
            Group {
                if presentation == .list {
                    HStack(spacing: 12) {
                        thumbnail.frame(width: 72, height: 52)
                        title
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        thumbnail.aspectRatio(4 / 3, contentMode: .fit)
                        Text(displayTitle).font(.caption2).lineLimit(2)
                        progressView
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .task(id: item.id) {
            if let remoteItem {
                thumbnailData = nil
                requestThumbnail(remoteItem)
                return
            }
            guard let localItem else {
                thumbnailData = nil
                return
            }
            thumbnailData = await LibraryThumbnailCache.shared.thumbnail(for: localItem)
        }
    }

    private static func remoteTitle(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = .current
        formatter.locale = .current
        formatter.timeZone = .current
        formatter.setLocalizedDateFormatFromTemplate("d MMM HH:mm")
        return formatter.string(from: date)
    }

    private var displayTitle: String {
        switch item {
        case let .local(item): item.title
        case let .remote(item): Self.remoteTitle(for: item.timestamp)
        }
    }

    private var capturedAt: Date { item.capturedAt }

    private var title: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(displayTitle).font(.headline)
            progressView
        }
    }

    @ViewBuilder private var progressView: some View {
        switch downloadState {
        case let .downloading(progress):
            HStack(spacing: 6) {
                if let progress {
                    ProgressView(value: progress)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .accessibilityLabel("Downloading recording")
        case let .failed(message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.orange)
        case nil:
            EmptyView()
        }
    }

    private var thumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(R1Design.raisedGroupedSurface)
            if let displayImageData = thumbnailData ?? remoteThumbnail,
               let image = UIImage(data: displayImageData),
               localItem != nil || remoteItem != nil {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: remoteItem == nil ? "video" : "video.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func formattedSize(_ bytes: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        return formatter.string(fromByteCount: Int64(clamping: bytes))
    }
}

#Preview("Empty") { LibraryView(state: .empty, retry: {}) }
#Preview("Loading") { LibraryView(state: .loading, retry: {}) }
#Preview("Content") { LibraryView(state: .content([LocalMediaItem(title: "23 dic 2026, 10:42", capturedAt: .now, duration: 0)]), retry: {}) }
#Preview("Error Dark") { LibraryView(state: .error(message: "Local library could not be read."), retry: {}).preferredColorScheme(.dark) }
