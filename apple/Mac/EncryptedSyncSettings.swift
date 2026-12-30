import CoreImage.CIFilterBuiltins
import NoterCore
import SwiftUI

/// Encrypted sync in the settings: turning it on, adding devices, and what to do when one is lost.
struct EncryptedSyncSettings: View {
    let model: AppModel
    private var sync: EncryptedSync { model.encrypted }

    var body: some View {
        Group {
            if let words = sync.words { WordsCard(words: words) { sync.wordsAreSafe() }.id(words) }
            else if let joining = sync.joining { waiting(joining) }
            else if sync.isOn { running }
            else { SetUp(model: model) }
        }
    }

    private var problem: some View {
        Group {
            if let problem = sync.problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.system(size: 13)).foregroundStyle(Color(\.secondary)).fixedSize(horizontal: false, vertical: true).padding(.leading, 2)
            }
        }
    }

    private func waiting(_ joining: EncryptedSync.Joining) -> some View {
        Card(title: tr("Encrypted sync"), note: tr("Compare the number with the other device and confirm there. If they differ, somebody else is in between: cancel.")) {
            VStack(spacing: 14) {
                Digits(joining.checkNumber)
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(tr("Waiting for the other device")).font(.system(size: 13.5)).foregroundStyle(Color(\.secondary)) }
                Button(tr("Cancel")) { Task { await sync.cancelPairing() } }.buttonStyle(MainButton(quiet: true))
            }
            .padding(24).frame(maxWidth: .infinity)
        }
        .task { await sync.waitForApproval() }
    }

    @ViewBuilder private var running: some View {
        Card(title: tr("Encrypted sync")) {
            SettingRow(title: tr("Server"), detail: sync.status?.server) {
                Button(sync.syncing ? tr("Syncing") : tr("Sync")) { Task { await sync.sync() } }.buttonStyle(MainButton()).disabled(sync.syncing || sync.busy)
            }
            SettingRow(title: tr("Last sync")) {
                Text(sync.status?.lastSyncMs.map { EncryptedSync.moment($0) } ?? tr("not yet")).font(.system(size: 14)).foregroundStyle(Color(\.secondary))
            }
            if sync.conflicts > 0 {
                SettingRow(title: tr("Conflicts: \(sync.conflicts)"), detail: tr("These notes were changed in the same place on two devices.")) {
                    Button(tr("Resolve")) { model.closeSettings(); model.panel = .devices }.buttonStyle(MainButton(quiet: true))
                }
            }
            if let count = sync.manyDeletions {
                SettingRow(title: tr("Files missing from the folder: \(count)"), detail: tr("Nothing was sent. Did you delete them?")) {
                    Button(tr("Yes, delete everywhere")) { Task { await sync.sync(allowManyDeletions: true) } }.buttonStyle(MainButton(quiet: true))
                }
            }
        }
        problem
        if !sync.skipped.isEmpty {
            Card(title: tr("Not synced"), note: tr("Noter will try again.")) {
                ForEach(sync.skipped, id: \.path) { file in SettingRow(title: file.path, detail: file.reason.text) { EmptyView() } }
            }
        }
        if let code = sync.code { Pairing(sync: sync, code: code) } else { Devices(sync: sync) }
        Recovery(sync: sync)
    }
}

private struct Digits: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 34, weight: .semibold, design: .monospaced)).tracking(4).textSelection(.enabled).accessibilityLabel(text.map(String.init).joined(separator: " ")) }
}

private struct SetUp: View {
    let model: AppModel
    private enum Way { case new, code, words }
    @State private var way = Way.new
    @State private var server = ""
    @State private var password = ""
    @State private var secret = ""
    @State private var name = EncryptedSync.deviceName

    private var sync: EncryptedSync { model.encrypted }
    private var ready: Bool {
        guard model.vault != nil, !sync.busy, !name.isEmpty else { return false }
        return switch way {
        case .new: !server.isEmpty && !password.isEmpty
        case .code: !secret.isEmpty
        case .words: !server.isEmpty && !secret.isEmpty
        }
    }

