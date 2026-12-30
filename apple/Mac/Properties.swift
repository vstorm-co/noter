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

extension AppModel {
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

/// A short value with a quiet background.
struct Pill: View {
    var symbol: String?
    let text: String
    var strong = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .medium)) }
            Text(text).lineLimit(1)
        }
        .font(.system(size: 12, weight: strong ? .medium : .regular)).monospacedDigit()
        .foregroundStyle(Color(strong ? \.accent : \.secondary))
        .padding(.horizontal, 8).frame(height: 21)
        .background(strong ? Color(\.added) : Color(\.text).opacity(0.06), in: Capsule())
    }
}

/// The properties above a note: one quiet line, or a row for each while they are edited.
struct PropertiesView: View {
    let model: AppModel
    let document: Document
    @AppStorage("propertiesOpen") private var open = false
    @State private var yaml: String?
    @State private var hovered = false
    @FocusState private var focus: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let read = readProperties(text: document.frontmatter)
        VStack(alignment: .leading, spacing: 8) {
            if let yaml {
                YAMLEditor(text: yaml) { model.edited(frontmatter: $0); self.yaml = nil } onCancel: { self.yaml = nil }
            } else if let error = read.error {
                Label(tr("These properties cannot be read: \(error)"), systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(Color(\.secondary))
                Button(tr("Edit as text")) { yaml = lines }.buttonStyle(MainButton(quiet: true))
            } else if !read.properties.isEmpty || model.addingProperty {
                if open || model.addingProperty { rows(read.properties) } else { summary(read.properties) }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: open)
        .onChange(of: document.path) { yaml = nil }
        .onChange(of: model.addingProperty, initial: true) { if model.addingProperty { open = true } }
    }

    private func summary(_ properties: [Property]) -> some View {
        Button { open = true } label: {
            FlowLayout {
                ForEach(properties, id: \.name) { property in
                    if property.isTags {
                        ForEach(property.values, id: \.self) { Pill(text: "#" + $0) }
                    } else if let value = property.values.first, !value.isEmpty, property.kind != .other {
                        switch property.kind {
                        case .date: Text("\(property.title) \(Day.label(value))").lineLimit(1)
                        case .checkbox: Label(property.title, systemImage: value == "true" ? "checkmark.square" : "square").lineLimit(1)
                        default: Pill(text: "\(property.title): \(property.values.joined(separator: ", "))")
                        }
                    }
                }
                HStack(spacing: 4) {
                    if properties.allSatisfy(\.values.isEmpty) { Text(tr("Properties")) }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(hovered ? 1 : 0.35)
                }
                .frame(height: 21)
            }
            .font(.system(size: 12.5)).foregroundStyle(Color(\.secondary))
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help(tr("Edit properties")).accessibilityLabel(tr("Properties")).accessibilityHint(tr("Edit properties"))
    }

    private func rows(_ properties: [Property]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(properties, id: \.name) { PropertyRow(model: model, property: $0, focus: $focus) }
            HStack(spacing: 14) {
                if model.addingProperty {
                    NewProperty(model: model, taken: properties) { name in
                        model.addingProperty = false
                        guard let name else { return }
                        Task { await model.addProperty(name); focus = name }
                    }
                } else {
                    Button { model.addingProperty = true } label: { Label(tr("Add property"), systemImage: "plus") }
                    Spacer()
                    Button(tr("Edit as text")) { yaml = lines }
                    Button { open = false } label: { Image(systemName: "chevron.up").font(.system(size: 10, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .help(tr("Show in one line")).accessibilityLabel(tr("Show in one line"))
                }
            }
            .buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Color(\.secondary)).padding(.horizontal, 10).frame(minHeight: 34)
        }
        .padding(4).background(Color(\.block), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var lines: String {
        document.frontmatter.split(separator: "\n", omittingEmptySubsequences: false).dropFirst()
            .prefix { $0 != "---" && $0 != "..." }.joined(separator: "\n")
    }
}

private struct YAMLEditor: View {
    @State var text: String
    let onSave: (String) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced)).scrollContentBackground(.hidden)
                .frame(height: CGFloat(max(3, text.count { $0 == "\n" } + 2)) * 17)
                .accessibilityLabel(tr("Properties in YAML"))
            HStack {
                Button(tr("Save")) { onSave(text) }.buttonStyle(MainButton())
                Button(tr("Cancel"), action: onCancel).buttonStyle(MainButton(quiet: true))
            }
        }
        .padding(12).background(Color(\.block), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Values to pick instead of typing them.
private struct Suggestions: View {
    let values: [String]
    let onPick: (String) -> Void

    var body: some View {
        if !values.isEmpty {
            FlowLayout {
                ForEach(values, id: \.self) { value in
                    Button { onPick(value) } label: { Pill(symbol: "plus", text: value) }.buttonStyle(.plain)
                }
            }
            .padding(.bottom, 6)
        }
    }
}

private struct PropertyRow: View {
    let model: AppModel
    let property: Property
    let focus: FocusState<String?>.Binding
    @State private var hovered = false
    @State private var draft = ""
    @State private var name: String?
    @State private var picking = false
    @FocusState private var naming: Bool

    private var focused: Bool { focus.wrappedValue == property.name }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: Property.symbol(property.kind, standard: property.standard)).font(.system(size: 11.5)).frame(width: 16)
                if name != nil {
                    TextField(tr("Name"), text: Binding(get: { name ?? "" }, set: { name = $0 })).textFieldStyle(.plain).focused($naming)
                        .onSubmit { rename(to: name ?? ""); name = nil }.onExitCommand { name = nil }
                } else {
                    Text(property.title).lineLimit(1).help(property.name)
                }
            }
            .foregroundStyle(Color(\.secondary)).frame(width: 128, alignment: .leading).frame(height: 30)
            VStack(alignment: .leading, spacing: 4) {
                value.frame(minHeight: 30, alignment: .leading)
                if focused { Suggestions(values: model.suggestions(for: property, typed: draft)) { pick($0) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu { menu } label: { Image(systemName: "ellipsis").font(.system(size: 12)).frame(width: 24, height: 30).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(Color(\.secondary))
                .opacity(hovered ? 1 : 0).accessibilityLabel(tr("Property actions"))
        }
        .font(.system(size: 13.5)).padding(.horizontal, 10)
        .background(Color(\.text).opacity(hovered || focused ? 0.035 : 0), in: RoundedRectangle(cornerRadius: 8))
        .onHover { hovered = $0 }
        .contextMenu { menu }
    }

    @ViewBuilder private var value: some View {
        switch property.kind {
        case .text, .number:
            field(tr("empty"))
                .onChange(of: property.values, initial: true) { draft = property.values.first ?? "" }
                .onChange(of: focused) { if !focused { commit() } }
                .onSubmit(commit)
                .onKeyPress(.tab, action: complete)
        case .list:
            FlowLayout {
                ForEach(property.values, id: \.self) { value in
                    Button { set(property.values.filter { $0 != value }) } label: {
                        HStack(spacing: 5) { Text((property.isTags ? "#" : "") + value).lineLimit(1); Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).opacity(0.6) }
                            .font(.system(size: 12.5)).padding(.horizontal, 9).frame(height: 22)
                            .background(Color(\.text).opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain).help(tr("Remove")).accessibilityLabel(tr("Remove \(value)"))
                }
                field(property.values.isEmpty ? tr("empty") : tr("Add")).frame(minWidth: 90).frame(height: 30)
                    .onSubmit { commit(); focus.wrappedValue = property.name }
                    .onChange(of: draft) { if draft.hasSuffix(",") { draft.removeLast(); commit() } }
                    .onChange(of: focused) { if !focused { commit() } }
                    .onKeyPress(.tab, action: complete)
                    .onKeyPress(.delete) {
                        guard draft.isEmpty, !property.values.isEmpty else { return .ignored }
                        set(property.values.dropLast())
                        return .handled
                    }
            }
        case .date:
            Button { picking = true } label: {
                Text(property.values.first.map { Day.label($0) } ?? tr("empty"))
                    .foregroundStyle(Color(property.values.isEmpty ? \.secondary : \.text)).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(property.values.first ?? "")
            .popover(isPresented: $picking, arrowEdge: .bottom) {
                DatePicker(property.title, selection: Binding(get: { Day.date(property.values.first) }, set: { set([Day.iso($0)]) }), displayedComponents: .date)
                    .datePickerStyle(.graphical).labelsHidden().padding(12)
            }
        case .checkbox:
            Toggle(property.title, isOn: Binding(get: { property.values.first == "true" }, set: { set([$0 ? "true" : "false"]) }))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
        case .other:
            Text(property.values.joined(separator: "\n")).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(Color(\.secondary)).lineLimit(4).padding(.vertical, 7)
        }
    }

    private func field(_ prompt: String) -> some View {
        TextField(property.title, text: $draft, prompt: Text(prompt)).textFieldStyle(.plain).focused(focus, equals: property.name)
    }

    @ViewBuilder private var menu: some View {
        Button(tr("Rename")) { name = property.name; naming = true }
        if let standard = property.standard, standard != property.name {
            Button(tr("Use the name “\(standard)”")) { rename(to: standard) }
        }
        if property.kind != .other {
            Menu(tr("Kind")) {
                ForEach([PropertyKind.text, .list, .date, .checkbox], id: \.self) { kind in
                    Button { change(to: kind) } label: { Label(Self.name(kind), systemImage: Property.symbol(kind, standard: nil)) }.disabled(kind == property.kind)
                }
            }
        }
        Divider()
        Button(tr("Remove")) { model.edit(.remove(name: property.name)) }
    }

    private static func name(_ kind: PropertyKind) -> String {
        switch kind {
        case .list: tr("List")
        case .date: tr("Date")
        case .checkbox: tr("Checkbox")
        case .text, .number, .other: tr("Text")
        }
    }

    private func change(to kind: PropertyKind) {
        let text = property.values.joined(separator: ", ")
        switch kind {
        case .list: set(text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }, list: true)
        case .date: set([Day.iso()], list: false)
        case .checkbox: set([text.isEmpty || text == "false" ? "false" : "true"], list: false)
        case .text, .number, .other: set([text], list: false)
        }
    }

    private func rename(to new: String) {
        let new = new.trimmingCharacters(in: .whitespaces)
        if !new.isEmpty, new != property.name { model.edit(.rename(name: property.name, to: new)) }
    }

    private func set(_ values: [String], list: Bool? = nil) { model.edit(.set(name: property.name, values: values, list: list ?? (property.kind == .list))) }

    /// Takes the first suggestion.
    private func complete() -> KeyPress.Result {
        guard !draft.isEmpty, let first = model.suggestions(for: property, typed: draft).first else { return .ignored }
        pick(first)
        return .handled
    }

    private func pick(_ value: String) {
        if property.kind == .list { draft = ""; set(property.values + [value]) } else { draft = value; commit() }
    }

    private func commit() {
        var text = draft.trimmingCharacters(in: .whitespaces)
        guard property.kind == .list else {
            if text != (property.values.first ?? "") { set([text]) }
            return
        }
        if property.isTags { text = String(text.trimmingPrefix("#")).replacing(" ", with: "-") }
        draft = ""
        if !text.isEmpty, !property.values.contains(text) { set(property.values + [text]) }
    }
}

/// The name of a new property, with those already used in other notes.
private struct NewProperty: View {
    let model: AppModel
    let taken: [Property]
    /// Nil when nothing was chosen.
    let onDone: (String?) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    private var offered: [KnownProperty] {
        model.knownProperties.filter { known in
            !taken.contains { ($0.standard ?? $0.name) == known.name }
                && (name.isEmpty || known.name.localizedStandardContains(name) || Property.title(known.name, standard: nil).localizedStandardContains(name))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(tr("Name"), text: $name, prompt: Text(tr("Name of the property"))).textFieldStyle(.plain).font(.system(size: 13.5)).foregroundStyle(Color(\.text)).focused($focused)
                    .onSubmit { onDone(name.isEmpty ? nil : name) }
                    .onExitCommand { onDone(nil) }
                    .onKeyPress(.tab) {
                        guard !name.isEmpty, let first = offered.first else { return .ignored }
                        onDone(first.name)
                        return .handled
                    }
                Button { onDone(nil) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .accessibilityLabel(tr("Cancel"))
            }
            FlowLayout {
                ForEach(offered.prefix(12), id: \.name) { known in
                    Button { onDone(known.name) } label: {
                        Pill(symbol: Property.symbol(known.kind, standard: known.name), text: Property.title(known.name, standard: nil))
                    }
                    .help(known.name)
                }
            }
        }
        .padding(.vertical, 8)
        .onAppear { focused = true }
    }
}
