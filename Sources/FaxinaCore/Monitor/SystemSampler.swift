import Darwin

/// How the memory of the whole Mac is used, counted as Activity Monitor does.
public struct MemoryUse: Sendable, Equatable {
    public enum Pressure: Sendable, Equatable { case normal, high, critical }

    public var total: Int64
    public var apps: Int64
    /// What macOS keeps for itself and cannot move out of memory.
    public var wired: Int64
    public var compressed: Int64
    /// `nil` when the system does not say.
    public var pressure: Pressure?

    public init(total: Int64, apps: Int64, wired: Int64, compressed: Int64, pressure: Pressure?) {
        self.total = total
        self.apps = apps
        self.wired = wired
        self.compressed = compressed
        self.pressure = pressure
    }

    public var used: Int64 { min(apps + wired + compressed, total) }
}

/// Counters since the Mac started. Only the difference between two of them means something.
public struct CPUTicks: Sendable, Equatable {
    var user: UInt32
    var system: UInt32
    var idle: UInt32
    var nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    /// From 0 to 1, for all the cores together. `nil` when no time has passed.
    public func use(since earlier: CPUTicks) -> Double? {
        // The counters have 32 bits and start over within weeks: the subtraction does too.
        let busy =
            UInt64(user &- earlier.user) + UInt64(system &- earlier.system) + UInt64(nice &- earlier.nice)
        let all = busy + UInt64(idle &- earlier.idle)
        return all > 0 ? Double(busy) / Double(all) : nil
    }
}

/// Memory and processor of the whole Mac. Only reads.
public enum SystemSampler {
    /// Each call to `mach_host_self` takes a reference that nobody gives back.
    private static let host = mach_host_self()

    public static func memory() -> MemoryUse? {
        var counts = vm_statistics64()
        var length = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &counts) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(length)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &length)
            }
        }
        guard status == KERN_SUCCESS, let total: UInt64 = value(of: "hw.memsize"),
            let page: Int64 = value(of: "hw.pagesize")
        else { return nil }
        let level: Int32? = value(of: "kern.memorystatus_vm_pressure_level")
        return MemoryUse(
            total: Int64(total),
            apps: max(Int64(counts.internal_page_count) - Int64(counts.purgeable_count), 0) * page,
            wired: Int64(counts.wire_count) * page,
            compressed: Int64(counts.compressor_page_count) * page,
            pressure: level.flatMap(pressure))
    }

    /// The numbers of `DISPATCH_MEMORYPRESSURE_*`.
    static func pressure(_ level: Int32) -> MemoryUse.Pressure? {
        switch level {
        case 1: .normal
        case 2: .high
        case 4: .critical
        default: nil
        }
    }

    public static func cpu() -> CPUTicks? {
        var load = host_cpu_load_info()
        var length = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(length)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &length)
            }
        }
        guard status == KERN_SUCCESS else { return nil }
        // In the order of CPU_STATE_USER, SYSTEM, IDLE and NICE.
        let ticks = load.cpu_ticks
        return CPUTicks(user: ticks.0, system: ticks.1, idle: ticks.2, nice: ticks.3)
    }

    private static func value<T: FixedWidthInteger>(of name: String) -> T? {
        var value = T.zero
        var size = MemoryLayout<T>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<T>.size else { return nil }
        return value
    }
}
