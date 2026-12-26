import Darwin

/// What one process used until the moment it was read.
public struct ProcessUse: Sendable, Equatable {
    public var pid: Int32
    /// With `pid`, tells this process from a later one with the same number.
    public var startedAt: UInt64
    public var path: String
    public var memory: Int64
    /// In the units of `mach_absolute_time`, as `startedAt`.
    public var cpuTime: UInt64
    /// In nanojoules. Zero where the Mac does not measure it.
    public var energy: UInt64

    public init(pid: Int32, startedAt: UInt64, path: String, memory: Int64, cpuTime: UInt64, energy: UInt64) {
        self.pid = pid
        self.startedAt = startedAt
        self.path = path
        self.memory = memory
        self.cpuTime = cpuTime
        self.energy = energy
    }
}

public struct ProcessReading: Sendable, Equatable {
    /// In the units of `mach_absolute_time`.
    public var time: UInt64
    public var processes: [ProcessUse]
    /// How many readings came before it, one after the other.
    public var number: Int

    public init(time: UInt64, processes: [ProcessUse], number: Int = 0) {
        self.time = time
        self.processes = processes
        self.number = number
    }
}

/// An app with its helpers, or the processes of a program that is not part of an app.
public struct AppUse: Sendable, Equatable, Identifiable {
    /// The path of the app, or the name of the program.
    public var id: String
    public var name: String
    public var appPath: String?
    public var memory: Int64
    /// 1 is one whole core. `nil` until there are two readings.
    public var cpu: Double?
    /// Part of what all the processes read spent, from 0 to 1. `nil` when it is not known.
    public var energy: Double?
}

/// Who uses memory, processor and energy. macOS only answers about the processes of the
/// person using Faxina: those of the system and of other people are not here.
public enum ProcessSampler {
    /// The path of a process is half of the work, and is taken from the `earlier` reading. Not of
    /// one that was starting then: it could still have been about to become another program.
    /// An older one may also do it, so each path is asked again every `renewal` readings.
    public static func read(after earlier: ProcessReading? = nil) -> ProcessReading {
        let time = mach_absolute_time()
        let known = earlier.map(settled) ?? [:]
        let number = (earlier?.number ?? -1) + 1
        let processes = pids().compactMap { pid in
            use(pid, known: Int(pid) % renewal == number % renewal ? nil : known[pid])
        }
        return ProcessReading(time: time, processes: processes, number: number)
    }

    /// A few at a time, so that no reading costs more than the others.
    static let renewal = 16

