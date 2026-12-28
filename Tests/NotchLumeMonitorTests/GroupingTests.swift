import Foundation
import XCTest
@testable import NotchLumeMonitor

final class GroupingTests: XCTestCase {
    private func entry(_ pid: Int32, _ name: String, path: String?, cpu: Double? = 1, mem: UInt64? = 100, threads: Int? = 2, user: String? = "gui") -> ProcessEntry {
        ProcessEntry(id: ProcessKey(pid: pid, startSeconds: 1), parentPID: 1, name: name, path: path, user: user,
                     cpuPercent: cpu, memoryBytes: mem, threads: threads)
    }
    private let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    private let chromeHelper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"

    func testOutermostBundleIsTheOuterApp() {
        XCTAssertEqual(ProcessGrouper.outermostBundlePath(of: chromeHelper), "/Applications/Google Chrome.app")
        XCTAssertEqual(ProcessGrouper.outermostBundlePath(of: chrome), "/Applications/Google Chrome.app")
        XCTAssertEqual(ProcessGrouper.outermostBundlePath(of: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"),
                       "/System/Library/CoreServices/Finder.app")
        XCTAssertNil(ProcessGrouper.outermostBundlePath(of: "/usr/sbin/cfprefsd"))
        XCTAssertNil(ProcessGrouper.outermostBundlePath(of: "/opt/tools/.app/bin/x"), "'.app' sozinho não é um bundle")
    }

    func testHelpersJoinTheirAppAndTotalsSumOnlyReadValues() throws {
        let entries = [
            entry(10, "Google Chrome", path: chrome, cpu: 5, mem: 1000, threads: 10),
            entry(11, "Google Chrome Helper (Renderer)", path: chromeHelper, cpu: 3, mem: 500, threads: 5),
            entry(12, "Google Chrome Helper (Renderer)", path: chromeHelper, cpu: 2, mem: 250, threads: 4),
        ]
        let nodes = ProcessGrouper().group(entries)
        XCTAssertEqual(nodes.count, 1)
        let g = nodes[0]
        XCTAssertTrue(g.isGroup)
        XCTAssertEqual(g.title, "Google Chrome")        // sem Bundle real, o nome vem do .app
        XCTAssertEqual(g.processCount, 3)
        XCTAssertEqual(g.cpu, 10)
        XCTAssertEqual(g.memory, 1750)
        XCTAssertEqual(g.threads, 19)
        XCTAssertFalse(g.cpuPartial || g.memoryPartial || g.threadsPartial)
        XCTAssertEqual(g.children.count, 3)
    }

    func testPartialGroupIsMarkedAndAllUnreadableStaysNil() {
        let partial = ProcessGrouper().group([
            entry(10, "A", path: chrome, cpu: 5, mem: 1000), entry(11, "H", path: chromeHelper, cpu: nil, mem: nil, threads: nil),
        ])[0]
        XCTAssertEqual(partial.cpu, 5)
        XCTAssertTrue(partial.cpuPartial)
        XCTAssertTrue(partial.memoryPartial)
        XCTAssertEqual(ProcessColumn.cpu.text(for: partial), "≥ 5,0")
        let none = ProcessGrouper().group([
            entry(10, "A", path: chrome, cpu: nil, mem: nil, threads: nil), entry(11, "H", path: chromeHelper, cpu: nil, mem: nil, threads: nil),
        ])[0]
        XCTAssertNil(none.cpu)
        XCTAssertNil(none.memory)
        XCTAssertEqual(ProcessColumn.cpu.text(for: none), "—")
        XCTAssertEqual(ProcessColumn.memory.text(for: none), "—")
    }

    func testUnreadablePathNeverGetsGuessedIntoAGroup() {
        let nodes = ProcessGrouper().group([
            entry(1, "launchd", path: nil, cpu: nil, mem: nil), entry(2, "launchd2", path: nil, cpu: nil, mem: nil),
        ])
        XCTAssertEqual(nodes.count, 2)
        XCTAssertTrue(nodes.allSatisfy { !$0.isGroup })
    }

    func testPlainExecutablesGroupOnlyByIdenticalPath() {
        let nodes = ProcessGrouper().group([
            entry(1, "node", path: "/usr/local/bin/node"), entry(2, "node", path: "/usr/local/bin/node"),
            entry(3, "node", path: "/opt/other/node"), entry(4, "zsh", path: "/bin/zsh"),
        ])
        XCTAssertEqual(nodes.count, 3)       // 2 node iguais juntos; o node de outro caminho e o zsh soltos
        XCTAssertEqual(nodes.filter(\.isGroup).count, 1)
        XCTAssertEqual(nodes.first(where: \.isGroup)?.processCount, 2)
    }

    func testGroupingConservesEveryProcess() {
        let entries = ProcessCollector().collect(now: MonotonicClock.now()).entries
        let nodes = ProcessGrouper().group(entries)
        XCTAssertEqual(nodes.reduce(0) { $0 + $1.processCount }, entries.count)
        XCTAssertEqual(nodes.reduce(0) { $0 + ($1.isGroup ? $1.children.count : 1) }, entries.count)
    }

    func testFilterKeepsMatchingChildrenAndSorts() {
        let g = ProcessGrouper().group([
            entry(10, "Google Chrome", path: chrome, cpu: 1), entry(11, "Helper X", path: chromeHelper, cpu: 7),
            entry(20, "Safari", path: "/Applications/Safari.app/Contents/MacOS/Safari", cpu: 3),
        ])
        let (all, countAll) = MonitorStore.filterAndSort(g, query: "", column: .cpu, ascending: false)
        XCTAssertEqual(all.map(\.title), ["Google Chrome", "Safari"])      // Chrome: 8 > Safari: 3
        XCTAssertEqual(all[0].children.map(\.pid), [11, 10])               // dentro do grupo, também por CPU
        XCTAssertEqual(countAll, 3)
        let (found, count) = MonitorStore.filterAndSort(ProcessGrouper().group([
            entry(10, "Google Chrome", path: chrome), entry(11, "Helper X", path: chromeHelper)]), query: "helper", column: .name, ascending: true)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].children.count, 1)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(MonitorStore.filterAndSort(g, query: "11", column: .pid, ascending: true).0.count, 1)   // por PID
    }
}
