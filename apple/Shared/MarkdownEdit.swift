import Foundation
import NoterCore

extension UndoManager {
    /// What comes next is undone on its own. The system opens a group only once for each event, so a closed one needs a successor;
    /// the end of the event closes it.
    func startNewGroup() {
        guard groupsByEvent, groupingLevel == 1 else { return }
        endUndoGrouping()
        beginUndoGrouping()
    }
}

/// Edits of Markdown that both editors make. They only say what to replace; the editor does it and can undo it.
enum MarkdownEdit {
    struct Replacement {
        let range: NSRange
        let text: String
    }

    /// What ends a word such as `@tomorrow`, next to a new line.
    static func endsWord(_ typed: String) -> Bool { typed.count == 1 && " \t,.;:!?)".contains(typed) }

    /// The date for a word such as `@tomorrow` that ends here.
    static func date(in text: NSString, endingAt end: Int, today: String = Day.iso()) -> Replacement? {
        guard end <= text.length else { return nil }
        // Longer than every word that names a day. Most words end here, without a look at the line.
        let start = max(0, end - 16)
        guard text.range(of: "@", options: .literal, range: NSRange(location: start, length: end - start)).location != NSNotFound else { return nil }
        let line = text.lineRange(for: NSRange(location: end, length: 0))
        let found = try? readTypedDate(line: text.substring(with: line).trimmingCharacters(in: .newlines), column: UInt32(end - line.location), today: today)
        return found.map { Replacement(range: NSRange(location: end - Int($0.length), length: Int($0.length)), text: $0.text) }
    }

    /// The same in the text of a card, whose first line is a task in the file.
    static func date(inCard text: String, endingAt end: Int, today: String = Day.iso()) -> Replacement? {
        let task = "- [ ] "
        let found = date(in: (task + text) as NSString, endingAt: end + task.utf16.count, today: today)
        return found.map { Replacement(range: NSRange(location: $0.range.location - task.utf16.count, length: $0.range.length), text: $0.text) }
    }

