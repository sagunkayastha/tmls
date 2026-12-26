import SwiftUI

/// The files of the open chat: what it changed or named, newest first. A tap opens one here. Nothing is read before it is wanted, and nothing is ever written.
struct FilesPanel: View {
    @Environment(\.theme) private var theme
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        @Bindable var window = window
        NavigationStack(path: $window.stops) {
            Group {
                if let session = app.session(window.open) {
                    SessionFilesView(session: session).id(session.id)
                } else {
                    ContentUnavailableView("No session is open", systemImage: "folder")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ground(theme.page)
            .navigationTitle("Files")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { PanelBar(window: window) }
            .navigationDestination(for: FileStop.self) { stop in
                // A link can put another file in the same place: a new page, not the old one's content
                if let session = app.session(window.open) { StopView(stop: stop, session: session).id(stop) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files")
    }
}

/// On every page of the panel
private struct PanelBar: ToolbarContent {
    let window: WindowModel
    var share: URL?

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            if let share { ShareLink(item: share) { BarLabel("Share", "square.and.arrow.up") }.tint(Color.primary).accessibilityIdentifier("shareFile") }
            Button { withAnimation(.smooth(duration: 0.3)) { window.filesFill.toggle() } } label: {
                BarLabel(window.filesFill ? "Beside the chat" : "Full screen",
                         window.filesFill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .tint(Color.primary)
            .accessibilityIdentifier("fillFiles")
            Button { withAnimation(.snappy(duration: 0.3)) { window.closeFiles() } } label: { BarLabel("Close", "xmark") }
                .tint(Color.primary)
                .accessibilityIdentifier("closeFiles")
        }
    }
}

private struct SessionFilesView: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window
    @State private var files: [HostFile]?
    @State private var problem: String?

    var body: some View {
        List {
            if let problem { Text(problem).font(.subheadline) }
            ForEach(files ?? [], id: \.path) { FileRow(file: $0) }
        }
        .overlay {
            if files == nil, problem == nil { ProgressView() }
            if files?.isEmpty == true {
                ContentUnavailableView("No files yet", systemImage: "doc", description: Text("What this chat makes, changes or names comes up here."))
            }
        }
        .refreshable { await load() }
        // Each time it opens: Claude may have written more
        .task(id: window.showsFiles) { if window.showsFiles { await load() } }
    }

    private func load() async {
        do {
            let new = try await session.files()
            withAnimation(files == nil ? nil : .smooth) { (files, problem) = (new, nil) }
        } catch is CancellationError {
        } catch {
            problem = SessionModel.words(for: error)
        }
    }
}

private struct FileRow: View {
    let file: HostFile

    var body: some View {
        NavigationLink(value: FileStop.file(file)) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name).lineLimit(2)
                    Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            } icon: {
                Image(systemName: FileKind(name: file.name).symbol).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("file \(file.name)")
    }

    private var detail: String {
        let age = Date(timeIntervalSince1970: Double(file.modified)).formatted(.relative(presentation: .named))
        let words = [age, Int64(file.size).formatted(.byteCount(style: .file))]
        let folder = ((file.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return ((folder.isEmpty ? [] : [folder]) + words).joined(separator: ", ")
    }
}

/// One page of the panel: a file, or what a link in a reply leads to
private struct StopView: View {
    let stop: FileStop
    let session: SessionModel
    @Environment(WindowModel.self) private var window
    @State private var found: HostFile?
    @State private var problem: String?
    /// The file on this iPad, once it was read
    @State private var local: URL?

    var body: some View {
        Group {
            switch stop {
            case let .file(file):
                FileView(file: file, session: session, local: $local)
            case let .named(path):
                if let found {
                    FileView(file: found, session: session, local: $local)
                } else if let problem {
                    ContentUnavailableView {
                        Label("Cannot open it", systemImage: "questionmark.folder")
                    } description: {
                        Text("\(path)\n\(problem)")
                    } actions: {
                        Button("Try again") { Task { await find(path) } }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).task { await find(path) }
                }
            }
        }
        .navigationTitle((path as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { PanelBar(window: window, share: local) }
    }

    private var path: String {
        switch stop {
        case let .named(path): path
        case let .file(file): file.path
        }
    }

    private func find(_ path: String) async {
        problem = nil
        do {
            let file = try await session.find(path)
            if file.folder { problem = "This is a folder, not a file." } else { found = file }
        } catch { problem = SessionModel.words(for: error) }
    }
}
