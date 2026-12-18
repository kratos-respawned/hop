import Foundation

enum MemoryPressure: Int {
    case normal = 1, warning = 2, critical = 4
}

struct HogProcess {
    let pid: pid_t
    let memory: UInt64
    let cpu: Double
}

struct Hog {
    let key: String
    let name: String
    let processes: [HogProcess]
    var memory: UInt64 { processes.reduce(0) { $0 + $1.memory } }
    var cpu: Double { processes.reduce(0) { $0 + $1.cpu } }
}

struct LoadReading {
    let at: TimeInterval
    let pressure: MemoryPressure
    let swapUsed: UInt64
    let hogs: [Hog]
}

struct LoadWarning: Equatable {
    let key: String
    let name: String
    let title: String
    let body: String
    let pids: [pid_t]
}

struct LoadAlarm {
    let ram: UInt64
    let memoryTroubleFor: TimeInterval = 30
    let swapGrowthWindow: TimeInterval = 60
    let swapGrowthTrouble: UInt64 = 1 << 30
    let hogShareOfRAM = 0.15
    let busyCPU = 90.0
    let busyFor: TimeInterval = 120
    let cooldown: TimeInterval = 30 * 60
    let loneOffenderShare = 0.8

    private var memoryTroubleSince: TimeInterval?
    private var busySince: [String: TimeInterval] = [:]
    private var swapHistory: [(at: TimeInterval, used: UInt64)] = []
    private var warnedAt: [String: TimeInterval] = [:]

    init(ram: UInt64) { self.ram = ram }

    mutating func check(_ reading: LoadReading) -> LoadWarning? {
        swapHistory = swapHistory.filter { reading.at - $0.at <= swapGrowthWindow } + [(reading.at, reading.swapUsed)]
        let swapGrowth = reading.swapUsed - min(reading.swapUsed, swapHistory[0].used)
        let memoryTrouble = reading.pressure == .critical || swapGrowth >= swapGrowthTrouble
        memoryTroubleSince = memoryTrouble ? memoryTroubleSince ?? reading.at : nil

        let busy = reading.hogs.filter { $0.cpu >= busyCPU }
        busySince = Dictionary(uniqueKeysWithValues: busy.map { ($0.key, busySince[$0.key] ?? reading.at) })

        if let since = memoryTroubleSince, reading.at - since >= memoryTroubleFor,
           let biggest = reading.hogs.max(by: { $0.memory < $1.memory }),
           Double(biggest.memory) >= Double(ram) * hogShareOfRAM {
            return warn(about: biggest, at: reading.at, using: bytes(biggest.memory), by: { Double($0.memory) })
        }
        let busiest = busy.filter { reading.at - busySince[$0.key]! >= busyFor && !isCoolingDown($0.key, at: reading.at) }.max { $0.cpu < $1.cpu }
        return busiest.flatMap { warn(about: $0, at: reading.at, using: "\(Int($0.cpu.rounded()))% CPU", by: \.cpu) }
    }

    private func isCoolingDown(_ key: String, at now: TimeInterval) -> Bool {
        warnedAt[key].map { now - $0 < cooldown } ?? false
    }

    private mutating func warn(about hog: Hog, at now: TimeInterval, using amount: String, by measure: (HogProcess) -> Double) -> LoadWarning? {
        if isCoolingDown(hog.key, at: now) { return nil }
        warnedAt[hog.key] = now
        let title = "\(hog.name) is using \(amount)"
        let worst = hog.processes.max { measure($0) < measure($1) }!
        if hog.processes.count > 1 && measure(worst) >= hog.processes.map(measure).reduce(0, +) * loneOffenderShare {
            return LoadWarning(key: hog.key, name: hog.name, title: title, body: "Force Quit stops the one \(hog.name) process behind it. Click to see it in Metal Manager.", pids: [worst.pid])
        }
        return LoadWarning(key: hog.key, name: hog.name, title: title, body: "Force Quit stops \(hog.name). Click to see it in Metal Manager.", pids: hog.processes.map(\.pid))
    }
}

private func bytes(_ count: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .memory)
}

/// Rook's page processes that held too much memory for too long. Each is reported again every grace period while it stays over,
/// so a report that didn't get through is sent again.
struct HeavyPages {
    let limit: UInt64
    let grace: TimeInterval = 10
    private var heavySince: [pid_t: TimeInterval] = [:]
    private var reportedAt: [pid_t: TimeInterval] = [:]

    init(ram: UInt64) { limit = max(3 << 30, ram / 4) }

    mutating func check(_ pages: [HogProcess], at now: TimeInterval) -> [(page: HogProcess, seconds: Int)] {
        let heavy = pages.filter { $0.memory > limit }
        heavySince = heavySince.filter { pid, _ in heavy.contains { $0.pid == pid } }
        reportedAt = reportedAt.filter { pid, _ in heavy.contains { $0.pid == pid } }
        return heavy.compactMap { page in
            let since = heavySince[page.pid] ?? now
            heavySince[page.pid] = since
            guard now - (reportedAt[page.pid] ?? since) >= grace else { return nil }
            reportedAt[page.pid] = now
            return (page, Int(now - since))
        }
    }
}
