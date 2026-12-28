import AppKit
import SwiftUI

/// Colunas da tabela de processos.
public enum ProcessColumn: String, CaseIterable {
    case name, pid, user, cpu, memory, threads

    var title: String {
        switch self {
        case .name: return "Nome"
        case .pid: return "PID"
        case .user: return "Utilizador"
        case .cpu: return "CPU %"
        case .memory: return "Memória"
        case .threads: return "Threads"
        }
    }
    var width: CGFloat {
        switch self {
        case .name: return 240
        case .pid: return 60
        case .user: return 100
        case .cpu: return 64
        case .memory: return 86
        case .threads: return 64
        }
    }
    var isNumeric: Bool { self != .name && self != .user }

    /// Sentido inicial ao clicar no cabeçalho: números do maior para o menor, texto de A a Z.
    var defaultAscending: Bool { !isNumeric }

    /// "≥ " marca uma soma parcial: algum processo do grupo não foi legível, o total real é pelo menos este.
    func text(for n: ProcessNode) -> String {
        func partial(_ s: String, _ isPartial: Bool) -> String { isPartial && s != Fmt.dash ? "≥ " + s : s }
        switch self {
        case .name: return n.isGroup ? "\(n.title) (\(n.processCount))" : n.title
        case .pid: return n.pid.map { String($0) } ?? Fmt.dash
        case .user: return n.user ?? Fmt.dash
        case .cpu: return partial(Fmt.processCPU(n.cpu), n.cpuPartial)
        case .memory: return partial(Fmt.processMemory(n.memory), n.memoryPartial)
        case .threads: return partial(n.threads.map(String.init) ?? Fmt.dash, n.threadsPartial)
        }
    }

    /// `true` se `a` vem antes de `b` em ordem crescente. Um valor em falta (—) conta como o mais baixo.
    func isOrdered(_ a: ProcessNode, _ b: ProcessNode) -> Bool {
        switch self {
        case .name: return a.nameKey < b.nameKey
        case .pid: return a.pidKey < b.pidKey
        case .user: return a.userKey < b.userKey
        case .cpu: return a.cpuKey < b.cpuKey
        case .memory: return a.memoryKey < b.memoryKey
        case .threads: return a.threadsKey < b.threadsKey
        }
    }
}

/// Tabela de processos em `NSOutlineView` (linhas de grupo expansíveis). Com ~900 linhas a atualizar a
/// cada ciclo, o `Table` do SwiftUI custava mais CPU do que todo o resto do módulo; aqui só se desenham
/// as linhas visíveis, com células simples.
struct ProcessTableView: NSViewRepresentable {
    let nodes: [ProcessNode]
    let sortColumn: ProcessColumn
    let ascending: Bool
    let onSort: (ProcessColumn, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = NSOutlineView()
        outline.style = .plain
        outline.backgroundColor = .clear
        outline.rowHeight = 21
        outline.intercellSpacing = NSSize(width: 6, height: 0)
        outline.usesAlternatingRowBackgroundColors = false
        outline.allowsMultipleSelection = false
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.gridStyleMask = []
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        for column in ProcessColumn.allCases {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            c.title = column.title
            c.width = column.width
            c.minWidth = column == .name ? 120 : 50
            c.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column.defaultAscending)
            c.headerCell.alignment = column.isNumeric ? .right : .left
            // Células simples (não vistas): redesenhar 30 linhas por ciclo custa uma fração de recriar as vistas.
            let cell = NSTextFieldCell()
            cell.font = column.isNumeric ? .monospacedDigitSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 11)
            cell.textColor = .white
            cell.alignment = column.isNumeric ? .right : .left
            cell.lineBreakMode = .byTruncatingTail
            cell.isEditable = false
            c.dataCell = cell
            outline.addTableColumn(c)
            if column == .name { outline.outlineTableColumn = c }
        }
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        context.coordinator.outline = outline
        context.coordinator.onSort = onSort

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        c.onSort = onSort
        c.applySort(column: sortColumn, ascending: ascending)
        c.update(nodes: nodes)
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        weak var outline: NSOutlineView?
        var onSort: (ProcessColumn, Bool) -> Void = { _, _ in }
        private var roots: [ProcessNode] = []
        private var selected: String?
        private var expanded = Set<String>()
        private var reloading = false
        private var applyingSort = false

        func applySort(column: ProcessColumn, ascending: Bool) {
            guard let outline else { return }
            let wanted = NSSortDescriptor(key: column.rawValue, ascending: ascending)
            guard outline.sortDescriptors.first?.key != wanted.key || outline.sortDescriptors.first?.ascending != wanted.ascending else { return }
            applyingSort = true
            outline.sortDescriptors = [wanted]
            applyingSort = false
        }

        func update(nodes: [ProcessNode]) {
            guard let outline else { return }
            roots = nodes
            reloading = true
            outline.reloadData()
            // Os nós são novos a cada ciclo: volta a expandir os grupos que o utilizador tinha aberto.
            for node in roots where node.isGroup && expanded.contains(node.id) { outline.expandItem(node) }
            if let selected {
                for row in 0..<outline.numberOfRows {
                    if (outline.item(atRow: row) as? ProcessNode)?.id == selected {
                        outline.selectRowIndexes([row], byExtendingSelection: false)
                        break
                    }
                }
            }
            reloading = false
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? ProcessNode else { return roots.count }
            return node.children.count
        }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? ProcessNode else { return roots[index] }
            return node.children[index]
        }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? ProcessNode)?.isGroup ?? false }

        func outlineView(_ outlineView: NSOutlineView, objectValueFor tableColumn: NSTableColumn?, byItem item: Any?) -> Any? {
            guard let tableColumn, let column = ProcessColumn(rawValue: tableColumn.identifier.rawValue), let node = item as? ProcessNode else { return nil }
            return column.text(for: node)
        }

        func outlineView(_ outlineView: NSOutlineView, willDisplayCell cell: Any, for tableColumn: NSTableColumn?, item: Any) {
            guard let cell = cell as? NSTextFieldCell, let node = item as? ProcessNode else { return }
            // "—" (sem permissão) mais discreto que um valor medido; os grupos em negrito.
            let isDash = cell.stringValue == Fmt.dash
            cell.textColor = isDash ? NSColor.white.withAlphaComponent(0.35) : .white
            let numeric = ProcessColumn(rawValue: tableColumn?.identifier.rawValue ?? "")?.isNumeric ?? false
            let weight: NSFont.Weight = node.isGroup ? .semibold : .regular
            cell.font = numeric ? .monospacedDigitSystemFont(ofSize: 11, weight: weight) : .systemFont(ofSize: 11, weight: weight)
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !reloading, let node = notification.userInfo?["NSObject"] as? ProcessNode else { return }
            expanded.insert(node.id)
        }
        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !reloading, let node = notification.userInfo?["NSObject"] as? ProcessNode else { return }
            expanded.remove(node.id)
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard let outline, !reloading else { return }
            selected = (outline.item(atRow: outline.selectedRow) as? ProcessNode)?.id
        }

        func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            guard !applyingSort, let d = outlineView.sortDescriptors.first, let key = d.key, let column = ProcessColumn(rawValue: key) else { return }
            // Fora do callback do AppKit: a ordenação reconstrói os nós e recarrega a tabela.
            let asc = d.ascending
            DispatchQueue.main.async { [onSort] in onSort(column, asc) }
        }
    }
}