    /// Those that had been running for some seconds.
    static func settled(in reading: ProcessReading) -> [Int32: ProcessUse] {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        let limit = 10_000_000_000 * UInt64(max(base.denom, 1)) / UInt64(max(base.numer, 1))
        return Dictionary(
            reading.processes.filter { reading.time > $0.startedAt && reading.time - $0.startedAt > limit }
                .map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// `nil` when the process ended or is not the person's.
    public static func startTime(of pid: Int32) -> UInt64? { usage(pid)?.ri_proc_start_abstime }

    /// Adds the processes of each app. `openApps` are the paths of the apps with windows, by
    /// process: one that lives inside another, as the Simulator inside Xcode, counts on its
    /// own when open, and one that was updated while open keeps the path it was opened from.
    public static func apps(in reading: ProcessReading, since earlier: ProcessReading?, openApps: [Int32: String])
        -> [AppUse]
    {
        let openPaths = Set(openApps.values)
        let before = Dictionary(
            (earlier?.processes ?? []).map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let elapsed = earlier.map { reading.time > $0.time ? reading.time - $0.time : 0 } ?? 0
        var found: [String: AppUse] = [:]
        var spent: [String: UInt64] = [:]
        // Dozens of processes of an app run the same program.
        var owners: [String: Owner] = [:]
        for process in reading.processes {
            let isOpen = openApps[process.pid] != nil
            let owner =
                (isOpen ? nil : owners[process.path])
                ?? owner(of: process.pid, path: process.path, openApps: openApps, openPaths: openPaths)
            if !isOpen { owners[process.path] = owner }
            let id = owner.id
            var app =
                found[id]
                ?? AppUse(
                    id: id, name: owner.name, appPath: owner.appPath, memory: 0, cpu: elapsed > 0 ? 0 : nil)
            app.memory += process.memory
            if elapsed > 0, let earlier {
                let work = work(of: process, since: before[process.pid], at: earlier.time)
                app.cpu = (app.cpu ?? 0) + Double(work.cpuTime) / Double(elapsed)
                spent[id, default: 0] += work.energy
            }
            found[id] = app
        }
        let all = spent.values.reduce(0, +)
        return found.values.map { app in
            var app = app
            if all > 0 { app.energy = Double(spent[app.id] ?? 0) / Double(all) }
            return app
        }
    }

    /// What it did between the two readings.
    private static func work(of process: ProcessUse, since earlier: ProcessUse?, at time: UInt64)
        -> (cpuTime: UInt64, energy: UInt64)
    {
        if let earlier, earlier.startedAt == process.startedAt {
            return (
                process.cpuTime > earlier.cpuTime ? process.cpuTime - earlier.cpuTime : 0,
                process.energy > earlier.energy ? process.energy - earlier.energy : 0
            )
        }
        // One that began in between did everything in between. Of any other, it is not known.
        return process.startedAt >= time ? (process.cpuTime, process.energy) : (0, 0)
    }

    /// The app a process belongs to, or its program when it is not part of one.
    public struct Owner: Sendable, Equatable {
        public var id: String
        public var name: String
        public var appPath: String?
    }

    public static func owner(of pid: Int32, path: String, openApps: [Int32: String]) -> Owner {
        owner(of: pid, path: path, openApps: openApps, openPaths: Set(openApps.values))
    }

    private static func owner(of pid: Int32, path: String, openApps: [Int32: String], openPaths: Set<String>) -> Owner {
        let appPath = openApps[pid] ?? app(of: path, openApps: openPaths)
        let name = (appPath ?? path).split(separator: "/").last.map(String.init) ?? path
        return Owner(
            id: appPath ?? name, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, appPath: appPath)
    }

    /// The outermost app the program is in, or the open one closest to it.
    static func app(of path: String, openApps: Set<String>) -> String? {
        var outermost: String?
        var open: String?
        var folder = ""
        for component in path.split(separator: "/").dropLast() {
            folder += "/" + component
            guard component.hasSuffix(".app"), component.count > 4 else { continue }
            if outermost == nil { outermost = folder }
            if openApps.contains(folder) { open = folder }
        }
        return open ?? outermost
    }

    private static func pids() -> [Int32] {
        // More room than needed: processes may begin before the second call.
        let expected = proc_listallpids(nil, 0)
        guard expected > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(expected) + 128)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return pids.prefix(Int(max(count, 0))).filter { $0 > 0 }
    }

    private static func usage(_ pid: Int32) -> rusage_info_v6? {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return status == 0 ? usage : nil
    }

    private static func use(_ pid: Int32, known: ProcessUse?) -> ProcessUse? {
        guard let usage = usage(pid) else { return nil }
        let same = known.flatMap { $0.startedAt == usage.ri_proc_start_abstime ? $0.path : nil }
        guard let path = same ?? path(of: pid) else { return nil }
        return ProcessUse(
            pid: pid, startedAt: usage.ri_proc_start_abstime, path: path,
            memory: Int64(clamping: usage.ri_phys_footprint),
            cpuTime: usage.ri_user_time &+ usage.ri_system_time, energy: usage.ri_energy_nj)
    }

    /// Where its program is, or only a short name when the file is gone.
    public static func path(of pid: Int32) -> String? {
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        var length = proc_pidpath(pid, &path, UInt32(path.count))
        // The file is gone, as after an update: the process goes on, and has a short name.
        if length <= 0 { length = proc_name(pid, &path, UInt32(path.count)) }
        return length > 0 ? String(decoding: path.prefix(Int(length)), as: UTF8.self) : nil
    }
}
