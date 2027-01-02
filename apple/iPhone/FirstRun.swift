import SwiftUI

/// The first screen: where the notes are kept. Every way leads to ordinary files.
struct FirstRun: View {
    let model: PhoneModel
    @AppStorage(Language.key) private var language = Language.en.rawValue
    @State private var choosing = false
    @State private var working = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Image(systemName: "text.badge.checkmark").font(.system(.largeTitle, weight: .light)).foregroundStyle(Color(\.accent)).accessibilityHidden(true)
                    Spacer()
                    Picker(tr("Language"), selection: $language) { ForEach(Language.allCases) { Text($0.name).tag($0.rawValue) } }
                        .onChange(of: language) { Language.current.apply() }.labelsHidden().tint(Color(\.secondary))
                }
                Text(tr("Welcome to Noter")).font(.largeTitle.weight(.bold)).fixedSize(horizontal: false, vertical: true).padding(.top, 22)
                Text(tr("Your notes are ordinary Markdown files in a folder you choose. They stay yours and open in any editor."))
                    .foregroundStyle(Color(\.secondary)).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                Text(tr("Where do you keep your notes?")).font(.headline).padding(.top, 36).padding(.bottom, 12)
                if let problem = model.folderProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Color(\.block), in: RoundedRectangle(cornerRadius: 14, style: .continuous)).padding(.bottom, 10)
                }
                VStack(spacing: 10) {
                    WayIn(symbol: "icloud", title: tr("In iCloud Drive"), detail: tr("The same notes on your iPhone and Mac")) { start { await model.openCloud() } }
                    WayIn(symbol: "iphone", title: tr("On this iPhone"), detail: tr("In the Files app, under Noter. No account needed.")) { start { await model.createFolder() } }
                    WayIn(symbol: "folder", title: tr("Open a folder with notes"), detail: tr("Also from Obsidian. Noter moves nothing and renames nothing.")) { choosing = true }
                }
                .disabled(working).opacity(working ? 0.5 : 1)
                Text(tr("You can change this later in Settings.")).font(.footnote).foregroundStyle(Color(\.secondary)).padding(.top, 16)
            }
            .frame(maxWidth: 520, alignment: .leading).padding(.horizontal, 24).padding(.top, 40).padding(.bottom, 24).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize).background(Color(\.content))
        .overlay { if working { ProgressView() } }
        .folderPicker(isPresented: $choosing, model: model)
    }

    private func start(_ work: @escaping () async -> Void) {
        working = true
        Task { await work(); working = false }
    }
}

private struct WayIn: View {
    let symbol: String
    let title: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Color(\.accent)).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(detail).font(.subheadline).foregroundStyle(Color(\.secondary))
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(\.ring)).accessibilityHidden(true)
            }
            .padding(.horizontal, 18).padding(.vertical, 14).frame(minHeight: 76)
            .background(Color(\.block), in: RoundedRectangle(cornerRadius: 18, style: .continuous)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

extension View {
    func folderPicker(isPresented: Binding<Bool>, model: PhoneModel) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): Task { await model.choose(url) }
            case .failure(let error): model.report(error)
            }
        }
    }
}