    var body: some View {
        Card(title: tr("Encrypted sync"), note: tr("Experimental. Notes are encrypted on your devices and the server cannot read them, but nobody outside the project has reviewed this yet. Keep a backup and do not use it for notes whose disclosure would hurt you.")) {
            VStack(alignment: .leading, spacing: 12) {
                Choice(label: tr("Encrypted sync"), value: $way, options: [(.new, tr("First device")), (.code, tr("With a code")), (.words, tr("With recovery words"))], wide: true)
                Text(explanation).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).fixedSize(horizontal: false, vertical: true)
                if way != .code { field(tr("Address of your server"), $server, prompt: "https://sync.example.com") }
                if way == .new { SecureField(tr("Password of the server"), text: $password, prompt: Text(tr("Password of the server"))).textFieldStyle(.plain).font(.system(size: 14)).inputSurface() }
                if way == .code { field(tr("Code from the other device"), $secret, prompt: tr("Code from the other device")) }
                if way == .words { field(tr("Recovery words"), $secret, prompt: tr("24 words with spaces between them"), lines: 3) }
                field(tr("Name of this device"), $name, prompt: tr("Name of this device"))
                HStack(spacing: 12) {
                    Button(way == .code ? tr("Join") : tr("Turn on"), action: start).buttonStyle(MainButton()).disabled(!ready)
                    if sync.busy { ProgressView().controlSize(.small) }
                    if let problem = sync.problem { Text(problem).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).fixedSize(horizontal: false, vertical: true) }
                }
            }
            .padding(16)
        }
        .onChange(of: way) { secret = "" }
    }

    private var explanation: String {
        switch way {
        case .new: tr("You need your own sync server. The instructions are in the documentation.")
        case .code: tr("On a device that already syncs, choose “Add a device” and copy its code here.")
        case .words: tr("Use this when no other device is left. Notes come back from the server.")
        }
    }

    private func field(_ label: String, _ text: Binding<String>, prompt: String, lines: Int = 1) -> some View {
        TextField(label, text: text, prompt: Text(verbatim: prompt), axis: lines > 1 ? .vertical : .horizontal).lineLimit(lines...max(lines, 4)).textFieldStyle(.plain).font(.system(size: 14)).inputSurface()
    }

    private func start() {
        let (server, password, secret, name) = (server.trimmingCharacters(in: .whitespacesAndNewlines), password, secret, name)
        Task {
            switch way {
            case .new: await sync.create(server: server, password: password, name: name)
            case .code: await sync.join(code: secret, name: name)
            case .words: await sync.recover(server: server, words: secret, name: name)
            }
            // They are not needed any more, so they do not stay on the screen.
            if sync.isOn || sync.joining != nil { (self.password, self.secret) = ("", "") }
        }
    }
}

/// The words are shown once.
private struct WordsCard: View {
    let onDone: () -> Void
    @State private var check: WordsCheck
    @State private var checking = false

    init(words: String, onDone: @escaping () -> Void) {
        self.onDone = onDone
        _check = State(initialValue: WordsCheck(words))
    }

