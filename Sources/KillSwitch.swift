import Darwin
import Foundation
import UserNotifications

private let responsiblePid = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
    .map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }

final class KillSwitch: NSObject, UNUserNotificationCenterDelegate {
    private let category = "load"
    private let forceQuit = "force-quit"
    private let checkEvery: TimeInterval = 5
    private let systemFolders = ["/System/Library/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/bin/", "/Library/Apple/"]
    private let queue = DispatchQueue(label: "kill-switch", qos: .userInteractive)
    private lazy var ticker = DispatchSource.makeTimerSource(queue: queue)
    private var alarm = LoadAlarm(ram: ProcessInfo.processInfo.physicalMemory)
    private var heavyPages = HeavyPages(ram: ProcessInfo.processInfo.physicalMemory)
    private var pids = [pid_t](repeating: 0, count: 8192)
    private var owners: [pid_t: Owner?] = [:]
    private var cpuTimes: [pid_t: UInt64] = [:]
    private var checkedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    private let showApp: (_ appPath: String?, _ name: String) -> Void
    private let nanosecondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom)
    }()

    init(showApp: @escaping (_ appPath: String?, _ name: String) -> Void) {
        self.showApp = showApp
        super.init()
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: category, actions: [
            UNNotificationAction(identifier: forceQuit, title: "Force Quit", options: .destructive),
        ], intentIdentifiers: [])])
        ticker.setEventHandler { [weak self] in self?.check() }
        ticker.schedule(deadline: .now() + checkEvery, repeating: checkEvery, leeway: .seconds(1))
        ticker.resume()
    }

    private func check() {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let elapsed = Double(now - checkedAt)
        checkedAt = now
        let count = max(Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))), 0)
        var groups: [String: (name: String, processes: [HogProcess])] = [:]
        var times: [pid_t: UInt64] = [:]
        var known: [pid_t: Owner?] = [:]
        var rookPages: [HogProcess] = []
        for pid in pids.prefix(count) {
            let owner = owners[pid] ?? owner(of: pid)
            known[pid] = .some(owner)
            guard let owner else { continue }
            var usage = rusage_info_v4()
            let read = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard read == 0 else { continue }
            let cpuTime = UInt64(Double(usage.ri_user_time + usage.ri_system_time) * nanosecondsPerTick)
            times[pid] = cpuTime
            let previous = cpuTimes[pid] ?? cpuTime
            let cpu = cpuTime > previous ? Double(cpuTime - previous) / elapsed * 100 : 0
            let process = HogProcess(pid: pid, memory: usage.ri_phys_footprint, cpu: cpu)
            groups[owner.key, default: (owner.name, [])].processes.append(process)
            if owner.isRookPage { rookPages.append(process) }
        }
        cpuTimes = times
        owners = known
        let reading = LoadReading(at: Double(now) / 1e9, pressure: pressure(), swapUsed: swapUsed(),
                                  hogs: groups.map { Hog(key: $0.key, name: $0.value.name, processes: $0.value.processes) })
        if let warning = alarm.check(reading) { post(warning) }
        for (page, seconds) in heavyPages.check(rookPages, at: reading.at) {
            DispatchQueue.main.async {
                Suite.send(.heavyPage(pid: page.pid, footprint: page.memory, seconds: seconds), to: "dev.rook.browser") { _ in }
            }
        }
    }

    private func owner(of pid: pid_t) -> Owner? {
        guard pid != getpid(), let info = bsdInfo(pid), info.pbi_uid == getuid() else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        if path.contains(".xpc/") {
            guard let responsible = responsiblePid?(pid), responsible != pid, responsible > 1 else { return nil }
            guard let app = owners[responsible] ?? owner(of: responsible) else { return nil }
            return Owner(key: app.key, name: app.name, isRookPage: app.key.hasSuffix("/Rook.app") && path.contains("/com.apple.WebKit.WebContent.xpc/"))
        }
        guard !path.hasPrefix(Bundle.main.bundlePath + "/"), !systemFolders.contains(where: path.hasPrefix) else { return nil }
        let identity = ProcessTable.identify(pid)
        let name = identity.appPath.map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "") } ?? identity.name
        return Owner(key: identity.appPath ?? "\(pid)", name: name, isRookPage: false)
    }

    private func pressure() -> MemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return MemoryPressure(rawValue: Int(level)) ?? .normal
    }

    private func swapUsed() -> UInt64 {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? swap.xsu_used : 0
    }

    private func post(_ warning: LoadWarning) {
        let content = UNMutableNotificationContent()
        content.title = warning.title
        content.body = warning.body
        content.categoryIdentifier = category
        content.userInfo = ["app": warning.name, "appPath": warning.key.hasPrefix("/") ? warning.key : "", "targets": warning.pids.compactMap { pid in bsdInfo(pid).map { [Int(pid), startTime($0)] } }]
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(UNNotificationRequest(identifier: warning.key, content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let content = response.notification.request.content
        if content.categoryIdentifier == category, response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let name = content.userInfo["app"] as? String {
            let path = content.userInfo["appPath"] as? String
            DispatchQueue.main.async { [showApp] in showApp(path?.isEmpty == false ? path : nil, name) }
        }
        if content.categoryIdentifier == category, response.actionIdentifier == forceQuit,
           let targets = content.userInfo["targets"] as? [[Int]] {
            for target in targets where target.count == 2 {
                let pid = pid_t(target[0])
                // A pid can be reused after the notification; only the process that started at the same moment is the one we named.
                guard let info = bsdInfo(pid), info.pbi_uid == getuid(), startTime(info) == target[1] else { continue }
                kill(pid, SIGKILL)
            }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.categoryIdentifier == category ? [.banner, .sound] : [])
    }
}

private struct Owner {
    let key: String
    let name: String
    let isRookPage: Bool
}

private func bsdInfo(_ pid: pid_t) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
}

private func startTime(_ info: proc_bsdinfo) -> Int {
    Int(info.pbi_start_tvsec) * 1_000_000 + Int(info.pbi_start_tvusec)
}
