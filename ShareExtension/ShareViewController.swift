import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// Native iOS Share Extension entry point allowing instant encrypted saving from the Photos app into Vault folders.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let items = extractSharedAttachments()
        let rootView = ShareExtensionView(
            attachments: items,
            onDismiss: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            },
            onCancel: { [weak self] in
                let err = NSError(domain: "com.safevault.dailynotes.share", code: 0, userInfo: nil)
                self?.extensionContext?.cancelRequest(withError: err)
            }
        )
        .environment(\.layoutDirection, .rightToLeft)

        let hosting = UIHostingController(rootView: rootView)
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        hosting.view.backgroundColor = .clear
        view.addSubview(hosting.view)

        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hosting.didMove(toParent: self)
    }

    private func extractSharedAttachments() -> [SharedAttachmentDescriptor] {
        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            return []
        }

        var result: [SharedAttachmentDescriptor] = []
        for extItem in extensionItems {
            guard let providers = extItem.attachments else { continue }
            for provider in providers {
                if let descriptor = classifyProvider(provider) {
                    result.append(descriptor)
                }
            }
        }
        return result
    }

    private func classifyProvider(_ provider: NSItemProvider) -> SharedAttachmentDescriptor? {
        // Check movie/video first (so videos are not misclassified if they also expose a preview image)
        let isPureMovie = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier)
            && !provider.hasItemConformingToTypeIdentifier(UTType.livePhoto.identifier)

        if isPureMovie {
            let typeId = bestTypeIdentifier(for: provider, conformingTo: .movie) ?? UTType.movie.identifier
            return SharedAttachmentDescriptor(provider: provider, kind: .video, typeIdentifier: typeId)
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let typeId = bestTypeIdentifier(for: provider, conformingTo: .image) ?? UTType.image.identifier
            return SharedAttachmentDescriptor(provider: provider, kind: .photo, typeIdentifier: typeId)
        }

        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
            let typeId = bestTypeIdentifier(for: provider, conformingTo: .movie) ?? UTType.movie.identifier
            return SharedAttachmentDescriptor(provider: provider, kind: .video, typeIdentifier: typeId)
        }

        return nil
    }

    private func bestTypeIdentifier(for provider: NSItemProvider, conformingTo target: UTType) -> String? {
        for identifier in provider.registeredTypeIdentifiers {
            if let ut = UTType(identifier), ut.conforms(to: target) {
                return identifier
            }
        }
        return nil
    }
}

struct SharedAttachmentDescriptor: Identifiable {
    let id = UUID()
    let provider: NSItemProvider
    let kind: MediaKind
    let typeIdentifier: String
}
