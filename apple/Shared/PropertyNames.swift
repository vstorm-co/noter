import NoterCore
import SwiftUI

extension Property {
    var isTags: Bool { standard == "tags" }

    /// Standard properties are named in the language of the app; the file keeps its own spelling.
    static func title(_ name: String, standard: String?) -> String {
        switch standard ?? name {
        case "created": tr("Created")
        case "updated": tr("Updated")
        case "tags": tr("Tags")
        case "status": tr("Status")
        case "type": tr("Type")
        case "source": tr("Source")
        case "summary": tr("Summary")
        case "template-for": tr("Template for")
        case "pinned": tr("Pinned")
        default: name
        }
    }
    var title: String { Self.title(name, standard: standard) }

    static func symbol(_ kind: PropertyKind, standard: String?) -> String {
        if standard == "tags" { return "number" }
        return switch kind {
        case .text: "text.alignleft"
        case .list: "list.bullet"
        case .date: "calendar"
        case .number: "textformat.123"
        case .checkbox: "checkmark.square"
        case .other: "curlybraces"
        }
    }
}

extension NotesModel {
    /// Changes the properties of the open note. The rest of the block stays as it was written.
    func edit(_ edit: PropertyEdit) {
        guard let document else { return }
        do { edited(properties: try editProperty(text: document.frontmatter, edit: edit)) } catch { report(error) }
    }

    func addProperty(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, let document else { return }
        guard !readProperties(text: document.frontmatter).properties.contains(where: { $0.name == name }) else { return }
        let path = document.path
        var values = await attempt { try $0.firstValue(path: path, name: name) } ?? []
        let kind = knownProperties.first { $0.name == name }?.kind
        if values.isEmpty { values = kind == .date ? [Day.iso()] : kind == .checkbox ? ["false"] : [] }
        guard self.document === document else { return }
        edit(.set(name: name, values: values, list: kind == .list))
    }

    /// Values used elsewhere, for writing the same thing the same way.
    func suggestions(for property: Property, typed: String) -> [String] {
        let known = property.name == "template-for" ? folders : knownProperties.first { $0.name == property.standard ?? property.name }?.values ?? []
        let free = known.filter { value in !property.values.contains { $0.caseInsensitiveCompare(value) == .orderedSame } }
        return Array((typed.isEmpty ? free : free.filter { $0.localizedStandardContains(typed) }).prefix(8))
    }
}

/// Lays views out in lines, like words.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(subviews, width: proposal.width ?? .infinity).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var lines: [[CGSize]] = [[]]
        var used: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if used > 0, used + size.width > width { lines.append([]); used = 0 }
            lines[lines.count - 1].append(size)
            used += size.width + spacing
        }
        var (frames, y, widest): ([CGRect], CGFloat, CGFloat) = ([], 0, 0)
        for line in lines where !line.isEmpty {
            let height = line.map(\.height).max() ?? 0
            var x: CGFloat = 0
            for size in line {
                // A date next to a tag stands on the middle of the line.
                frames.append(CGRect(origin: CGPoint(x: x, y: y + (height - size.height) / 2), size: size))
                x += size.width + spacing
            }
            widest = max(widest, x - spacing)
            y += height + lineSpacing
        }
        return (CGSize(width: widest, height: max(y - lineSpacing, 0)), frames)
    }
}
