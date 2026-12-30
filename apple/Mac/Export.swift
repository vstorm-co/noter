import AppKit
import NoterCore
import UniformTypeIdentifiers

/// A note on paper: the same look as in the editor, always in light colours, with the title above.
final class PrintedNote: NSTextView {
    /// Smaller than on screen, as in a printed document.
    private static let look = MarkdownLook(scale: 11.5 / MarkdownStyle.size)
    private static let margin: CGFloat = 56
    private let engine: MarkdownEngine

    static func paper() -> NSPrintInfo {
        let info = NSPrintInfo(dictionary: NSPrintInfo.shared.dictionary() as? [NSPrintInfo.AttributeKey: Any] ?? [:])
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (margin, margin, margin, margin)
        (info.horizontalPagination, info.verticalPagination) = (.fit, .automatic)
        (info.isHorizontallyCentered, info.isVerticallyCentered) = (false, false)
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true
        return info
    }

    /// `pictures` are those of the links in the note, by the name in the link.
    init(title: String, body: String, pictures: [String: NSImage], paper: NSPrintInfo) {
        let width = paper.paperSize.width - paper.leftMargin - paper.rightMargin
        engine = MarkdownEngine(width: width)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 10), textContainer: engine.container)
        appearance = NSAppearance(named: .aqua)
        (isVerticallyResizable, isHorizontallyResizable, drawsBackground) = (true, false, false)
        maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        textContainerInset = .zero
        engine.layout.allowsNonContiguousLayout = false
        engine.picture = { target, _ in pictures[target.name] }
        engine.forgetCaret()
        let text = Self.text(title: title, body: body)
        engine.prepare(for: text)
        string = text
        engine.set(look: Self.look)
        engine.layout.ensureLayout(for: engine.container)
        sizeToFit()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    /// Many notes from other apps repeat their name in the first line.
    static func text(title: String, body: String) -> String {
        let start = body.drop { $0.isNewline || $0 == " " }
        return start.prefix { !$0.isNewline } == "# \(title)" ? String(start) : "# \(title)\n\n\(start)"
    }

    /// What the note shows, so that pictures can be loaded before the first page is drawn.
    static func pictures(in body: String) -> [LinkTarget] {
        let engine = MarkdownEngine(width: 400)
        var found: [LinkTarget] = []
        engine.picture = { target, _ in
            found.append(target)
            return nil
        }
        engine.prepare(for: body)
        engine.storage.setAttributedString(NSAttributedString(string: body))
        return found
    }

    /// A picture hangs below its line, so the system does not know that the page must not end in it.
    override func adjustPageHeightNew(_ bottom: UnsafeMutablePointer<CGFloat>, top: CGFloat, bottom proposed: CGFloat, limit: CGFloat) {
        super.adjustPageHeightNew(bottom, top: top, bottom: proposed, limit: limit)
        let end = bottom.pointee
        engine.storage.enumerateAttribute(.picture, in: NSRange(location: 0, length: engine.storage.length)) { value, range, stop in
            guard let image = value as? NSImage else { return }
            let line = engine.layout.lineFragmentRect(forGlyphAt: engine.layout.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            let lowest = line.maxY + 6 + MarkdownStyle.pictureSize(image, width: engine.container.size.width).height
            // One that is taller than a page has to be cut somewhere.
            if line.minY > top, line.minY < end, lowest > end {
                bottom.pointee = line.minY
                stop.pointee = true
            }
        }
    }

    override var pageHeader: NSAttributedString { NSAttributedString() }

    override var pageFooter: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        return NSAttributedString(string: "\(NSPrintOperation.current?.currentPage ?? 1)", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.gray, .paragraphStyle: style])
    }

    func operation(_ paper: NSPrintInfo) -> NSPrintOperation {
        let operation = NSPrintOperation(view: self, printInfo: paper)
        operation.showsProgressPanel = false
        return operation
    }

    func write(to file: URL, paper: NSPrintInfo) -> Bool {
        paper.jobDisposition = .save
        paper.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = file
        let operation = operation(paper)
        operation.showsPrintPanel = false
        return operation.run()
    }
}

extension AppModel {
    enum ExportKind { case markdown, folder, pdf }

    func export(_ path: String, as kind: ExportKind) async {
        await saveNow()
        let title = Self.title(of: path)
        if kind == .folder {
            let panel = NSOpenPanel()
            (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
            panel.prompt = tr("Export")
            panel.message = tr("A folder with the note and its files will be made here.")
            guard panel.runModal() == .OK, let place = panel.url?.path(percentEncoded: false) else { return }
            if let folder = await attempt(.reading(path), { try $0.exportNote(path: path, to: place) }) { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: folder)]) }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [kind == .pdf ? .pdf : UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText]
        panel.nameFieldStringValue = title
        guard panel.runModal() == .OK, let file = panel.url else { return }
        await export(path, as: kind, to: file)
    }

    func export(_ path: String, as kind: ExportKind, to file: URL) async {
        guard let text = await attempt(.reading(path), { try $0.read(path: path) }) else { return }
        if kind == .pdf {
            let paper = PrintedNote.paper()
            if await !printed(path, text, on: paper).write(to: file, paper: paper) { message = tr("The PDF could not be written.") }
        } else {
            do { try Data(text.utf8).write(to: file, options: .atomic) } catch { message = error.localizedDescription }
        }
    }

    func printNote() async {
        await saveNow()
        guard let document else { return }
        let paper = PrintedNote.paper()
        let view = await printed(document.path, document.text, on: paper)
        view.operation(paper).run()
    }

    private func printed(_ path: String, _ text: String, on paper: NSPrintInfo) async -> PrintedNote {
        let body = splitNote(text: text).body
        var images: [String: NSImage] = [:]
        for target in PrintedNote.pictures(in: body) where images[target.name] == nil { images[target.name] = await loadPicture(target, from: path) }
        return PrintedNote(title: Self.title(of: path), body: body, pictures: images, paper: paper)
    }
}
