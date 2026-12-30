import NoterCore
import SwiftUI

/// Encrypted sync: turning it on, other devices, and what to do when one is lost.
struct EncryptedSyncScreen: View {
    let model: PhoneModel
    private var sync: EncryptedSync { model.encrypted }

    var body: some View {
        Form {
            if let words = sync.words { WordsSection(words: words) { sync.wordsAreSafe() }.id(words) }
            else if let joining = sync.joining { waiting(joining) }
            else if sync.isOn { Running(sync: sync) }
            else { SetUp(sync: sync) }
            if let problem = sync.problem { Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Color(\.secondary)) } }
        }
        .scrollContentBackground(.hidden).background(Color(\.panel))
        .navigationTitle(tr("Encrypted sync")).navigationBarTitleDisplayMode(.inline)
    }

    private func waiting(_ joining: EncryptedSync.Joining) -> some View {
        Section {
            Digits(text: joining.checkNumber)
            HStack(spacing: 10) { ProgressView(); Text(tr("Waiting for the other device")).foregroundStyle(Color(\.secondary)) }
            Button(tr("Cancel")) { Task { await sync.cancelPairing() } }
        } footer: { Text(tr("Compare the number with the other device and confirm there. If they differ, somebody else is in between: cancel.")) }
        .task { await sync.waitForApproval() }
    }
}

private struct Digits: View {
    let text: String

    var body: some View {
        Text(text).font(.largeTitle.monospaced().weight(.semibold)).tracking(4).frame(maxWidth: .infinity).padding(.vertical, 8)
            .accessibilityLabel(text.map(String.init).joined(separator: " "))
    }
}

private struct SetUp: View {
    let sync: EncryptedSync
    private enum Way { case new, code, words }
    @State private var way = Way.code
    @State private var server = ""
    @State private var password = ""
    @State private var secret = ""
    @State private var name = EncryptedSync.deviceName

    private var ready: Bool {
        guard !sync.busy, !name.isEmpty else { return false }
        return switch way {
        case .new: !server.isEmpty && !password.isEmpty
        case .code: !secret.isEmpty
        case .words: !server.isEmpty && !secret.isEmpty
        }
    }

    var body: some View {
        Section {
            Picker(tr("Encrypted sync"), selection: $way) {
                Text(tr("With a code")).tag(Way.code)
                Text(tr("With recovery words")).tag(Way.words)
                Text(tr("First device")).tag(Way.new)
            }
            .pickerStyle(.inline).labelsHidden()
        } footer: {
            Text(tr("Experimental. Notes are encrypted on your devices and the server cannot read them, but nobody outside the project has reviewed this yet. Keep a backup and do not use it for notes whose disclosure would hurt you."))
        }
        Section {
            if way != .code { plain(TextField(tr("Address of your server"), text: $server)).keyboardType(.URL) }
            if way == .new { SecureField(tr("Password of the server"), text: $password) }
            if way == .code { plain(TextField(tr("Code from the other device"), text: $secret, axis: .vertical)).lineLimit(1...4) }
            if way == .words { plain(TextField(tr("24 words with spaces between them"), text: $secret, axis: .vertical)).lineLimit(3...6) }
            TextField(tr("Name of this device"), text: $name)
            Button(action: start) {
                HStack {
                    Text(way == .code ? tr("Join") : tr("Turn on"))
                    if sync.busy { ProgressView() }
                }
            }
            .disabled(!ready)
        } footer: { Text(explanation) }
        .onChange(of: way) { secret = "" }
    }

    /// Codes and words are not sentences.
    private func plain(_ field: TextField<Text>) -> some View { field.textInputAutocapitalization(.never).autocorrectionDisabled() }

    private var explanation: String {
        switch way {
        case .new: tr("You need your own sync server. The instructions are in the documentation.")
        case .code: tr("On a device that already syncs, choose “Add a device” and copy its code here.")
        case .words: tr("Use this when no other device is left. Notes come back from the server.")
        }
    }

    private func start() {
        let (server, password, secret, name, way) = (server.trimmingCharacters(in: .whitespacesAndNewlines), password, secret, name, way)
        Task {
            switch way {
            case .new: await sync.create(server: server, password: password, name: name)
            case .code: await sync.join(code: secret, name: name)
            case .words: await sync.recover(server: server, words: secret, name: name)
            }
        }
    }
}

private struct WordsSection: View {
    let onDone: () -> Void
    @State private var check: WordsCheck
    @State private var checking = false

    init(words: String, onDone: @escaping () -> Void) {
        self.onDone = onDone
        _check = State(initialValue: WordsCheck(words))
    }

    var body: some View {
        Section {
            if checking {
                Text(tr("Type two of the words, so you know they are written down."))
                ForEach(Array(check.asked.enumerated()), id: \.offset) { index, place in
                    TextField(tr("Word \(place + 1)"), text: $check.answers[index]).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Button(tr("Done"), action: onDone).disabled(!check.isRight)
                Button(tr("Show the words")) { checking = false }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], spacing: 12) {
                    ForEach(Array(check.words.enumerated()), id: \.offset) { index, word in
                        HStack(spacing: 6) {
                            Text("\(index + 1)").foregroundStyle(Color(\.secondary)).monospacedDigit()
                            Text(word).fontWeight(.medium)
                        }
                    }
                }
                .padding(.vertical, 8)
                Button(tr("I have written them down")) { checking = true }
            }
        } header: { Text(tr("Recovery words")) } footer: {
            Text(tr("Write them on paper and keep them safe. Whoever has them can read all your notes. Without them and without your devices nobody can open the notes, also not us. They are shown only now."))
        }
    }
}

