import AppKit
import Probe
import SystemConfiguration

let ram = Double(ProcessInfo.processInfo.physicalMemory)
let cores = ProcessInfo.processInfo.activeProcessorCount

func setting(_ key: String) -> String {
    var bytes = [CChar](repeating: 0, count: 256)
    var size = bytes.count
    guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return "—" }
    if size == 4 { return String(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }) }
    return bytes.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
}

func rate(_ value: Double, _ previous: Double?, _ seconds: Double) -> Double {
    guard let previous, previous >= 0, value >= previous, seconds > 0 else { return -1 }
    return (value - previous) / seconds
}

struct Identity: Hashable {
    let pid: Int32
    let birth: UInt64
}

struct Row: Identifiable {
    let job: Job
    var name: String
    var cpu, memory, disk, network: Double
    var id: Identity { Identity(pid: job.pid, birth: job.birth) }
    var children = [Row]()
    var canStop: Bool { job.uid == getuid() && job.pid > 1 && job.pid != getpid() }
    func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || String(job.pid).contains(query)
    }
}

func grouped(_ raw: [Row], apps: [Int32: String]) -> [Row] {
    let index = Dictionary(raw.map { ($0.job.pid, $0) }, uniquingKeysWith: { a, _ in a })
    var children = [Int32: [Row]]()
    var roots = [Row]()
    for var row in raw {
        if let name = apps[row.job.pid] {
            row.name = name
            roots.append(row)
            continue
        }
        var parent = row.job.parent
        for _ in 0..<48 {
            guard parent > 1, apps[parent] == nil, let ancestor = index[parent] else { break }
            parent = ancestor.job.parent
        }
        if apps[parent] != nil, index[parent] != nil { children[parent, default: []].append(row) }
        else { roots.append(row) }
    }
    for i in roots.indices {
        guard let helpers = children[roots[i].job.pid] else { continue }
        roots[i].children = helpers
        for key in [\Row.cpu, \.memory, \.disk, \.network] {
            let values = ([roots[i]] + helpers).map { $0[keyPath: key] }.filter { $0 >= 0 }
            roots[i][keyPath: key] = values.isEmpty ? -1 : values.reduce(0,+)
        }
    }
    return roots
}

struct Link {
    var name: String
    var address: String
    var down, up: Double
}

func interfaces() -> [String: Link] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let head else { return [:] }
    defer { freeifaddrs(head) }
    var result = [String: Link]()
    var addresses = [String: String]()
    for p in sequence(first: head, next: { $0.pointee.ifa_next }) {
        let a = p.pointee
        let key = String(cString: a.ifa_name)
        guard key.hasPrefix("en"), a.ifa_flags & UInt32(IFF_UP) != 0, let addr = a.ifa_addr else { continue }
        if addr.pointee.sa_family == AF_LINK, let data = a.ifa_data {
            let d = data.load(as: if_data.self)
            result[key] = Link(name: key, address: "—", down: Double(d.ifi_ibytes), up: Double(d.ifi_obytes))
        } else if addr.pointee.sa_family == AF_INET {
            var buf = [CChar](repeating: 0, count: 64)
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buf, 64, nil, 0, NI_NUMERICHOST) == 0 {
                addresses[key] = buf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            }
        }
    }
    for (key, address) in addresses { result[key]?.address = address }
    return result
}

struct Sample {
    var time = ProcessInfo.processInfo.systemUptime
    var machine = Machine()
    var cpu = -1.0, read = -1.0, write = -1.0, down = -1.0, up = -1.0
    var perCore = [Double]()
    var links = [Link]()
    var count = 0, threads = 0
    var free = -1.0, capacity = -1.0
}

