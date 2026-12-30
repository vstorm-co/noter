import SwiftUI

struct ShareScreen: View {
    @Bindable var draft: ShareDraft
    let end: (Bool) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let snapshot = draft.snapshot {
                        NavigationLink { NoteChooser(notes: snapshot.notes, note: $draft.note) } label: {
                            HStack(spacing: 8) {
                                Text(tr("Save in")).foregroundStyle(Color(\.secondary))
                                Spacer(minLength: 0)
                                Text(draft.note?.title ?? tr("New Note")).fontWeight(.medium).lineLimit(1)
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(\.ring)).accessibilityHidden(true)
                            }
                            .padding(.horizontal, 16).frame(minHeight: 50).background(Color(\.block), in: shape).contentShape(shape)
                        }
                        .buttonStyle(.plain)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        if draft.note == nil {
                            TextField(tr("Title"), text: $draft.title).font(.title3.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 52)
                            Rectangle().fill(Color(\.line)).frame(height: 1).padding(.leading, 16)
                        }
                        TextField(tr("Note text"), text: $draft.text, axis: .vertical).lineLimit(5...14).padding(16)
                    }
                    .background(Color(\.block), in: shape)
                    if !draft.pictures.isEmpty { pictures }
                    if draft.isLoading { ProgressView().frame(maxWidth: .infinity) }
                    Text(draft.problem ?? tr("Noter adds it to your notes when you open the app.")).font(.footnote).foregroundStyle(Color(\.secondary)).padding(.horizontal, 4)
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively).background(Color(\.content))
            .navigationTitle("Noter").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { end(false) } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { if draft.save() { end(true) } }.disabled(!draft.canSave) }
            }
        }
        .tint(Color(\.accent)).foregroundStyle(Color(\.text)).environment(\.locale, Language.current.locale)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }

    private var pictures: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(draft.pictures) { picture in
                    Group {
                        if let preview = picture.preview { Image(uiImage: preview).resizable().scaledToFill() } else { Image(systemName: "photo").foregroundStyle(Color(\.secondary)) }
                    }
                    .frame(width: 104, height: 104).background(Color(\.block)).clipShape(shape).accessibilityLabel(tr("Picture"))
                }
            }
        }
        .scrollIndicators(.hidden).scrollClipDisabled()
    }
}

private struct NoteChooser: View {
    let notes: [Snapshot.Note]
    @Binding var note: Snapshot.Note?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            if query.isEmpty { row(nil) }
            ForEach(query.isEmpty ? notes : notes.filter { $0.title.localizedStandardContains(query) }, id: \.self) { row($0) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color(\.content))
        .navigationTitle(tr("Save in")).navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("Search notes"))
    }

    private func row(_ choice: Snapshot.Note?) -> some View {
        Button { note = choice; dismiss() } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice?.title ?? tr("New Note"))
                    if let path = choice?.path, let end = path.lastIndex(of: "/") { Text(path[..<end]).font(.footnote).foregroundStyle(Color(\.secondary)) }
                }
                Spacer(minLength: 0)
                if choice == note { Image(systemName: "checkmark").foregroundStyle(Color(\.accent)).accessibilityLabel(tr("Chosen")) }
            }
            .frame(minHeight: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain).listRowBackground(Color.clear).listRowSeparatorTint(Color(\.line))
    }
}
