import Foundation
import NoterCore
import Observation
#if os(iOS)
import UIKit
#endif

/// Encrypted sync of the open folder. The rules are in the core; this decides when to sync and keeps the secret of this
/// device in the keychain.
@Observable
final class EncryptedSync {
    /// A new device that waits for the other one.
    struct Joining: Equatable { let checkNumber: String }

    private(set) var status: SyncStatus?
    private(set) var devices: [SyncDevice] = []
    private(set) var skipped: [SkippedFile] = []
    private(set) var syncing = false
    /// Something the user started, such as adding a device.
    private(set) var busy = false
    /// Why the last attempt failed. Syncing also runs by itself, so this is not an alert.
    private(set) var problem: String?
    /// Shown until the user has written them down.
    private(set) var words: String?
    private(set) var code: PairingCode?
    private(set) var request: PairingRequest?
    private(set) var joining: Joining?
    /// So many files are gone from the folder that the user has to confirm it.
    var manyDeletions: UInt32?

    @ObservationIgnored private unowned let notes: NotesModel
    @ObservationIgnored private let keys: any KeyStore
    @ObservationIgnored private var rounds: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?

    init(notes: NotesModel, keys: any KeyStore = Keychain(service: "co.vstorm.noter.sync")) { (self.notes, self.keys) = (notes, keys) }

    var isOn: Bool { status.map { $0.state != .off } ?? false }
    var conflicts: Int { Int(status?.conflicts ?? 0) }

