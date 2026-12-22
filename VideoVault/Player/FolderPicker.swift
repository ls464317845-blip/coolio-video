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
    /// 返回安全作用域 URL 与在用户选中当下立即生成的 bookmark（延迟生成会失败）
    let onPick: (URL, Data) -> Void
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
            guard let url = urls.first else {
                controller.dismiss(animated: true) { self.parent.onDismiss() }
                return
            }
            // 用户选中的这一刻权限一定有效：立即开启安全作用域访问并生成 bookmark。
            // 不再用 isDirectoryKey / hasDirectoryPath 做校验：部分文件提供者在安全作用域下
            // 读取资源值会失败，导致「选了文件夹却被当成文件拒绝」而无法保存。
            // 选择器本身配置为 [.folder]，返回的一定是目录。
            let didAccess = url.startAccessingSecurityScopedResource()
            do {
                // 优先最小化 bookmark；个别文件提供者不支持时退回默认选项
                let data: Data
                if let minimal = try? url.bookmarkData(
                    options: [.minimalBookmark],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                ) {
                    data = minimal
                } else {
                    data = try url.bookmarkData(
                        options: [],
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                }
                // 先在回调里把 (URL, bookmark) 交给上层：上层会立刻用 bookmark 解析出
                // 新的安全作用域 URL 并同步落盘，不依赖选择器关闭后的临时权限。
                self.parent.onPick(url, data)
                if didAccess { url.stopAccessingSecurityScopedResource() }
                controller.dismiss(animated: true)
            } catch {
                if didAccess { url.stopAccessingSecurityScopedResource() }
                controller.dismiss(animated: true) {
                    self.parent.onReject("授权文件夹失败：\(error.localizedDescription)")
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
