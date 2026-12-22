import Combine
import Foundation

/// Definições rápidas do Rosto, para o painel dentro do notch (as completas ficam na janela grande).
@MainActor
public final class FaceQuickSettings: ObservableObject {
    public static let shared = FaceQuickSettings()
    private var bag = Set<AnyCancellable>()

    private init() {
        Settings.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
        ProfileStore.shared.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bag)
    }

    public var screenUnlock: Bool { get { Settings.shared.screenUnlock } set { Settings.shared.screenUnlock = newValue } }
    public var awayLock: Bool { get { Settings.shared.awayLock } set { Settings.shared.awayLock = newValue } }
    public var awaySeconds: Double { get { Settings.shared.awaySeconds } set { Settings.shared.awaySeconds = newValue } }
    public var peekShield: Bool { get { Settings.shared.peekShield } set { Settings.shared.peekShield = newValue } }
    public var flashCheck: Bool { get { Settings.shared.flashCheck } set { Settings.shared.flashCheck = newValue } }

    /// Quantas aparências (registos do rosto) existem.
    public var appearanceCount: Int { ProfileStore.shared.profile?.appearances.count ?? 0 }
    public var lockedAppsCount: Int { Settings.shared.lockedApps.count }
    public var sudoActive: Bool { SudoBridge.isInstalled }
    public func refreshSudo() { objectWillChange.send() }
}
