import SwiftUI

/// The files of the open session: what it changed or named, then the folder it is in. A tap opens
/// one here. Nothing is read before it is wanted, and nothing is ever written.
struct FilesPanel: View {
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
            if let share { ShareLink(item: share).accessibilityIdentifier("shareFile") }
            Button(window.filesFill ? "Beside the chat" : "Full screen",
                   systemImage: window.filesFill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                withAnimation(.snappy(duration: 0.3)) { window.filesFill.toggle() }
            }
            .accessibilityIdentifier("fillFiles")
            Button("Close", systemImage: "xmark") { withAnimation(.snappy(duration: 0.3)) { window.closeFiles() } }
                .accessibilityIdentifier("closeFiles")
        }
    }
}

private struct SessionFilesView: View {
    let session: SessionModel
    @Environment(WindowModel.self) private var window
    @State private var found: SessionFiles?
    @State private var entries: [HostFile] = []
    @State private var problem: String?
    @State private var all = false
    private static let few = 12

    var body: some View {
        List {
            if let problem { Text(problem).font(.subheadline) }
            if let found {
                Section("Changed or named by \(session.row.name)") {
                    if found.files.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(all ? found.files : Array(found.files.prefix(Self.few)), id: \.path) { FileRow(file: $0, showsFolder: true) }
                    if found.files.count > Self.few {
                        Button(all ? "Show less" : "\(found.files.count - Self.few) more") { withAnimation(.smooth) { all.toggle() } }
                    }
                }
                Section {
                    ForEach(entries, id: \.path) { FileRow(file: $0, showsFolder: false) }
                } header: {
                    Text(found.folder).textCase(nil).lineLimit(1).truncationMode(.head)
                }
            }
        }
        .overlay { if found == nil, problem == nil { ProgressView() } }
        .refreshable { await load() }
        // Each time it opens: Claude may have written more
        .task(id: window.showsFiles) { if window.showsFiles { await load() } }
    }

    private func load() async {
        do {
            let new = try await session.files()
            let inside = try await session.folder(new.folder)
            withAnimation(found == nil ? nil : .smooth) { (found, entries, problem) = (new, inside, nil) }
        } catch is CancellationError {
        } catch {
            problem = SessionModel.words(for: error)
        }
    }
}

private struct FolderView: View {
    let path: String
    let session: SessionModel
    @State private var entries: [HostFile]?
    @State private var problem: String?

    var body: some View {
        List {
            if let problem { Text(problem).font(.subheadline) }
            ForEach(entries ?? [], id: \.path) { FileRow(file: $0, showsFolder: false) }
        }
        .overlay {
            if entries == nil, problem == nil { ProgressView() }
            if entries?.isEmpty == true { ContentUnavailableView("Nothing in here", systemImage: "folder") }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        do { (entries, problem) = (try await session.folder(path), nil) } catch { problem = SessionModel.words(for: error) }
    }
}

private struct FileRow: View {
    let file: HostFile
    let showsFolder: Bool

    var body: some View {
        NavigationLink(value: file.folder ? FileStop.folder(file.path) : .file(file)) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name).lineLimit(2)
                    if !file.folder { Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                }
            } icon: {
                Image(systemName: file.folder ? "folder.fill" : FileKind(name: file.name).symbol)
                    .foregroundStyle(file.folder ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
        }
        .accessibilityIdentifier("file \(file.name)")
    }

    private var detail: String {
        let age = Date(timeIntervalSince1970: Double(file.modified)).formatted(.relative(presentation: .named))
        let words = [age, Int64(file.size).formatted(.byteCount(style: .file))]
        let folder = ((file.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return ((showsFolder && !folder.isEmpty ? [folder] : []) + words).joined(separator: ", ")
    }
}

/// One page of the panel: a folder, a file, or what a link in a reply leads to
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
            case let .folder(path):
                FolderView(path: path, session: session)
            case let .file(file):
                FileView(file: file, session: session, local: $local)
            case let .named(path):
                if let found {
                    if found.folder {
                        FolderView(path: found.path, session: session)
                    } else {
                        FileView(file: found, session: session, local: $local)
                    }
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
        case let .folder(path), let .named(path): path
        case let .file(file): file.path
        }
    }

    private func find(_ path: String) async {
        problem = nil
        do { found = try await session.find(path) } catch { problem = SessionModel.words(for: error) }
    }
}
