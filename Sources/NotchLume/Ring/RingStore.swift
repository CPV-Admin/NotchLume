import AppKit
import NotchLumeRing

/// Tecla que abre o anel enquanto se arrasta um ficheiro.
enum RingTrigger: String, CaseIterable, Identifiable {
    case option, command, control
    var id: String { rawValue }
    var label: String { switch self { case .option: "⌥ Opção"; case .command: "⌘ Comando"; case .control: "⌃ Controlo" } }
    var flag: NSEvent.ModifierFlags { switch self { case .option: .option; case .command: .command; case .control: .control } }
}

/// Configuração do anel: ações de cada tipo de ficheiro e formatos preferidos.
@MainActor
final class RingStore: ObservableObject {
    static let shared = RingStore()
    private let defaults = UserDefaults.standard

    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "notchlume.ring.enabled"); RingController.shared.settingsChanged() } }
    @Published var starter: Bool { didSet { defaults.set(starter, forKey: "notchlume.ring.starter") } }
    @Published var trigger: RingTrigger { didSet { defaults.set(trigger.rawValue, forKey: "notchlume.ring.trigger") } }
    @Published var toShelf: Bool { didSet { defaults.set(toShelf, forKey: "notchlume.ring.toShelf") } }
    @Published var layout: RingLayout {
        didSet { if layout != oldValue, let data = try? JSONEncoder().encode(layout) { defaults.set(data, forKey: "notchlume.ring.layout") } }
    }

    private init() {
        defaults.register(defaults: ["notchlume.ring.enabled": true, "notchlume.ring.starter": true])
        enabled = defaults.bool(forKey: "notchlume.ring.enabled")
        starter = defaults.bool(forKey: "notchlume.ring.starter")
        trigger = RingTrigger(rawValue: defaults.string(forKey: "notchlume.ring.trigger") ?? "") ?? .option
        toShelf = defaults.bool(forKey: "notchlume.ring.toShelf")
        layout = defaults.data(forKey: "notchlume.ring.layout").flatMap { try? JSONDecoder().decode(RingLayout.self, from: $0) } ?? .standard
    }

    func actions(_ kind: RingKind) -> [RingAction] { layout.actions(kind) }

    func edit(_ kind: RingKind, _ change: (inout [RingAction]) -> Void) {
        var list = layout.actions(kind)
        change(&list)
        layout.rings[kind.rawValue] = list
    }

    func update(_ kind: RingKind, _ action: RingAction) {
        edit(kind) { list in if let i = list.firstIndex(where: { $0.id == action.id }) { list[i] = action } }
    }

    func move(_ kind: RingKind, _ id: String, by step: Int) {
        edit(kind) { list in
            guard let i = list.firstIndex(where: { $0.id == id }), list.indices.contains(i + step) else { return }
            list.swapAt(i, i + step)
        }
    }

    func add(_ kind: RingKind, _ type: String, value: String = "", title: String? = nil) {
        let t = RingCatalog.template(type, value: value)
        edit(kind) { $0.append(RingAction(type, title ?? t.title, t.symbol, value: value)) }
    }
}
