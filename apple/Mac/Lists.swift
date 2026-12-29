import Foundation

/// The start of a Markdown list line: `- `, `3. `, `- [ ] `.
struct ListItem: Equatable {
    let indent: Int
    let bullet: String
    let number: Int?
    let isTask: Bool

    /// UTF-16 length of everything before the text of the item.
    var length: Int { indent + bullet.utf16.count + (isTask ? 4 : 0) }

    /// Read by hand: this runs for every line of a list, and regular expressions are too slow for that.
    init?(_ line: Substring) {
        let lead = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line[lead.endIndex...]
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        let sign = rest[digits.endIndex...].first
        let isBullet = digits.isEmpty && (sign == "-" || sign == "*" || sign == "+")
        guard isBullet || ((1...9).contains(digits.count) && (sign == "." || sign == ")")) else { return nil }
        let end = rest.index(after: digits.endIndex)
        guard end < rest.endIndex, rest[end] == " " else { return nil }
        let after = rest[rest.index(after: end)...]
        (indent, bullet, number) = (lead.utf16.count, String(rest[...end]), Int(digits))
        let box = Array(after.prefix(4))
        isTask = isBullet && box.count == 4 && box[0] == "[" && " xX/-".contains(box[1]) && box[2] == "]" && box[3] == " "
    }

    init?(_ line: String) { self.init(line[...]) }

    func numbered(_ value: Int) -> String { "\(value)\(bullet.suffix(2))" }

    /// What the item after this one starts with.
    func next(lead: String) -> String {
        lead + (number.map { numbered($0 + 1) } ?? bullet) + (isTask ? "[ ] " : "")
    }

    /// New numbers for a whole list: each level counts on from its first item, and nested levels start at 1.
    /// Nil where the number is already right.
    static func renumber(_ items: [Self?]) -> [Int?] {
        var levels: [(indent: Int, value: Int?)] = []
        return items.map { item in
            guard let item else { return nil }
            while let last = levels.last, last.indent > item.indent { levels.removeLast() }
            guard let number = item.number else {
                if levels.last?.indent == item.indent { levels.removeLast() }
                levels.append((item.indent, nil))
                return nil
            }
            var value = levels.isEmpty ? number : 1
            if let last = levels.last, last.indent == item.indent {
                value = last.value.map { $0 + 1 } ?? number
                levels.removeLast()
            }
            levels.append((item.indent, value))
            return value == number ? nil : value
        }
    }
}