    var body: some View {
        Card(title: tr("Recovery words"), note: tr("Write them on paper and keep them safe. Whoever has them can read all your notes. Without them and without your devices nobody can open the notes, also not us. They are shown only now.")) {
            VStack(alignment: .leading, spacing: 16) {
                if checking {
                    Text(tr("Type two of the words, so you know they are written down.")).font(.system(size: 14))
                    ForEach(Array(check.asked.enumerated()), id: \.offset) { index, place in
                        TextField(tr("Word \(place + 1)"), text: $check.answers[index], prompt: Text(tr("Word \(place + 1)"))).textFieldStyle(.plain).font(.system(size: 14)).inputSurface().frame(width: 220)
                    }
                    HStack {
                        Button(tr("Done"), action: onDone).buttonStyle(MainButton()).disabled(!check.isRight)
                        Button(tr("Show the words")) { checking = false }.buttonStyle(MainButton(quiet: true))
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), spacing: 10) {
                        ForEach(Array(check.words.enumerated()), id: \.offset) { index, word in
                            HStack(spacing: 6) {
                                Text("\(index + 1)").foregroundStyle(Color(\.secondary)).frame(width: 20, alignment: .trailing)
                                Text(word).fontWeight(.medium)
                            }
                            .font(.system(size: 14)).monospacedDigit()
                        }
                    }
                    Button(tr("I have written them down")) { checking = true }.buttonStyle(MainButton())
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct Pairing: View {
    let sync: EncryptedSync
    let code: PairingCode

    var body: some View {
        Card(title: tr("Add a device"), note: tr("The code works once and for ten minutes. Show it only to your own device.")) {
            VStack(spacing: 16) {
                if let request = sync.request {
                    Text(tr("“\(request.name)” wants to join")).font(.system(size: 15, weight: .semibold))
                    Digits(request.checkNumber)
                    Text(tr("Is the same number on that device? It will be able to read all your notes.")).font(.system(size: 13)).foregroundStyle(Color(\.secondary)).multilineTextAlignment(.center)
                    HStack {
                        Button(tr("The numbers match")) { Task { await sync.approve() } }.buttonStyle(MainButton()).disabled(sync.busy)
                        Button(tr("They differ")) { Task { await sync.cancelPairing() } }.buttonStyle(MainButton(quiet: true))
                    }
                } else {
                    if let image = Self.image(code.code) { Image(nsImage: image).interpolation(.none).resizable().frame(width: 180, height: 180).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 12)).accessibilityLabel(tr("Code for another device")) }
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(tr("Waiting for the other device")).font(.system(size: 13.5)).foregroundStyle(Color(\.secondary)) }
                    HStack {
                        Button(tr("Copy the code")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code.code, forType: .string) }.buttonStyle(MainButton())
                        Button(tr("Cancel")) { Task { await sync.cancelPairing() } }.buttonStyle(MainButton(quiet: true))
                    }
                }
            }
            .padding(24).frame(maxWidth: .infinity)
        }
        .task(id: code.code) { await sync.waitForDevice() }
    }

    private static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage else { return nil }
        let image = NSImage(size: output.extent.size)
        image.addRepresentation(NSCIImageRep(ciImage: output))
        return image
    }
}

private struct Devices: View {
    let sync: EncryptedSync
    @State private var removing: SyncDevice?

    var body: some View {
        Card(title: tr("Devices")) {
            ForEach(sync.devices, id: \.id) { device in
                SettingRow(title: device.name, detail: device.thisDevice ? tr("This device") : device.lastChangeMs.map { tr("Last change: \(EncryptedSync.moment($0))") } ?? tr("No changes yet")) {
                    if !device.thisDevice { Button(tr("Remove")) { removing = device }.buttonStyle(MainButton(quiet: true)).disabled(sync.busy) }
                }
            }
            SettingRow(title: tr("Add a device"), detail: tr("Shows a code for it")) {
                Button(tr("Add")) { Task { await sync.offerCode() } }.buttonStyle(MainButton(quiet: true)).disabled(sync.busy)
            }
        }
        .confirmationDialog(tr("Remove “\(removing?.name ?? "")”?"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { device in
            Button(tr("Remove"), role: .destructive) { Task { await sync.remove(device) } }
        } message: { _ in Text(tr("It will not get later changes. It keeps the notes it already has.")) }
    }
}

private struct Recovery: View {
    let sync: EncryptedSync
    private enum Question { case words, off, delete }
    @State private var question: Question?

    var body: some View {
        Card {
            SettingRow(title: tr("Recovery words"), detail: tr("New words make the old ones useless for later changes.")) { button(tr("New words"), .words) }
            SettingRow(title: tr("Turn off on this device"), detail: tr("Notes stay here, on the server and on other devices.")) { button(tr("Turn off"), .off) }
            SettingRow(title: tr("Delete the copy on the server"), detail: tr("Turns sync off for all devices. Notes in the folders stay.")) { button(tr("Delete"), .delete) }
        }
        .confirmationDialog(title, isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { question in
            switch question {
            case .words: Button(tr("New words")) { Task { await sync.replaceWords() } }
            case .off: Button(tr("Turn off")) { Task { await sync.turnOff() } }
            case .delete: Button(tr("Delete"), role: .destructive) { Task { await sync.turnOff(deletingServerCopy: true) } }
            }
        } message: { question in
            if question == .delete { Text(tr("This cannot be undone.")) }
        }
    }

    private var title: String {
        switch question {
        case .words: tr("Make new recovery words?")
        case .off: tr("Turn sync off on this device?")
        case .delete, nil: tr("Delete the copy on the server?")
        }
    }

    private func button(_ name: String, _ asks: Question) -> some View { Button(name) { question = asks }.buttonStyle(MainButton(quiet: true)).disabled(sync.busy) }
}
