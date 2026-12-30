import LocalAuthentication
import SwiftUI

final class AppLock: ObservableObject {
    @Published var locked = false
    @Published var vaultUnlocked = false
    private var wentToBackground = false
    private var isAuthenticating = false
    private var isVaultAuthenticating = false

    init() {
        if UserDefaults.standard.bool(forKey: "faceIDLock") {
            locked = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.unlock() }
        }
    }

    func didBackground() {
        wentToBackground = true
        vaultUnlocked = false
    }

    /// True when the app returns to the foreground and the lock setting is on.
    func lockOnReturn() -> Bool {
        defer { wentToBackground = false }
        guard wentToBackground, UserDefaults.standard.bool(forKey: "faceIDLock") else { return false }
        locked = true
        return true
    }

    func unlock() {
        guard !isAuthenticating else { return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            locked = false
            return
        }
        isAuthenticating = true
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock GrabVid") { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isAuthenticating = false
                if ok { self.locked = false }
            }
        }
    }

    func unlockVault(completion: @escaping (Bool) -> Void = { _ in }) {
        if vaultUnlocked {
            completion(true)
            return
        }
        guard !isVaultAuthenticating else { return }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            vaultUnlocked = true
            completion(true)
            return
        }
        isVaultAuthenticating = true
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock Private Vault") { [weak self] ok, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isVaultAuthenticating = false
                if ok { self.vaultUnlocked = true }
                completion(ok)
            }
        }
    }

    func lockVault() {
        vaultUnlocked = false
    }
}
