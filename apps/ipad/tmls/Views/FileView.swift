import PDFKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// How a file is shown, by its name
enum FileKind {
    case picture, pdf, markdown, text

    init(name: String) {
        let ending = (name as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ending)
        self = if ["md", "markdown"].contains(ending) { .markdown }
            else if type?.conforms(to: .pdf) == true { .pdf }
            else if type?.conforms(to: .image) == true, ending != "svg" { .picture }
            else { .text }
    }

    var symbol: String {
        switch self {
        case .picture: "photo"
        case .pdf: "doc.richtext"
        case .markdown: "doc.text"
        case .text: "doc"
        }
    }
}

/// A file that has been read and is ready to be drawn
private enum FileContent: @unchecked Sendable {
    case picture(UIImage)
    case pdf(PDFDocument)
    case page([MarkdownBlock])
    case text(NSAttributedString)
    /// Not one of these; Quick Look may know it
    case other

    private static let mostText = 2_000_000

    /// Takes its time: not on the main thread
    static func read(_ url: URL) async -> FileContent {
        let kind = FileKind(name: url.lastPathComponent)
        switch kind {
        case .picture:
            // As large as is of use when zoomed in, not the 100 megapixels it may have
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 6000] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return .other }
            return .picture(UIImage(cgImage: image))
        case .pdf:
            return PDFDocument(url: url).map(FileContent.pdf) ?? .other
        case .markdown, .text:
            guard let data = try? Data(contentsOf: url), !data.prefix(8000).contains(0) else { return .other }
            var text = String(decoding: data.prefix(mostText), as: UTF8.self)
            if data.count > mostText { text += "\n… cut here. Share the file to see the rest." }
            return kind == .markdown ? .page(MarkdownBlock.blocks(of: text)) : .text(CodeColours.coloured(text, name: url.lastPathComponent))
        }
    }
}

struct FileView: View {
    @Environment(\.theme) private var theme
    @Environment(\.codeType) private var codeType
    @Environment(\.chatType) private var chatType
    let file: HostFile
    let session: SessionModel
    @Binding var local: URL?
    @Environment(WindowModel.self) private var window
    @State private var content: FileContent?
    @State private var part = 0.0
    @State private var problem: String?
    @State private var wanted = false
    @State private var preview: URL?

    /// More than this only after a tap
    private static let small = 4 << 20

