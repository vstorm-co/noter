import SwiftUI
import UIKit

/// Opens from the share menu of other apps.
final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        AppGroup.shared?.useLanguage()
        let draft = ShareDraft(group: AppGroup.shared)
        let screen = UIHostingController(rootView: ShareScreen(draft: draft) { [weak self] saved in
            draft.clean()
            if saved { self?.extensionContext?.completeRequest(returningItems: nil) } else { self?.extensionContext?.cancelRequest(withError: CancellationError()) }
        })
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
        Task { await draft.load(items) }
    }
}
