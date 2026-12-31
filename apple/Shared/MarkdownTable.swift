import SwiftUI

nonisolated extension NSAttributedString.Key {
    /// A `TableRow` on every line of a table.
    static let table = Self("noter.table")
}

/// The columns that all rows of a table share.
nonisolated struct TableGrid: Equatable {
    /// Widths with the room on both sides of the text.
    var columns: [CGFloat] = []
    var alignments: [NSTextAlignment] = []
    /// Too wide for the page: rows wrap inside their cells, and the row with the caret shows its Markdown.
    var wraps = false

    var width: CGFloat { columns.reduce(0, +) }
    func start(of column: Int) -> CGFloat { columns.prefix(column).reduce(0, +) }
}

/// One line of a table. Its text stays in the note as it is; the signs between cells become the space between columns.
nonisolated final class TableRow: NSObject {
    enum Kind { case header, separator, body }

    static let padding: CGFloat = 12
    static let margin: CGFloat = 8

    let kind: Kind
    let parts: TableParts
    /// What each cell shows, and how wide it is on one line.
    let texts: [NSAttributedString]
    let widths: [CGFloat]
    var (grid, isLast, height) = (TableGrid(), false, CGFloat(0))

    init(kind: Kind, parts: TableParts, texts: [NSAttributedString], widths: [CGFloat]) {
        (self.kind, self.parts, self.texts, self.widths) = (kind, parts, texts, widths)
    }

    /// The same line in a table whose columns have changed.
    func placed(in grid: TableGrid, isLast: Bool, scale: CGFloat) -> TableRow {
        let row = TableRow(kind: kind, parts: parts, texts: texts, widths: widths)
        (row.grid, row.isLast) = (grid, isLast)
        guard grid.wraps else { return row }
        row.height = texts.indices.map { texts[$0].boundingRect(with: CGSize(width: row.room(for: $0, scale: scale), height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil).height.rounded(.up) }.max() ?? 0
        return row
    }

    func room(for column: Int, scale: CGFloat) -> CGFloat { max(grid.columns[column] - 2 * Self.padding * scale, 1) }

    /// Where the text after the sign `gap` starts.
    func stop(after gap: Int, scale: CGFloat) -> CGFloat {
        guard gap < parts.cells.count else { return grid.width }
        let free = max(room(for: gap, scale: scale) - widths[gap], 0)
        let shift = switch grid.alignments[gap] {
        case .right: free
        case .center: free / 2
        default: CGFloat(0)
        }
        return grid.start(of: gap) + Self.padding * scale + shift
    }
}

/// Where the cells of a line are, counted from its start.
nonisolated struct TableParts: Equatable {
    private(set) var cells: [NSRange] = []
    /// Each `|` with the spaces after it.
    private(set) var gaps: [NSRange] = []
    private(set) var isSeparator = false

    init?(_ line: String) {
        let text = line.trimmingCharacters(in: .newlines) as NSString
        guard text.length > 1, text.character(at: 0) == Self.pipe else { return nil }
        let pipes = (0..<text.length).filter { text.character(at: $0) == Self.pipe && !Self.isEscaped($0, in: text) }
        for (i, pipe) in pipes.enumerated() {
            let end = i + 1 < pipes.count ? pipes[i + 1] : text.length
            let inside = NSRange(location: pipe + 1, length: end - pipe - 1)
            let content = text.substring(with: inside)
            let lead = content.prefix { $0 == " " || $0 == "\t" }.utf16.count
            if i > 0, end == text.length, lead == inside.length {
                gaps.append(NSRange(location: pipe, length: end - pipe))
            } else if lead == inside.length {
                // One space stays with the sign, so the caret has a place in an empty cell.
                let taken = min(lead, 1)
                gaps.append(NSRange(location: pipe, length: 1 + taken))
                cells.append(NSRange(location: pipe + 1 + taken, length: 0))
            } else {
                gaps.append(NSRange(location: pipe, length: 1 + lead))
                let length = content.trimmingCharacters(in: .whitespaces).utf16.count
                cells.append(NSRange(location: pipe + 1 + lead, length: length))
            }
        }
        isSeparator = !cells.isEmpty && cells.allSatisfy { text.substring(with: $0).wholeMatch(of: #/:?-+:?/#) != nil }
    }

    static let pipe: unichar = 124

    private static func isEscaped(_ at: Int, in text: NSString) -> Bool {
        var slashes = 0
        while at - slashes > 0, text.character(at: at - slashes - 1) == 92 { slashes += 1 }
        return slashes % 2 == 1
    }

    /// The cell with the caret, also when it stands before or after the text of the cell.
    func cell(at column: Int) -> Int { max(gaps.lastIndex { $0.location < column } ?? 0, 0) }
}

extension MarkdownStyle {
    /// Longer tables would be felt while typing, so they stay text.
    static let longestTable = 400

    /// Lines that start with `|` and belong together. The lines were styled as text before.
    func tables(at starts: [Int], in storage: NSTextStorage) {
        let text = storage.mutableString
        var done = 0
        for start in starts where start >= done {
            var lines = [text.lineRange(for: NSRange(location: start, length: 0))]
            while let first = lines.first, first.location > 0, let line = Self.tableLine(at: first.location - 1, in: storage) { lines.insert(line, at: 0) }
            while let last = lines.last, NSMaxRange(last) < text.length, let line = Self.tableLine(at: NSMaxRange(last), in: storage) { lines.append(line) }
            done = lines.last.map(NSMaxRange) ?? done
            table(lines, in: storage)
        }
    }

    private static func tableLine(at location: Int, in storage: NSTextStorage) -> NSRange? {
        let line = storage.mutableString.lineRange(for: NSRange(location: location, length: 0))
        guard storage.mutableString.character(at: line.location) == TableParts.pipe, storage.attribute(.block, at: line.location, effectiveRange: nil) == nil else { return nil }
        return line
    }

    private func table(_ lines: [NSRange], in storage: NSTextStorage) {
        let text = storage.mutableString
        guard !look.style.showsSigns, lines.count > 1, lines.count <= Self.longestTable, let separator = TableParts(text.substring(with: lines[1])), separator.isSeparator,
              var rows = rows(of: lines, in: storage) else {
            for line in lines {
                if storage.attribute(.table, at: line.location, effectiveRange: nil) != nil { restyle(line, of: storage) }
                storage.addAttribute(.font, value: look.mono, range: line)
            }
            return
        }
        let count = rows.map(\.parts.cells.count).max() ?? 0
        let marks = separator.cells.map { text.substring(with: NSRange(location: lines[1].location + $0.location, length: $0.length)) }
        var grid = TableGrid()
        grid.alignments = (0..<count).map { column in
            guard column < marks.count, marks[column].hasSuffix(":") else { return .left }
            return marks[column].hasPrefix(":") ? .center : .right
        }
        let natural = (0..<count).map { column in
            let widest = rows.filter { $0.kind != .separator && column < $0.widths.count }.map { $0.widths[column] }.max() ?? 0
            // In steps, so the whole table does not move with each letter of the widest cell.
            let step = 24 * look.scale
            return max((widest / step).rounded(.up), 1) * step + 2 * TableRow.padding * look.scale
        }
        grid.wraps = natural.reduce(0, +) > tableWidth
        grid.columns = grid.wraps ? Self.share(tableWidth, among: natural) : natural
        for (i, line) in lines.enumerated() {
            let isLast = i == lines.count - 1
            guard rows[i].grid != grid || rows[i].isLast != isLast else { continue }
            rows[i] = rows[i].placed(in: grid, isLast: isLast, scale: look.scale)
            let isTall = rows[i].kind != .separator && !grid.wraps
            let side = grid.wraps ? TableRow.padding : 0
            let style = look.paragraph(height: look.line(24) + (isTall ? TableRow.padding : 0), first: side, indent: side, tail: side, before: i == 0 ? TableRow.margin : 0, after: isLast ? TableRow.margin : 0)
            storage.addAttributes([.table: rows[i], .paragraphStyle: style], range: line)
        }
    }

    /// Rows that were not edited keep what was measured before.
    private func rows(of lines: [NSRange], in storage: NSTextStorage) -> [TableRow]? {
        var rows: [TableRow] = []
        for (i, line) in lines.enumerated() {
            let kind: TableRow.Kind = i == 0 ? .header : i == 1 ? .separator : .body
            if let old = storage.attribute(.table, at: line.location, effectiveRange: nil) as? TableRow {
                if old.kind == kind {
                    rows.append(old)
                    continue
                }
                restyle(line, of: storage)
            }
            guard let parts = TableParts(storage.mutableString.substring(with: line)) else { return nil }
            if kind == .header {
                storage.enumerateAttribute(.font, in: line) { value, part, _ in
                    if let font = value as? PlatformFont { storage.addAttribute(.font, value: MarkdownLook.adding(.bold, to: font), range: part) }
                }
            } else if kind == .separator {
                storage.addAttributes([.font: look.mono, .foregroundColor: Theme.secondary], range: line)
            }
            let texts = kind == .separator ? [] : parts.cells.map { shown(NSRange(location: line.location + $0.location, length: $0.length), of: storage) }
            rows.append(TableRow(kind: kind, parts: parts, texts: texts.map(\.text), widths: texts.map(\.width)))
        }
        return rows
    }

    /// The text of a cell without its hidden signs.
    private func shown(_ range: NSRange, of storage: NSTextStorage) -> (text: NSAttributedString, width: CGFloat) {
        let (text, style) = (NSMutableAttributedString(), NSMutableParagraphStyle())
        (style.minimumLineHeight, style.maximumLineHeight) = (look.line(22) * look.scale, look.line(22) * look.scale)
        var (labels, last) = (CGFloat(0), FieldLabel?.none)
        storage.enumerateAttributes(in: range) { attributes, part, _ in
            let label = attributes[.date] as? FieldLabel
            defer { last = label }
            if let label {
                guard label != last else { return }
                let font = MarkdownLayoutManager.dateFont(scale: look.scale)
                let name = NSAttributedString(string: label.text, attributes: [.font: font, .foregroundColor: label.quiet ? Theme.secondary : Theme.accent])
                labels += MarkdownLayoutManager.dateWidth(label, scale: look.scale) - name.size().width
                text.append(name)
            } else if attributes[.marker] == nil {
                text.append(storage.attributedSubstring(from: part))
            }
        }
        // Measured as it is drawn on one line, before it gets the lines of a cell.
        let width = text.size().width.rounded(.up) + labels
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return (text, width)
    }

    /// Narrow columns keep their width; the others share what is left.
    static func share(_ width: CGFloat, among natural: [CGFloat]) -> [CGFloat] {
        var (result, open, left) = (natural, Array(natural.indices), width)
        while !open.isEmpty {
            let fair = left / CGFloat(open.count)
            let small = open.filter { natural[$0] <= fair }
            guard !small.isEmpty else {
                for i in open { result[i] = fair }
                break
            }
            left -= small.reduce(0) { $0 + natural[$1] }
            open.removeAll { small.contains($0) }
        }
        return result
    }
}

// MARK: Drawing

nonisolated extension MarkdownLayoutManager {
    /// The row shows only its cells, not its text.
    func isDrawn(_ row: TableRow, at character: Int) -> Bool {
        (row.grid.wraps || row.kind == .separator) && (active.location == NSNotFound || !active.contains(character))
    }

    func rowRect(of line: NSRange, row: TableRow) -> CGRect {
        let first = glyphIndexForCharacter(at: line.location)
        let last = glyphIndexForCharacter(at: NSMaxRange(line) - 1)
        var rect = lineFragmentRect(forGlyphAt: first, effectiveRange: nil).union(lineFragmentRect(forGlyphAt: last, effectiveRange: nil))
        (rect.origin.x, rect.size.width) = (0, row.grid.width)
        let (before, after) = (row.kind == .header ? TableRow.margin * scale : 0, row.isLast ? TableRow.margin * scale : 0)
        (rect.origin.y, rect.size.height) = (rect.minY + before, rect.height - before - after)
        return rect
    }

    func drawTables(in characters: NSRange, at origin: CGPoint) {
        guard let storage = textStorage else { return }
        storage.enumerateAttribute(.table, in: characters) { value, part, _ in
            guard let row = value as? TableRow else { return }
            let line = storage.mutableString.lineRange(for: NSRange(location: part.location, length: 0))
            let rect = rowRect(of: line, row: row).offsetBy(dx: origin.x, dy: origin.y)
            let drawn = isDrawn(row, at: line.location)
            draw(row, in: rect, cells: drawn || !row.grid.wraps)
            guard drawn else { return }
            for (i, text) in row.texts.enumerated() {
                let place = CGRect(x: rect.minX + row.grid.start(of: i) + TableRow.padding * scale, y: rect.minY + TableRow.padding / 2 * scale, width: row.room(for: i, scale: scale), height: row.height)
                text.aligned(row.grid.alignments[i]).draw(with: place, options: .usesLineFragmentOrigin, context: nil)
            }
        }
    }

    /// Each row draws its part of the frame, so a long table does not have to be laid out to its end.
    private func draw(_ row: TableRow, in rect: CGRect, cells: Bool) {
        PlatformPath.clipped(to: rect) {
            var frame = rect
            if row.kind != .header { (frame.origin.y, frame.size.height) = (frame.minY - 30, frame.height + 30) }
            if !row.isLast { frame.size.height += 30 }
            let outline = PlatformPath.rounded(frame.insetBy(dx: 0.5, dy: 0.5), 8)
            if row.kind == .header {
                Theme.block.setFill()
                outline.fill()
            }
            let color = Theme.ring.withAlphaComponent(0.45)
            color.setStroke()
            outline.lineWidth = 1
            outline.stroke()
            color.setFill()
            if !row.isLast, row.kind != .separator { PlatformPath(rect: CGRect(x: rect.minX, y: rect.maxY - 1, width: rect.width, height: 1)).fill() }
            // Lines between columns would cross the Markdown of the row with the caret.
            guard cells else { return }
            for column in row.grid.columns.indices.dropFirst() {
                PlatformPath(rect: CGRect(x: (rect.minX + row.grid.start(of: column)).rounded(), y: rect.minY, width: 1, height: rect.height)).fill()
            }
        }
    }
}

nonisolated private extension NSAttributedString {
    func aligned(_ alignment: NSTextAlignment) -> NSAttributedString {
        guard alignment != .left, length > 0, let style = (attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return self }
        style.alignment = alignment
        let copy = NSMutableAttributedString(attributedString: self)
        copy.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: length))
        return copy
    }
}

// MARK: Editing

/// The table around the caret, as lines of text.
struct TableEdit {
    enum Action: CaseIterable { case rowAbove, rowBelow, deleteRow, columnBefore, columnAfter, deleteColumn, left, center, right }

    let range: NSRange
    private let lines: [String]
    private let starts: [Int]
    /// Where the caret is. The line under the header is row 1.
    let (row, column): (Int, Int)

    /// Nil when the caret is not in a table.
    init?(in storage: NSTextStorage, at location: Int) {
        let text = storage.mutableString
        guard text.length > 0 else { return nil }
        let line = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        func isTable(_ at: Int) -> Bool { at < storage.length && storage.attribute(.table, at: at, effectiveRange: nil) is TableRow }
        guard line.length > 0, isTable(line.location), let parts = TableParts(text.substring(with: line)) else { return nil }
        var ranges = [line]
        while let first = ranges.first, first.location > 0, isTable(first.location - 1) { ranges.insert(text.lineRange(for: NSRange(location: first.location - 1, length: 0)), at: 0) }
        while let last = ranges.last, isTable(NSMaxRange(last)) { ranges.append(text.lineRange(for: NSRange(location: NSMaxRange(last), length: 0))) }
        lines = ranges.map { text.substring(with: $0).trimmingCharacters(in: .newlines) }
        starts = ranges.map(\.location)
        range = NSRange(location: starts[0], length: starts[starts.count - 1] + lines[lines.count - 1].utf16.count - starts[0])
        row = starts.firstIndex(of: line.location) ?? 0
        column = min(parts.cell(at: location - line.location), max(parts.cells.count - 1, 0))
    }

    private func cells(_ row: Int) -> [NSRange] { TableParts(lines[row])?.cells ?? [] }
    private func place(_ row: Int, _ column: Int) -> NSRange? {
        let cells = cells(row)
        return cells.indices.contains(column) ? NSRange(location: starts[row] + cells[column].location, length: cells[column].length) : nil
    }

    /// The caret stands where the text of a cell starts, so there is nothing to delete before it.
    func startsCell(_ location: Int) -> Bool { place(row, column).map { location <= $0.location } ?? false }

    var isLastRow: Bool { row == lines.count - 1 }
    var rowRange: NSRange { NSRange(location: starts[row], length: lines[row].utf16.count) }
    var isEmptyRow: Bool { row > 1 && cells(row).allSatisfy { $0.length == 0 } }

    /// The cell before or after this one, in reading order. Nil after the last one.
    func neighbour(forward: Bool) -> NSRange? {
        let order = lines.indices.filter { $0 != 1 }.flatMap { row in cells(row).indices.map { (row, $0) } }
        guard let here = order.firstIndex(where: { $0 == (row, column) }) else { return nil }
        let next = here + (forward ? 1 : -1)
        return order.indices.contains(next) ? place(order[next].0, order[next].1) : nil
    }

    /// The same column in the row past the line under the header.
    func pastSeparator(down: Bool) -> Int? { place(down ? 2 : 0, column).map { $0.location } ?? (down ? nil : starts[0]) }
    var hasRows: Bool { lines.count > 2 }

    /// The new text of the table and where the caret goes in it.
    func applying(_ action: Action) -> (text: String, caret: Int)? {
        var rows = lines.map { line -> [String] in
            let cells = TableParts(line)?.cells ?? []
            return cells.map { (line as NSString).substring(with: $0) }
        }
        let width = rows.map(\.count).max() ?? 0
        // Rows with fewer cells get the missing ones, or a new column would land in the wrong place.
        for i in rows.indices { rows[i] += Array(repeating: i == 1 ? "---" : "", count: width - rows[i].count) }
        var (row, column) = (row, column)
        switch action {
        case .rowAbove:
            (row, column) = (max(row, 2), 0)
            rows.insert(Array(repeating: "", count: width), at: row)
        case .rowBelow:
            (row, column) = (max(row, 1) + 1, 0)
            rows.insert(Array(repeating: "", count: width), at: row)
        case .deleteRow:
            guard row > 1 else { return nil }
            rows.remove(at: row)
            row = row < rows.count ? row : row == 2 ? 0 : row - 1
        case .columnBefore, .columnAfter:
            if action == .columnAfter { column += 1 }
            for i in rows.indices { rows[i].insert(i == 1 ? "---" : "", at: column) }
        case .deleteColumn:
            guard width > 1 else { return nil }
            for i in rows.indices { rows[i].remove(at: column) }
            column = min(column, width - 2)
        case .left: rows[1][column] = "---"
        case .center: rows[1][column] = ":---:"
        case .right: rows[1][column] = "---:"
        }
        let text = rows.map { "| " + $0.joined(separator: " | ") + " |" }
        let line = text[row] as NSString
        let before = text.prefix(row).reduce(0) { $0 + $1.utf16.count + 1 }
        let caret = TableParts(line as String)?.cells[column].location ?? 0
        return (text.joined(separator: "\n"), before + caret)
    }
}

extension TableEdit.Action {
    var name: String {
        switch self {
        case .rowAbove: tr("Add row above")
        case .rowBelow: tr("Add row below")
        case .deleteRow: tr("Delete row")
        case .columnBefore: tr("Add column before")
        case .columnAfter: tr("Add column after")
        case .deleteColumn: tr("Delete column")
        case .left: tr("Align left")
        case .center: tr("Align center")
        case .right: tr("Align right")
        }
    }

    var symbol: String {
        switch self {
        case .rowAbove: "arrow.up.to.line"
        case .rowBelow: "arrow.down.to.line"
        case .columnBefore: "arrow.left.to.line"
        case .columnAfter: "arrow.right.to.line"
        case .deleteRow, .deleteColumn: "trash"
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        }
    }
}