private struct Running: View {
    let sync: EncryptedSync
    private enum Question: Hashable { case words, off, delete, device(String) }
    @State private var question: Question?

    var body: some View {
        Section {
            LabeledContent(tr("Server"), value: sync.status?.server ?? "")
            LabeledContent(tr("Last sync"), value: sync.status?.lastSyncMs.map(EncryptedSync.moment) ?? tr("not yet"))
            if sync.conflicts > 0 { NavigationLink(tr("Conflicts: \(sync.conflicts)")) { DeviceConflicts(sync: sync) } }
            Button(sync.syncing ? tr("Syncing") : tr("Sync")) { Task { await sync.sync() } }.disabled(sync.syncing || sync.busy)
        }
        if let count = sync.manyDeletions {
            Section {
                Text(tr("Files missing from the folder: \(count)"))
                Button(tr("Yes, delete everywhere"), role: .destructive) { Task { await sync.sync(allowManyDeletions: true) } }
            } footer: { Text(tr("Nothing was sent. Did you delete them?")) }
        }
        if !sync.skipped.isEmpty {
            Section {
                ForEach(sync.skipped, id: \.path) { file in
                    VStack(alignment: .leading) { Text(file.path); Text(file.reason.text).font(.subheadline).foregroundStyle(Color(\.secondary)) }
                }
            } header: { Text(tr("Not synced")) } footer: { Text(tr("Noter will try again.")) }
        }
        if let code = sync.code { pairing(code) } else { devices }
        Section {
            Button(tr("New words")) { question = .words }
            Button(tr("Turn off on this device")) { question = .off }
            Button(tr("Delete the copy on the server"), role: .destructive) { question = .delete }
        } footer: { Text(tr("New words make the old ones useless for later changes.")) }
        .disabled(sync.busy)
        .alert(title, isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { question in
            switch question {
            case .words: Button(tr("New words")) { Task { await sync.replaceWords() } }
            case .off: Button(tr("Turn off")) { Task { await sync.turnOff() } }
            case .delete: Button(tr("Delete"), role: .destructive) { Task { await sync.turnOff(deletingServerCopy: true) } }
            case .device(let id):
                Button(tr("Remove"), role: .destructive) { Task { if let device = sync.devices.first(where: { $0.id == id }) { await sync.remove(device) } } }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { question in
            switch question {
            case .words: EmptyView()
            case .off: Text(tr("Notes stay here, on the server and on other devices."))
            case .delete: Text(tr("Turns sync off for all devices. Notes in the folders stay.") + " " + tr("This cannot be undone."))
            case .device: Text(tr("It will not get later changes. It keeps the notes it already has."))
            }
        }
    }

    private var title: String {
        switch question {
        case .words: tr("Make new recovery words?")
        case .off: tr("Turn sync off on this device?")
        case .device(let id): tr("Remove “\(sync.devices.first { $0.id == id }?.name ?? "")”?")
        case .delete, nil: tr("Delete the copy on the server?")
        }
    }

    private var devices: some View {
        Section {
            ForEach(sync.devices, id: \.id) { device in
                HStack {
                    VStack(alignment: .leading) {
                        Text(device.name)
                        Text(device.thisDevice ? tr("This device") : device.lastChangeMs.map { tr("Last change: \(EncryptedSync.moment($0))") } ?? tr("No changes yet")).font(.subheadline).foregroundStyle(Color(\.secondary))
                    }
                    Spacer()
                    if !device.thisDevice { Button(tr("Remove"), role: .destructive) { question = .device(device.id) }.buttonStyle(.borderless) }
                }
            }
            Button(tr("Add a device")) { Task { await sync.offerCode() } }
        } header: { Text(tr("Devices")) }
        .disabled(sync.busy)
    }

    @ViewBuilder private func pairing(_ code: PairingCode) -> some View {
        Section {
            if let request = sync.request {
                Text(tr("“\(request.name)” wants to join")).fontWeight(.semibold)
                Digits(text: request.checkNumber)
                Text(tr("Is the same number on that device? It will be able to read all your notes.")).foregroundStyle(Color(\.secondary))
                Button(tr("The numbers match")) { Task { await sync.approve() } }.disabled(sync.busy)
                Button(tr("They differ"), role: .destructive) { Task { await sync.cancelPairing() } }
            } else {
                // It leaves the clipboard when the code stops working.
                Button(tr("Copy the code")) { UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: code.code]], options: [.expirationDate: Date.now.addingTimeInterval(600)]) }
                ShareLink(item: code.code)
                HStack(spacing: 10) { ProgressView(); Text(tr("Waiting for the other device")).foregroundStyle(Color(\.secondary)) }
                Button(tr("Cancel")) { Task { await sync.cancelPairing() } }
            }
        } header: { Text(tr("Add a device")) } footer: { Text(tr("The code works once and for ten minutes. Show it only to your own device.")) }
        .task(id: code.code) { await sync.waitForDevice() }
    }
}

/// Notes changed in the same lines on two devices, one after another.
private struct DeviceConflicts: View {
    let sync: EncryptedSync
    @State private var conflicts: [GitConflict]?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let conflict = conflicts?.first {
                ConflictScreen(title: NotesModel.title(of: conflict.path), conflict: SaveConflict(onDisk: conflict.ours ?? "", chunks: conflict.chunks, other: .init(text: conflict.theirs ?? "", device: nil))) { text in
                    Task { await sync.resolve(conflict.path, with: text); await load() }
                }
                .id(conflict.path)
            } else if conflicts != nil {
                Text(tr("All conflicts are resolved.")).foregroundStyle(Color(\.secondary)).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(\.content)).navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func load() async { conflicts = await sync.waitingConflicts() }
}
