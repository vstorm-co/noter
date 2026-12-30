import NoterCore
import SwiftUI

/// All properties of a note, one under another, with values used in other notes to pick from.
struct PropertiesSheet: View {
    let model: PhoneModel
    let document: Document
    @State private var naming = false
    @State private var name = ""
    @State private var yaml: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let read = readProperties(text: document.frontmatter)
        NavigationStack {
            Group {
                if yaml != nil {
                    TextEditor(text: Binding(get: { yaml ?? "" }, set: { yaml = $0 })).font(.body.monospaced()).scrollContentBackground(.hidden).padding(16)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityLabel(tr("Properties in YAML"))
                } else {
                    list(read)
                }
            }
            .background(Color(\.content))
            .navigationTitle(tr("Properties")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let yaml {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { self.yaml = nil } }
                    ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { model.edited(frontmatter: yaml); self.yaml = nil } }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button(tr("Close")) { dismiss() } }
                }
            }
            .alert(tr("Add property"), isPresented: $naming) {
                TextField(tr("Name"), text: $name).textInputAutocapitalization(.never)
                Button(tr("Cancel"), role: .cancel) {}
                Button(tr("Add")) { add(name) }
            }
        }
        .foregroundStyle(Color(\.text)).tint(Color(\.accent)).presentationDetents([.medium, .large])
    }

    private func add(_ name: String) { Task { await model.addProperty(name) } }

    private func list(_ read: NoteProperties) -> some View {
        List {
            if let error = read.error {
                Text(tr("These properties cannot be read: \(error)")).foregroundStyle(Color(\.secondary)).listRow()
            }
            ForEach(read.properties, id: \.name) { property in
                PropertyRow(model: model, property: property).listRow()
                    .swipeActions { Button(tr("Remove"), systemImage: "trash") { model.edit(.remove(name: property.name)) }.tint(Color(\.secondary)) }
            }
            if read.error == nil {
                Menu {
                    // Names from other notes come first, so the same thing is not written in two ways.
                    ForEach(model.knownProperties.filter { known in !read.properties.contains { $0.name == known.name } }.prefix(12), id: \.name) { known in
                        Button(Property.title(known.name, standard: known.name), systemImage: Property.symbol(known.kind, standard: known.name)) { add(known.name) }
                    }
                    Divider()
                    Button(tr("Another name…"), systemImage: "pencil") { name = ""; naming = true }
                } label: { Label(tr("Add property"), systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }
                    .listRow()
            }
            Button(tr("Edit as text"), systemImage: "curlybraces") {
                yaml = document.frontmatter.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().prefix { $0 != "---" && $0 != "..." }.joined(separator: "\n")
            }
            .frame(minHeight: 44).listRow()
        }
        .pageList()
    }
}

private struct PropertyRow: View {
    let model: PhoneModel
    let property: Property
    @State private var draft = ""
    @State private var picking = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: Property.symbol(property.kind, standard: property.standard)).font(.subheadline).foregroundStyle(Color(\.secondary)).frame(width: 24)
            details
        }
        .padding(.vertical, 6)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(property.title).font(.footnote).foregroundStyle(Color(\.secondary))
            value
            if focused {
                let known = model.suggestions(for: property, typed: draft)
                if !known.isEmpty {
                    FlowLayout(lineSpacing: 0) {
                        ForEach(known, id: \.self) { item in
                            Button { pick(item) } label: { Pill(symbol: "plus", text: item).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var value: some View {
        switch property.kind {
        case .text, .number:
            field(tr("empty")).onChange(of: property.values, initial: true) { if !focused { draft = property.values.first ?? "" } }
        case .list:
            if !property.values.isEmpty {
                FlowLayout(lineSpacing: 0) {
                    ForEach(property.values, id: \.self) { item in
                        Button { set(property.values.filter { $0 != item }) } label: {
                            Pill(symbol: "xmark", text: (property.isTags ? "#" : "") + item).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel(tr("Remove \(item)"))
                    }
                }
            }
            field(tr("Add"))
        case .date:
            Button { picking = true } label: {
                Text(property.values.first.map { Day.label($0) } ?? tr("empty")).foregroundStyle(Color(property.values.isEmpty ? \.secondary : \.text))
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $picking) { DateSheet(title: property.title, start: Day.date(property.values.first)) { set([$0]) } }
        case .checkbox:
            Toggle(property.title, isOn: Binding(get: { property.values.first == "true" }, set: { set([$0 ? "true" : "false"]) })).labelsHidden()
        case .other:
            Text(property.values.joined(separator: "\n")).font(.footnote.monospaced()).foregroundStyle(Color(\.secondary)).lineLimit(6)
        }
    }

    private func field(_ prompt: String) -> some View {
        TextField(property.title, text: $draft, prompt: Text(prompt).foregroundStyle(Color(\.secondary))).focused($focused).frame(minHeight: 32)
            .textInputAutocapitalization(property.kind == .list ? .never : .sentences).submitLabel(.done)
            .onSubmit(commit)
            .onChange(of: focused) { if !focused { commit() } }
            .onDisappear(perform: commit)
    }

    private func pick(_ value: String) {
        draft = value
        commit()
    }

    /// Keeps what was written. A list gets one more value; an empty field takes the only value away.
    private func commit() {
        let text = draft.trimmingCharacters(in: .whitespaces)
        if property.kind == .list {
            draft = ""
            guard !text.isEmpty, !property.values.contains(text) else { return }
            set(property.values + [text])
        } else if text != property.values.first ?? "" {
            set(text.isEmpty ? [] : [text])
        }
    }

    private func set(_ values: [String]) { model.edit(.set(name: property.name, values: values, list: property.kind == .list)) }
}
