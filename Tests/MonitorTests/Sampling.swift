import Testing
import Foundation
import Probe
@testable import applecore

@Test func rates() {
    #expect(rate(90, 30, 2) == 30)
    #expect(rate(20, 30, 1) < 0)
    #expect(rate(20, nil, 1) < 0)
    #expect(rate(10, 10, 0) < 0)
}

@Test func tree() {
    func make(_ pid: Int32, _ parent: Int32) -> Row {
        var j = Job()
        j.pid = pid
        j.parent = parent
        return Row(job: j, name: "test", cpu: 1, memory: 2, disk: -1, network: -1)
    }
    let rows = grouped([make(5,1), make(6,5), make(7,6), make(8,6)], apps: [5:"A",8:"B"])
    #expect(rows.count == 2)
    #expect(rows.first?.children.count == 2)
    #expect(rows.first?.cpu == 3)
    #expect(rows.first?.memory == 6)
    #expect(rows.first?.disk == -1)
    #expect(rows.last?.matches("b") == true)
}

@Test(arguments: [Int32(0),1]) func disposable(force: Int32) async throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    child.arguments = ["20"]
    try child.run()
    defer { if child.isRunning { child.terminate() } }
    let sampler = Sampler()
    let (_, rows) = await sampler.snapshot(apps: [:])
    let target = try #require(rows.first { $0.job.pid == child.processIdentifier })
    var stale = target.job
    stale.birth += 1
    #expect(stopJob(stale, force) == ESRCH)
    #expect(child.isRunning)
    #expect(stopJob(target.job, force) == 0)
    child.waitUntilExit()
    #expect(child.terminationStatus == (force == 1 ? SIGKILL : SIGTERM))
    let me = try #require(rows.first { $0.job.pid == getpid() })
    #expect(stopJob(me.job, 0) == EPERM)
}

@Test func live() async throws {
    let sampler = Sampler()
    let (a, _) = await sampler.snapshot(apps: [:])
    #expect(a.cpu < 0)
    try await Task.sleep(for: .milliseconds(500))
    let (b, rows) = await sampler.snapshot(apps: [:])
    #expect((0...100).contains(b.cpu))
    #expect(b.perCore.count == cores)
    #expect(b.machine.used > 0 && b.machine.used <= ram)
    #expect(rows.count > 1)
    print("CPU", b.cpu, "memory", b.machine.used, "GPU", b.machine.gpu, "read", b.read, "network", b.down, "processes", rows.count)
}

@Test func optionalTraffic() async throws {
    let sampler = Sampler()
    await sampler.network(true)
    _ = await sampler.snapshot(apps: [:])
    try await Task.sleep(for: .seconds(5))
    let (_, rows) = await sampler.snapshot(apps: [:])
    await sampler.network(false)
    let (_, stopped) = await sampler.snapshot(apps: [:])
    #expect(stopped.allSatisfy { $0.network < 0 })
    #expect(rows.contains { $0.network >= 0 })
    print("Network rows with counters:",rows.filter { $0.network >= 0 }.count)
}

@Test func formatting() {
    #expect(speed(-1) == "—")
    #expect(speed(1000) == "1.0 KB/s")
    #expect(bytes(1024) == "1.0 KB")
    #expect(percent(-1) == "—")
}