// Keep network accounting optional. One streaming reader, never one process per tick.
actor Sampler {
    private var previous = [Int32: Job]()
    private var last = Sample()
    private var links = [String: Link]()
    private var reader: Process?
    private var traffic = [Int32: Double]()
    private var networkTime = 0.0

    func network(_ enabled: Bool) {
        if !enabled {
            reader?.terminate()
            reader = nil
            traffic = [:]
            return
        }
        guard reader == nil else { return }
        // nettop block-buffers pipes, but flushes every row on a terminal.
        var master:Int32 = -1, slave:Int32 = -1
        guard openpty(&master,&slave,nil,nil,nil) == 0 else { return }
        let input = FileHandle(fileDescriptor:master,closeOnDealloc:true)
        let output = FileHandle(fileDescriptor:slave,closeOnDealloc:true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        p.arguments = ["-n","-P","-x","-L","0","-J","bytes_in,bytes_out"]
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return }
        try? output.close()
        reader = p
        Task {
            var batch = [Int32: Double](), old = [Int32: Double]()
            var start = 0.0
            do {
                for try await line in input.bytes.lines {
                    guard reader === p else { return }
                    if line.hasPrefix(",bytes_in") {
                        let now = ProcessInfo.processInfo.systemUptime
                        traffic = [:]
                        for (pid, bytes) in batch { traffic[pid] = rate(bytes, old[pid], now - start) }
                        networkTime = now
                        start = now
                        old = batch
                        batch = [:]
                    } else {
                        let parts = line.split(separator: ",")
                        if parts.count >= 3, let suffix = parts[0].split(separator: ".").last,
                           let pid = Int32(suffix), let input = Double(parts[1]), let output = Double(parts[2]) {
                            batch[pid] = input + output
                        }
                    }
                }
            } catch {}
            if reader === p { reader = nil; traffic = [:] }
        }
    }

    func snapshot(apps: [Int32: String]) -> (Sample, [Row]) {
        var s = Sample()
        let dt = s.time - last.time
        s.machine = measure()
        var busy = 0.0, total = 0.0
        for i in 0..<s.machine.count {
            let b = ticks(&s.machine,i,0) - ticks(&last.machine,i,0)
            let t = ticks(&s.machine,i,1) - ticks(&last.machine,i,1)
            let valid = last.machine.count == s.machine.count && t > 0 && b >= 0 && b <= t
            s.perCore.append(valid ? 100*b/t : -1)
            if valid { busy += b; total += t }
        }
        if total > 0 { s.cpu = 100*busy/total }
        if last.machine.count > 0 {
            s.read = rate(s.machine.read, last.machine.read, dt)
            s.write = rate(s.machine.write, last.machine.write, dt)
        }
        let current = interfaces()
        for (key, var link) in current.sorted(by: { $0.key < $1.key }) {
            guard let old = links[key], dt > 0 else { continue }
            func delta(_ a: Double, _ b: Double) -> Double { Double(UInt32(a) &- UInt32(b)) / dt }
            link.down = delta(link.down, old.down)
            link.up = delta(link.up, old.up)
            if link.address != "—" || link.down + link.up > 0 { s.links.append(link) }
            s.down = max(0,s.down) + link.down
            s.up = max(0,s.up) + link.up
        }
        links = current
        if let disk = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey,.volumeAvailableCapacityKey]) {
            s.free = Double(disk.volumeAvailableCapacity ?? -1)
            s.capacity = Double(disk.volumeTotalCapacity ?? -1)
        }
        var buffer: UnsafeMutablePointer<Job>?
        let n = jobs(&buffer)
        defer { free(buffer) }
        var rows = [Row](), next = [Int32: Job]()
        for var j in UnsafeBufferPointer(start: buffer, count: Int(n)) {
            let old = previous[j.pid].flatMap { $0.birth == j.birth ? $0 : nil }
            let name = withUnsafeBytes(of: &j.name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let cpu = rate(j.cpu, old?.cpu, dt)
            rows.append(Row(job: j, name: name, cpu: cpu < 0 ? -1 : min(100,cpu*100/Double(cores)),
                            memory: j.memory, disk: rate(j.io, old?.io, dt),
                            network: s.time-networkTime < 4 && old != nil ? traffic[j.pid] ?? -1 : -1))
            next[j.pid] = j
            s.threads += Int(j.threads)
        }
        s.count = rows.count
        previous = next
        last = s
        return (s, grouped(rows, apps: apps))
    }
}
