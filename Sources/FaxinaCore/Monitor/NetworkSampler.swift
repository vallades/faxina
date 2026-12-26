import Darwin
import Foundation

/// What went through the network interfaces since the Mac started.
public struct NetworkTotal: Sendable, Equatable {
    public struct Count: Sendable, Equatable {
        public var received: UInt64
        public var sent: UInt64
        public var packets: UInt64

        public init(received: UInt64, sent: UInt64, packets: UInt64) {
            self.received = received
            self.sent = sent
            self.packets = packets
        }
    }

    public var interfaces: [String: Count]

    public init(interfaces: [String: Count]) { self.interfaces = interfaces }

    public var all: Count { Self.sum(interfaces.values) }

    /// An interface that appeared, or that began to count again, says nothing yet. `nil` when
    /// all of them are like that.
    public func change(since earlier: NetworkTotal) -> Count? {
        let changes: [Count] = interfaces.compactMap { name, now in
            guard let before = earlier.interfaces[name], now.received >= before.received,
                now.sent >= before.sent, now.packets >= before.packets
            else { return nil }
            return Count(
                received: now.received - before.received, sent: now.sent - before.sent,
                packets: now.packets - before.packets)
        }
        return changes.isEmpty ? nil : Self.sum(changes)
    }

    private static func sum(_ counts: some Sequence<Count>) -> Count {
        counts.reduce(Count(received: 0, sent: 0, packets: 0)) {
            Count(
                received: $0.received &+ $1.received, sent: $0.sent &+ $1.sent, packets: $0.packets &+ $1.packets)
        }
    }
}

/// What one process received and sent during a reading.
public struct NetworkFlow: Sendable, Equatable {
    public var pid: Int32
    /// Cut short by macOS.
    public var name: String
    public var received: UInt64
    public var sent: UInt64

    public init(pid: Int32, name: String, received: UInt64, sent: UInt64) {
        self.pid = pid
        self.name = name
        self.received = received
        self.sent = sent
    }
}

/// Only counts bytes. With whom each app talks is neither asked nor shown.
public enum NetworkSampler {
    /// Wi-Fi, Ethernet and the like. What a VPN or a virtual machine sends goes out through
    /// one of these, and would count twice.
    ///
    /// One question for each. The list of all of them that macOS also gives (`NET_RT_IFLIST2`)
    /// goes back to zero every 4 GB for programs not signed by Apple.
    public static func total() -> NetworkTotal? {
        guard let list = if_nameindex() else { return nil }
        defer { if_freenameindex(list) }
        var found: [String: NetworkTotal.Count] = [:]
        var entry = list
        while entry.pointee.if_index != 0, let name = entry.pointee.if_name {
            let name = String(cString: name)
            if name.hasPrefix("en"), let count = count(ofInterface: entry.pointee.if_index) { found[name] = count }
            entry += 1
        }
        return found.isEmpty ? nil : NetworkTotal(interfaces: found)
    }

    static func count(ofInterface index: UInt32) -> NetworkTotal.Count? {
        var request: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
        var answer = ifmibdata()
        var length = MemoryLayout<ifmibdata>.size
        guard sysctl(&request, u_int(request.count), &answer, &length, nil, 0) == 0,
            length == MemoryLayout<ifmibdata>.size
        else { return nil }
        let data = answer.ifmd_data
        return NetworkTotal.Count(
            received: data.ifi_ibytes, sent: data.ifi_obytes, packets: data.ifi_ipackets &+ data.ifi_opackets)
    }

    /// Takes `seconds` to answer. `nil` when macOS does not say.
    ///
    /// There is no public way to ask macOS this, so it comes from `nettop`. `-n` matters: without
    /// it, the name of every server would be looked up on the network. It also listens for keys:
    /// with an empty input, it would use a good part of a core until it ended.
    public static func flows(during seconds: Int) -> [NetworkFlow]? {
        let output = try? ProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/nettop"),
            arguments: [
                "-n", "-P", "-x", "-d", "-t", "external", "-L", "2", "-s", String(seconds), "-J", "bytes_in,bytes_out",
            ],
            environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], keepsInputOpen: true, timeout: TimeInterval(seconds) + 15)
        guard let output, output.status == 0 else { return nil }
        return flows(in: output.stdout)
    }

    /// The first sample has everything since each connection began; the second, only what came after.
    static func flows(in report: Data) -> [NetworkFlow]? {
        let header = ",bytes_in,bytes_out,"
        let lines = String(decoding: report, as: UTF8.self).split(separator: "\n")
        let starts = lines.indices.filter { lines[$0] == header }
        guard starts.count == 2 else { return nil }
        var flows: [NetworkFlow] = []
        for line in lines[(starts[1] + 1)...] {
            // "name.pid,received,sent,", and the name may have dots and commas.
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 4, fields.last == "", let sent = UInt64(fields[fields.count - 2]),
                let received = UInt64(fields[fields.count - 3])
            else { return nil }
            let owner = fields[..<(fields.count - 3)].joined(separator: ",")
            guard let dot = owner.lastIndex(of: "."), let pid = Int32(owner[owner.index(after: dot)...]) else {
                return nil
            }
            flows.append(NetworkFlow(pid: pid, name: String(owner[..<dot]), received: received, sent: sent))
        }
        return flows
    }
}
