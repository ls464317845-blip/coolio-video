import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 文件夹选择器。使用 UIDocumentPickerViewController 的 .folder 类型，
/// 这是 iOS 上可靠选择「文件夹」（而非文件）的公开 API，并返回可持久化的安全作用域 URL。
/// 同时在代理里再次校验选中的 URL 必须是目录，即使系统界面允许点到文件也绝不会被授权。
struct FolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onReject: (String) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: FolderPicker
        init(_ parent: FolderPicker) { self.parent = parent }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            // 只接受文件夹：优先读取 isDirectory，退回 URL 尾部斜杠标记
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            let isDirectory = values?.isDirectory ?? url.hasDirectoryPath
            if isDirectory {
                parent.onPick(url)
            } else {
                parent.onReject(VaultError.notFolder.localizedDescription)
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {}
    }
}