    static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "Mac"
        #else
        UIDevice.current.name
        #endif
    }

    /// The secret belongs to the folder on this device, like the index beside which the core keeps the state of the sync.
    private var account: String? { notes.data?.lastPathComponent }

    // MARK: Life of a folder

    /// After a folder was opened.
    func start() async {
        rounds?.cancel()
        pause?.cancel()
        (status, devices, skipped, problem, words, code, request, joining, manyDeletions) = (nil, [], [], nil, nil, nil, nil, nil, nil)
        await update()
        guard isOn else { return }
        if status?.state == .locked { await unlock() }
        keepGoing()
    }

    private func unlock() async {
        guard let account else { return }
        let keys = keys
        do {
            guard let secret = try await Task.detached(operation: { try keys.key(named: account) }).value else {
                return problem = tr("The key of this device is missing from the keychain. Turn sync off here and add this device again.")
            }
            try await notes.run { try $0.syncUnlock(secret: secret) }
            await update()
        } catch { fail(error) }
    }

    /// Changes from other devices are only found by asking.
    private func keepGoing() {
        rounds?.cancel()
        rounds = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sync()
                try? await Task.sleep(for: .seconds(180))
            }
        }
    }

    /// The iPhone stops the app while it is not on screen.
    func rest() {
        rounds?.cancel()
        pause?.cancel()
    }

    func wake() { if isOn, words == nil { keepGoing() } }

    /// After a note was saved. Waits for a break in writing.
    func changed() {
        guard status?.state == .on else { return }
        pause?.cancel()
        pause = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { await self?.sync() }
        }
    }

    func update() async {
        status = try? await notes.run { try $0.syncStatus() }
        devices = isOn ? (try? await notes.run { try $0.syncDevices() }) ?? [] : []
    }

    // MARK: Syncing

    func sync(allowManyDeletions: Bool = false) async {
        guard status?.state == .on, words == nil, !syncing, !busy, manyDeletions == nil || allowManyDeletions else { return }
        (syncing, manyDeletions) = (true, nil)
        defer { syncing = false }
        await notes.saveNow()
        // What other programs changed is shown before the core takes it into the sync.
        await notes.refresh()
        do {
            // The core changes files anywhere in the folder.
            switch try await notes.run(.writing([""]), { try $0.syncNow(allowManyDeletions: allowManyDeletions) }) {
            case .synced(let report):
                (problem, skipped) = (nil, report.skipped)
                if !report.changed.isEmpty { await notes.reloadAll() }
            case .manyDeletions(let count): manyDeletions = count
            }
        } catch { fail(error) }
        await update()
    }

    func resolve(_ path: String, with text: String) async { await answer(path) { try $0.syncResolveWithText(path: path, text: text) } }

    func waitingConflicts() async -> [GitConflict] { await notes.attempt { try $0.syncConflicts() } ?? [] }

    private func answer(_ path: String, _ work: @escaping @Sendable (Noter) throws -> Void) async {
        await notes.attempt(.writing([path]), work)
        await notes.reloadAll()
        await update()
    }

    // MARK: Turning on

    func create(server: String, password: String, name: String) async {
        await act { [self] in
            let created = try await notes.run { try $0.syncCreate(server: server, password: password, deviceName: name) }
            try await keep(created.secret)
            words = created.recoveryWords
        }
    }

    /// The user has written the words down. Nothing is sent before that.
    func wordsAreSafe() {
        words = nil
        keepGoing()
    }

    func recover(server: String, words: String, name: String) async {
        await act { [self] in
            try await keep(try await notes.run { try $0.syncRecover(server: server, words: words, deviceName: name) })
            keepGoing()
        }
    }

    func join(code: String, name: String) async {
        await act { [self] in
            joining = Joining(checkNumber: try await notes.run { try $0.syncJoin(code: code.trimmingCharacters(in: .whitespacesAndNewlines), deviceName: name) })
        }
    }

    /// Waits until the other device lets this one in. The screen runs it while the number is shown.
    func waitForApproval() async {
        while joining != nil, !Task.isCancelled {
            do {
                if let secret = try await notes.run({ try $0.syncFinishJoin() }) {
                    try await keep(secret)
                    joining = nil
                    await update()
                    keepGoing()
                    return
                }
            } catch {
                guard isPassing(error) else {
                    fail(error)
                    return await cancelPairing()
                }
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Without the secret this device could not read anything after a restart, so sync is not left half on.
    private func keep(_ secret: String) async throws {
        guard let account else { throw CancellationError() }
        let keys = keys
        do {
            try await Task.detached { try keys.save(secret, named: account) }.value
        } catch {
            try? await notes.run { try $0.syncTurnOff() }
            throw error
        }
    }

    // MARK: Devices

    func offerCode() async {
        await act { [self] in
            request = nil
            code = try await notes.run { try $0.syncPairingCode() }
        }
    }

    /// Waits for a device that uses the code. The screen runs it while the code is shown.
    func waitForDevice() async {
        while let code, request == nil, !Task.isCancelled {
            guard Double(code.expiresAtMs) / 1000 > Date.now.timeIntervalSince1970 else {
                problem = tr("The code has expired. Make a new one.")
                return await cancelPairing()
            }
            do { request = try await notes.run { try $0.syncPairingRequest() } } catch {
                guard isPassing(error) else {
                    fail(error)
                    return await cancelPairing()
                }
            }
            if request == nil { try? await Task.sleep(for: .seconds(2)) }
        }
    }

    func approve() async {
        await act { [self] in
            try await notes.run { try $0.syncApprovePairing() }
            (code, request) = (nil, nil)
        }
        await sync()
    }

    func cancelPairing() async {
        (code, request, joining) = (nil, nil, nil)
        try? await notes.run { $0.syncCancelPairing() }
    }

    func remove(_ device: SyncDevice) async {
        await act { [self] in try await notes.run { try $0.syncRemoveDevice(id: device.id) } }
    }

    func replaceWords() async {
        await act { [self] in
            do { words = try await notes.run { try $0.syncReplaceRecoveryWords() } } catch {
                // The server may have accepted them even though the answer was lost.
                throw WordsLost(cause: Self.text(of: error))
            }
        }
    }

    private struct WordsLost: LocalizedError {
        let cause: String
        var errorDescription: String? { tr("\(cause) The old words may no longer work. Make new ones again.") }
    }

    func turnOff(deletingServerCopy: Bool = false) async {
        rounds?.cancel()
        pause?.cancel()
        await act { [self] in
            try await notes.run { try deletingServerCopy ? $0.syncDeleteServerCopy() : $0.syncTurnOff() }
            (words, code, request, skipped, manyDeletions) = (nil, nil, nil, [], nil)
            if let account {
                let keys = keys
                try await Task.detached { try keys.save(nil, named: account) }.value
            }
        }
        if status?.state == .on { keepGoing() }
    }

    // MARK: Problems

    private func act(_ work: () async throws -> Void) async {
        guard !busy else { return }
        (busy, problem) = (true, nil)
        do { try await work() } catch { fail(error) }
        busy = false
        await update()
    }

    private func fail(_ error: Error) {
        if !(error is CancellationError) { problem = Self.text(of: error) }
    }

    /// Worth asking again a moment later.
    private func isPassing(_ error: Error) -> Bool {
        guard case NoterError.Sync(let problem) = error else { return false }
        return switch problem {
        case .offline, .busy: true
        default: false
        }
    }

    static func text(of error: Error) -> String {
        guard case NoterError.Sync(let problem) = error else { return error.localizedDescription }
        return switch problem {
        case .off: tr("Encrypted sync is off for this folder.")
        case .alreadyOn: tr("Encrypted sync is already on for this folder.")
        case .locked, .wrongSecret: tr("The key of this device does not fit. Turn sync off here and add this device again.")
        case .invalidAddress: tr("The address has to start with https://.")
        case .offline: tr("The server does not answer. Your notes are safe here, and Noter will try again.")
        case .unexpectedAnswer(let detail): tr("The server gave an answer that Noter does not understand: \(detail)")
        case .signupRefused: tr("The server did not accept the password.")
        case .notMember: tr("This device is no longer on the list. It was removed on another device.")
        case .remoteMissing: tr("The server no longer has these notes.")
        case .full: tr("There is no more room on the server.")
        case .wrongClock: tr("The clock of this device or of the server is wrong.")
        case .rolledBack: tr("The server returned older notes than before. Nothing was changed here. Check the server.")
        case .damaged: tr("The data from the server is damaged or was changed. Nothing was changed here.")
        case .newerFormat: tr("Another device uses a newer Noter. Update this one.")
        case .busy: tr("Other devices are changing the notes right now. Noter will try again.")
        case .invalidCode: tr("This is not a code from Noter.")
        case .codeExpired: tr("The code has expired. Make a new one.")
        case .codeUsed: tr("This code was already used. If it was not you, do not let that device in.")
        case .noPairing: tr("No device is waiting. Start again.")
        case .invalidWords: tr("Check the words: one is misspelled, missing or in the wrong place.")
        case .unknownWords: tr("The server has no notes for these words.")
        case .invalidDevice: tr("This device or its name cannot be used here.")
        case .noRandomness: tr("The system gave no random numbers, so no key was made.")
        }
    }

    static func moment(_ ms: Int64) -> String {
        Date(timeIntervalSince1970: Double(ms) / 1000).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Language.current.locale))
    }
}

extension SkipReason {
    var text: String {
        switch self {
        case .nameNotAllowed: tr("This name cannot be used on every system.")
        case .nameTaken: tr("Another file has the same name, apart from capital letters.")
        case .cannotRead: tr("The file cannot be read.")
        case .cannotWrite: tr("The file cannot be written.")
        case .damaged: tr("Its data on the server is damaged or missing.")
        case .changing: tr("It is still being written.")
        }
    }
}

/// Two of the words are asked for, so that they are really written down.
struct WordsCheck {
    let words: [String]
    let asked: [Int]
    var answers = ["", ""]

    init(_ text: String) {
        words = text.split(separator: " ").map(String.init)
        asked = words.indices.shuffled().prefix(2).sorted()
    }

    var isRight: Bool { zip(asked, answers).allSatisfy { words[$0] == $1.trimmingCharacters(in: .whitespaces).lowercased() } }
}