    static func toggleCheckbox(in text: NSString, at location: Int) -> Replacement {
        let line = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        let content = text.substring(with: line)
        if let found = content.firstMatch(of: #/^[ \t]*[-*+] \[([ xX/-])\] /#) {
            let mark = NSRange(found.1.startIndex..<found.1.endIndex, in: content)
            return Replacement(range: NSRange(location: line.location + mark.location, length: 1), text: found.1 == " " || found.1 == "/" ? "x" : " ")
        }
        let bullet = content.firstMatch(of: #/^[ \t]*[-*+] /#)
        let at = line.location + (bullet.map { ($0.0 as Substring).utf16.count } ?? content.prefix { $0 == " " || $0 == "\t" }.utf16.count)
        return Replacement(range: NSRange(location: at, length: 0), text: bullet == nil ? "- [ ] " : "[ ] ")
    }

    /// Adds the mark around the selection or the word at the caret, or takes it away. Also says what is selected afterwards.
    static func wrap(_ caret: NSRange, of text: NSString, in mark: String) -> (range: NSRange, text: String, selection: NSRange) {
        let size = mark.utf16.count
        var range = caret
        if caret.length == 0 {
            let letters = CharacterSet.alphanumerics
            func isWord(_ at: Int) -> Bool { UnicodeScalar(text.character(at: at)).map(letters.contains) ?? true }
            while range.location > 0, isWord(range.location - 1) { range = NSRange(location: range.location - 1, length: range.length + 1) }
            while NSMaxRange(range) < text.length, isWord(NSMaxRange(range)) { range.length += 1 }
        }
        let inside = text.substring(with: range)
        let outer = NSRange(location: range.location - size, length: range.length + 2 * size)
        // "*" also touches the inside of "**", which is another mark.
        func isMarked(_ range: NSRange) -> Bool {
            guard range.location >= 0, NSMaxRange(range) <= text.length else { return false }
            let found = text.substring(with: range)
            return found.hasPrefix(mark) && found.hasSuffix(mark)
        }
        let longer = NSRange(location: outer.location - 1, length: outer.length + 2)
        let isInBold = mark == "*" && isMarked(longer) && !isMarked(NSRange(location: outer.location - 2, length: outer.length + 4))
        if isMarked(outer), !isInBold { return (outer, inside, NSRange(location: caret.location - size, length: caret.length)) }
        return (range, mark + inside + mark, NSRange(location: caret.location + size, length: caret.length))
    }

    /// What Return does in a line.
    enum Return: Equatable {
        case plain
        case insert(String)
        /// Takes away the sign that opens the line, so the quote ends.
        case removeStart(Int)
        /// The item is empty: it goes one level up or out of the list.
        case leaveItem(ListItem)
        case newItem(String, isNumbered: Bool)
    }

    static func afterReturn(in content: String, column: Int, isCode: Bool) -> Return {
        let lead = String(content.prefix { $0 == " " || $0 == "\t" })
        if isCode { return .insert("\n" + (column >= lead.utf16.count ? lead : "")) }
        if content.hasPrefix(">"), column > 0 {
            return content.dropFirst().allSatisfy { $0 == " " } ? .removeStart(content.utf16.count) : .insert("\n> ")
        }
        guard let item = ListItem(content), column >= item.length else { return .plain }
        return content.utf16.count == item.length ? .leaveItem(item) : .newItem(item.next(lead: lead), isNumbered: item.number != nil)
    }

    // MARK: Lists

    /// Where an item goes when it moves under the text of the item above it, or back to the level of its parent.
    static func indent(of item: ListItem, in line: NSRange, of text: NSString, shifted right: Bool) -> Int {
        var (indent, at) = (right ? item.indent : 0, line.location)
        while at > 0 {
            let above = text.lineRange(for: NSRange(location: at - 1, length: 0))
            let content = text.substring(with: above).trimmingCharacters(in: .newlines)
            guard !content.isEmpty else { break }
            if let other = ListItem(content), right ? other.indent <= item.indent : other.indent < item.indent {
                if !right { indent = other.indent } else if other.indent == item.indent { indent = other.indent + other.bullet.utf16.count }
                break
            }
            at = above.location
        }
        return indent
    }

    struct Renumbering {
        fileprivate(set) var places: [NSRange] = []
        fileprivate(set) var texts: [String] = []
        /// Lines after the change that are new or whose text moved sideways. Everything else keeps its look.
        fileprivate(set) var moved: [NSRange] = []
        fileprivate(set) var caretShift = 0
    }

    /// Corrects the numbers of the list around `location`. `added` starts a new item at the caret, in the same change,
    /// because laying the list out once for the new line and again for the numbers takes twice as long.
    static func renumber(_ text: NSString, at location: Int, caret: NSRange, adding added: String? = nil) -> Renumbering? {
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        /// Nil when the line is not part of the list; an item without a marker continues the one above it.
        func read(_ line: NSRange) -> (range: NSRange, item: ListItem?)? {
            var content = text.substring(with: line)
            // Reading a string of the system letter by letter is several times slower.
            content.makeContiguousUTF8()
            if let item = ListItem(content) { return (line, item) }
            return content.first == " " && content.contains { !$0.isWhitespace } ? (line, nil) : nil
        }
        guard let start = read(line) else { return nil }
        var above: [(range: NSRange, item: ListItem?)] = []
        var at = line.location
        while at > 0, let found = read(text.lineRange(for: NSRange(location: at - 1, length: 0))) {
            above.append(found)
            at = found.range.location
        }
        var lines = above.reversed() + [start]
        let new = added.flatMap { ListItem($0) }
        let split = lines.count
        if new != nil { lines.append((NSRange(location: NSMaxRange(line), length: 0), new)) }
        at = NSMaxRange(line)
        while at < text.length, let found = read(text.lineRange(for: NSRange(location: at, length: 0))) {
            lines.append(found)
            at = NSMaxRange(found.range)
        }
        var (result, shift) = (Renumbering(), 0)
        for (i, value) in ListItem.renumber(lines.map(\.item)).enumerated() {
            if i == split, let added, let new, let number = value ?? new.number {
                let text = "\n" + added.prefix(new.indent) + new.numbered(number)
                result.places.append(caret)
                result.texts.append(text)
                // Both halves of the split line, up to its new end.
                result.moved.append(NSRange(location: caret.location + result.caretShift, length: NSMaxRange(line) - caret.location + text.utf16.count))
                shift += text.utf16.count
                result.caretShift += text.utf16.count
                continue
            }
            guard let value, let item = lines[i].item, let old = item.number else { continue }
            let (new, line) = (String(value), lines[i].range)
            // Leading zeros stay out of this: "01." is one digit longer than its number.
            let digits = item.bullet.utf16.count - 2
            let grown = new.utf16.count - digits
            result.places.append(NSRange(location: line.location + item.indent, length: digits))
            result.texts.append(new)
            if String(old).utf16.count != new.utf16.count { result.moved.append(NSRange(location: line.location + shift, length: line.length + grown)) }
            shift += grown
            if line.location < caret.location { result.caretShift += grown }
        }
        return result.places.isEmpty ? nil : result
    }
}