    var body: some View {
        Group {
            if let content {
                view(of: content)
            } else if let problem {
                ContentUnavailableView {
                    Label("Not loaded", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(problem)
                } actions: {
                    Button("Try again") { Task { await load() } }
                }
            } else if file.size > Self.small, !wanted {
                ContentUnavailableView {
                    Label(file.name, systemImage: FileKind(name: file.name).symbol)
                } actions: {
                    Button("Load \(Int64(file.size).formatted(.byteCount(style: .file)))") { wanted = true }.prominent()
                }
            } else {
                ProgressView(value: part).frame(maxWidth: 240).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task { await load() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ground(theme.page)
        .quickLookPreview($preview)
        .environment(\.openURL, OpenURLAction { url in
            guard let path = FileLink.path(of: url) else { return .systemAction }
            // In a file a path starts where the file is
            let fixed = path.hasPrefix("/") || path.hasPrefix("~")
            window.stops.append(.named(fixed ? path : ((file.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(path)))
            return .handled
        })
    }

    @ViewBuilder private func view(of content: FileContent) -> some View {
        switch content {
        case let .picture(image):
            ZoomView(image: image).ignoresSafeArea(edges: .bottom).accessibilityLabel(file.name).accessibilityIdentifier("picture")
        case let .pdf(document):
            PDFPages(document: document).ignoresSafeArea(edges: .bottom)
        case let .page(blocks):
            ScrollView {
                MarkdownView(blocks: blocks)
                    .frame(maxWidth: ChatPane.width, alignment: .leading)
                    .dynamicTypeSize(chatType)
                    .padding(20)
                    .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("page")
        case let .text(text):
            CodeText(text: text, size: min(codeType.scaled(17), 48), ground: theme.page.ui).ignoresSafeArea(edges: .bottom).accessibilityIdentifier("code")
        case .other:
            ContentUnavailableView {
                Label("No view for this kind of file", systemImage: "doc.questionmark")
            } actions: {
                Button("Open with Quick Look") { preview = local }
            }
        }
    }

    private func load() async {
        (problem, part) = (nil, 0)
        do {
            let url = try await session.load(file) { part = $0 }
            let read = await FileContent.read(url)
            try Task.checkCancellation()
            (content, local) = (read, url)
        } catch is CancellationError {
        } catch {
            problem = SessionModel.words(for: error)
        }
    }
}

/// A picture that fits, and gets larger with two fingers or a double tap
private struct ZoomView: UIViewRepresentable {
    let image: UIImage

    final class Scroller: UIScrollView, UIScrollViewDelegate {
        private let picture: UIImageView
        private var laidOut = CGSize.zero

        init(image: UIImage) {
            picture = UIImageView(image: image)
            super.init(frame: .zero)
            delegate = self
            addSubview(picture)
            contentSize = image.size
            (showsHorizontalScrollIndicator, showsVerticalScrollIndicator) = (false, false)
            contentInsetAdjustmentBehavior = .never
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { fatalError("not from a file") }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let size = picture.image?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return }
            if laidOut != bounds.size {
                let fitted = zoomScale <= minimumZoomScale || laidOut == .zero
                laidOut = bounds.size
                minimumZoomScale = min(bounds.width / size.width, bounds.height / size.height)
                maximumZoomScale = max(4, minimumZoomScale * 6)
                if fitted || zoomScale < minimumZoomScale { zoomScale = minimumZoomScale }
            }
            // In the middle while it is smaller than the panel
            let (x, y) = (max(0, (bounds.width - contentSize.width) / 2), max(0, (bounds.height - contentSize.height) / 2))
            let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != inset { contentInset = inset }
        }

        func viewForZooming(in _: UIScrollView) -> UIView? { picture }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            if zoomScale > minimumZoomScale * 1.01 { return setZoomScale(minimumZoomScale, animated: true) }
            let (at, scale) = (tap.location(in: picture), minimumZoomScale * 3)
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    func makeUIView(context: Context) -> Scroller { Scroller(image: image) }
    func updateUIView(_: Scroller, context: Context) {}
}

private struct PDFPages: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = document
        return view
    }

    func updateUIView(_: PDFView, context: Context) {}
}

/// Long text: only what is in sight is laid out, and Cmd-F finds in it
private struct CodeText: UIViewRepresentable {
    let text: NSAttributedString
    let size: CGFloat
    let ground: UIColor

    final class Coordinator { var size: CGFloat = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isFindInteractionEnabled = true
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 30, right: 12)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.backgroundColor = ground
        guard context.coordinator.size != size else { return }
        context.coordinator.size = size
        let sized = NSMutableAttributedString(attributedString: text)
        sized.addAttribute(.font, value: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), range: NSRange(location: 0, length: sized.length))
        // What is on top stays there
        let top = view.closestPosition(to: CGPoint(x: 0, y: view.contentOffset.y)).map { view.offset(from: view.beginningOfDocument, to: $0) }
        view.attributedText = sized
        if let top, top > 0 { view.scrollRangeToVisible(NSRange(location: min(top, sized.length), length: 0)) }
    }
}

/// Comments, texts, numbers and the common words of most languages. Not a parser.
enum CodeColours {
    private static let most = 400_000
    private static let words = """
        as async await break case catch class const continue def default defer do elif else enum except export extends extension \
        false fi final finally fn for from func function guard if impl import in interface is let loop match mod mut new nil none \
        None not null or and pass private protocol pub public raise return self Self static struct super switch then this throw \
        throws trait true True False try type typealias use var void where while with yield done esac echo local \
        SELECT FROM WHERE INSERT INTO UPDATE DELETE CREATE ALTER TABLE DROP JOIN LEFT ON GROUP ORDER BY LIMIT VALUES SET AND OR NOT NULL
        """.split(separator: " ").joined(separator: "|")

    static func coloured(_ text: String, name: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.foregroundColor: UIColor.label])
        guard text.utf16.count < most, let pattern = pattern(for: (name as NSString).pathExtension.lowercased()),
              let search = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return result }
        let colours = CodeTone.all.map(\.ui)
        search.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, _ in
            guard let match else { return }
            for (at, colour) in colours.enumerated() where match.range(at: at + 1).location != NSNotFound {
                result.addAttribute(.foregroundColor, value: colour, range: match.range(at: at + 1))
            }
        }
        return result
    }

    /// Four groups: comment, text, number, word. None for prose and logs.
    private static func pattern(for ending: String) -> String? {
        let comment: String
        switch ending {
        case "py", "sh", "bash", "zsh", "rb", "yaml", "yml", "toml", "conf", "cfg", "ini", "r", "pl": comment = #"(?:^|\s)#.*$"#
        case "sql", "lua", "hs": comment = "--.*$"
        case "html", "xml", "svg", "plist": comment = #"<!--[\s\S]*?-->"#
        case "swift", "rs", "js", "ts", "jsx", "tsx", "java", "kt", "c", "h", "cpp", "hpp", "cc", "cs", "go", "css", "scss", "php", "m", "json":
            comment = #"//.*$|/\*[\s\S]*?\*/"#
        default: return nil
        }
        // In Rust a single ' starts a lifetime
        let single = ending == "rs" ? "" : #"|'(?:\\.|[^'\\\n])*'"#
        return #"(\#(comment))|("(?:\\.|[^"\\\n])*"\#(single))|(\b\d[\w.]*\b)|(\b(?:\#(words))\b)"#
    }
}
