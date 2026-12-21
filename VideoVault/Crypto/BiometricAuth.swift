import Foundation
import LocalAuthentication

enum BiometricAuth {
    static var biometricName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        switch context.biometryType {
        case .faceID: return "面容 ID"
        case .touchID: return "触控 ID"
        case .opticID: return "虹膜 ID"
        case .none: return "设备密码"
        @unknown default: return "生物识别"
        }
    }

    static func isAvailable() -> Bool {
        var error: NSError?
        return LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
    }

    /// 进行面容/设备密码验证，成功后返回可复用的 LAContext（用于钥匙串读取）。
    static func evaluate(reason: String) async throws -> LAContext {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        context.localizedFallbackTitle = "使用密码"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            throw error ?? VaultError.biometryUnavailable
        }
        let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        guard success else { throw VaultError.locked }
        return context
    }
}
