import NoterCore
import SwiftUI

extension View {
    /// Liquid Glass where the system has it, a material before that.
    /// `solid` keeps text readable over other text.
    @ViewBuilder func glass(in shape: some Shape, solid: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(solid ? .regular.tint(Color(\.raised).opacity(0.8)) : .regular.interactive(), in: shape)
        } else {
            background(.regularMaterial, in: shape).overlay(shape.stroke(Color(\.line))).shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }

    /// The same quiet background behind every list of Noter.
    func pageList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).background(Color(\.content)).environment(\.defaultMinListRowHeight, 48)
    }

    func listRow() -> some View {
        listRowBackground(Color.clear).listRowSeparatorTint(Color(\.line)).listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
    }
}

/// A row, not the header of a section: the system keeps those on top of the rows that scroll below them.
struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(Color(\.secondary)).padding(.top, 22).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading).listRow().listRowSeparator(.hidden)
    }
}

struct EmptyPlace: View {
    let symbol: String
    let title: String
    var detail: String?
    var action: (name: String, run: () -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.largeTitle.weight(.light)).foregroundStyle(Color(\.secondary)).accessibilityHidden(true)
            Text(title).font(.headline)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(Color(\.secondary)) }
            if let action { Button(action.name, action: action.run).buttonStyle(WideButton(quiet: true)).fixedSize().padding(.top, 8) }
        }
        .multilineTextAlignment(.center).padding(.horizontal, 36).padding(.vertical, 40).frame(maxWidth: .infinity)
    }
}

struct WideButton: ButtonStyle {
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).multilineTextAlignment(.center)
            .foregroundStyle(Color(quiet ? \.text : \.content))
            .padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 50)
            .background(quiet ? Color(\.text).opacity(0.07) : Color(\.text), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// The checkbox of Noter: a ring, and a tick when it is done.
struct Tick: View {
    let done: Bool
    @ScaledMetric(relativeTo: .body) private var size = 21.0

    var body: some View {
        Image(systemName: done ? "checkmark.circle.fill" : "circle").resizable().fontWeight(.light)
            .foregroundStyle(Color(done ? \.secondary : \.ring)).frame(width: size, height: size)
            .contentTransition(.symbolEffect(.replace)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }
}

/// A short value with a quiet background.
struct Pill: View {
    var symbol: String?
    let text: String
    var strong = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.caption).monospacedDigit().foregroundStyle(Color(strong ? \.accent : \.secondary))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(strong ? Color(\.added) : Color(\.text).opacity(0.06), in: Capsule())
    }
}

/// A short message over the screen, with one thing to do about it.
struct Notice: View {
    let text: String
    var action: (name: String, run: () -> Void)?
    let end: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        HStack(spacing: 14) {
            Text(text).font(.subheadline).lineLimit(4).padding(.vertical, 12)
            if let action {
                Button(action.name, action: action.run).font(.subheadline.weight(.semibold)).foregroundStyle(Color(\.accent)).frame(minWidth: 44, minHeight: 44)
            } else {
                Button(action: end) { Image(systemName: "xmark").font(.footnote.weight(.semibold)).frame(width: 44, height: 44) }
                    .foregroundStyle(Color(\.secondary)).accessibilityLabel(tr("Close"))
            }
        }
        .padding(.leading, 18).padding(.trailing, 8).glass(in: RoundedRectangle(cornerRadius: 24, style: .continuous), solid: true)
        .padding(.horizontal, 16).padding(.bottom, 8).transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: text) {
            UIAccessibility.post(notification: .announcement, argument: text)
            // Someone who listens needs time to reach the button.
            try? await Task.sleep(for: .seconds(voiceOver ? 20 : 6))
            if !Task.isCancelled { end() }
        }
    }
}

struct NoteRow: View {
    let model: PhoneModel
    let note: NoteSummary
    /// Whether it is chosen, while several notes are being chosen.
    var chosen: Bool?
    var onChoose: () -> Void = {}

    var body: some View {
        if let chosen {
            Button(action: onChoose) {
                HStack(spacing: 14) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(Color(chosen ? \.accent : \.ring)).contentTransition(.symbolEffect(.replace))
                    label
                }
            }
            .buttonStyle(.plain).listRow().accessibilityAddTraits(chosen ? .isSelected : [])
        } else {
            row
        }
    }

    private var label: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(note.title).font(.body.weight(.medium)).lineLimit(1)
                    HStack(spacing: 7) {
                        // A note that is not here yet has no date.
                        if note.modifiedMs > 0 { Text(note.changed) }
                        Text(model.preview(of: note)).lineLimit(1)
                    }
                    .font(.subheadline).foregroundStyle(Color(\.secondary))
                }
                Spacer(minLength: 0)
                if note.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Color(\.secondary)).accessibilityLabel(tr("Pinned")) }
                if model.waiting.contains(note.path) {
                    Image(systemName: "icloud.and.arrow.down").foregroundStyle(Color(\.secondary)).accessibilityHidden(true)
                } else if model.conflicted.contains(note.path) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(\.accent)).accessibilityLabel(tr("Changed on two devices"))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
    }

    private var row: some View {
        Button { model.push(note.path) } label: { label }
        .buttonStyle(.plain).disabled(!note.readable && !model.waiting.contains(note.path)).listRow()
        .swipeActions { Button(tr("Move to Trash"), systemImage: "trash") { Task { await model.delete(note.path) } }.tint(Color(\.secondary)) }
        .swipeActions(edge: .leading) { pin.tint(Color(\.accent)) }
        .contextMenu {
            pin
            MoveMenu(model: model, path: note.path)
            Button(tr("Move to Trash"), systemImage: "trash") { Task { await model.delete(note.path) } }
        }
    }

    private var pin: some View {
        Button(note.pinned ? tr("Unpin") : tr("Pin to top"), systemImage: note.pinned ? "pin.slash" : "pin") { Task { await model.pin(note) } }
    }
}

struct MoveMenu: View {
    let model: PhoneModel
    let path: String

    var body: some View {
        Menu(tr("Move to"), systemImage: "folder") {
            Button(tr("Main folder")) { Task { await model.move([path], to: "") } }
            ForEach(model.folders, id: \.self) { folder in Button(folder) { Task { await model.move([path], to: folder) } } }
        }
    }
}

/// Finds a note by its name or text.
struct NotePicker: View {
    let model: PhoneModel
    let onPick: (NoteSummary) -> Void
    @State private var query = ""
    @State private var found: [NoteSummary]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(found ?? model.allNotes, id: \.path) { note in
                Button { dismiss(); onPick(note) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.title)
                        if note.path.contains("/") { Text(note.path.prefix(upTo: note.path.lastIndex(of: "/")!)).font(.footnote).foregroundStyle(Color(\.secondary)) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).listRow()
            }
            .pageList().navigationTitle(tr("Link a note")).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: tr("Search notes"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } } }
            .task(id: query) { found = query.isEmpty ? nil : await model.search(query).filter { !$0.board } }
        }
        .tint(Color(\.accent))
    }
}
