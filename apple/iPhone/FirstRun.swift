import SwiftUI

/// Where the notes are: a new folder on this iPhone or one the user has, also in iCloud Drive.
struct FirstRun: View {
    let model: PhoneModel
    @State private var choosing = false
    @State private var working = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "text.badge.checkmark").font(.system(.largeTitle, weight: .light)).foregroundStyle(Color(\.accent)).accessibilityHidden(true)
                Text(tr("Where do you keep your notes?")).font(.largeTitle.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                Text(tr("Noter opens an ordinary folder of Markdown files. It moves nothing and renames nothing."))
                    .foregroundStyle(Color(\.secondary))
                if let problem = model.folderProblem {
                    Label(problem, systemImage: "exclamationmark.triangle").font(.subheadline)
                        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Color(\.block), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .frame(maxWidth: 520, alignment: .leading).padding(.horizontal, 24).padding(.top, 72)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button(tr("Open a folder")) { choosing = true }.buttonStyle(WideButton())
                Button(tr("Start on this iPhone")) {
                    working = true
                    Task { await model.createFolder(); working = false }
                }
                .buttonStyle(WideButton(quiet: true))
                Text(tr("A folder in iCloud Drive keeps the same notes on your iPhone and Mac. A folder on this iPhone stays in the Files app under Noter."))
                    .font(.footnote).foregroundStyle(Color(\.secondary)).multilineTextAlignment(.center).padding(.top, 4)
            }
            .disabled(working).frame(maxWidth: 520).padding(.horizontal, 24).padding(.bottom, 12)
        }
        .background(Color(\.content))
        .folderPicker(isPresented: $choosing, model: model)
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
