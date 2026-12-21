import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 选择「文件夹」并授予整个文件夹（含所有子目录）的递归访问权限。
///
/// 依据 Apple 文档《Providing access to directories》：
/// - 必须用 `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`；
/// - 必须用 `present(_:animated:)` 真正模态弹出，不能把 picker 直接作为 SwiftUI sheet 的 root，
///   否则系统会退化为「选文件」模式（这正是之前能选到文件的原因）；
/// - 返回的是 security-scoped URL，可保存 bookmark 递归访问整个文件夹。
struct FolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onReject: (String) -> Void
    /// 用户取消时关闭外层 sheet，同步 SwiftUI 状态
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> FolderPickerHostViewController {
        let host = FolderPickerHostViewController()
        host.view.backgroundColor = .clear
        let coordinator = context.coordinator
        host.onReady = { hostVC in
            coordinator.presentPicker(from: hostVC)
        }
        return host
    }

    func updateUIViewController(_ uiViewController: FolderPickerHostViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: FolderPicker
        private var didPresent = false

        init(_ parent: FolderPicker) { self.parent = parent }

        func presentPicker(from host: UIViewController) {
            guard !didPresent else { return }
            didPresent = true
            // 只请求 .folder，系统据此进入「选择文件夹」模式并授予整个目录的访问权限
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
            picker.delegate = self
            // 宿主 viewDidAppear 已触发，再异步一拍确保宿主已进入窗口层级
            DispatchQueue.main.async {
                host.present(picker, animated: false)
            }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let picked = urls.first
            controller.dismiss(animated: true) {
                guard let url = picked else {
                    self.parent.onDismiss()
                    return
                }
                // 双保险：只有确认为目录才授权
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                let isDirectory = values?.isDirectory ?? url.hasDirectoryPath
                if isDirectory {
                    self.parent.onPick(url)
                } else {
                    self.parent.onReject(VaultError.notFolder.localizedDescription)
                }
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            controller.dismiss(animated: true) {
                self.parent.onDismiss()
            }
        }
    }
}

/// 透明宿主控制器：在 viewDidAppear 后以模态方式弹出真正的文件夹选择器。
final class FolderPickerHostViewController: UIViewController {
    var onReady: ((UIViewController) -> Void)?
    private var didTrigger = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didTrigger else { return }
        didTrigger = true
        onReady?(self)
    }
}
