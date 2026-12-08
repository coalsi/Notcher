//
//  DockStats.swift
//  Notcher
//
//  CPU, memory, connection and network-speed readings for the dock's info
//  block, taken every two seconds while one of those columns is on and the
//  dock is on screen. Each reading is a handful of cheap system calls, so they
//  run on the main thread.
//

import CoreLocation
import CoreWLAN
import Darwin
import Foundation
import SystemConfiguration

/// How the Mac is connected right now: whichever interface macOS routes
/// through.
enum Connection: Equatable, Sendable {
    /// `name` is nil until location access is granted — macOS hides Wi-Fi
    /// network names from apps without it. `signal` is 0...1.
    case wifi(name: String?, signal: Double)
    /// `speed` like "10 Gb/s", when the link reports one.
    case ethernet(speed: String?)
    case offline
}

@MainActor
final class DockStats: ObservableObject {
    @Published private(set) var connection: Connection = .offline
    /// 0...1, all cores together.
    @Published private(set) var cpu: Double = 0
    /// 0...1 of installed memory, by Activity Monitor's "Memory Used".
    @Published private(set) var memory: Double = 0
    /// Bytes per second over Ethernet and Wi-Fi.
    @Published private(set) var downloadRate: Double = 0
    @Published private(set) var uploadRate: Double = 0

    private static let interval: TimeInterval = 2

    private var timer: Timer?
    private var lastCPU: (busy: UInt64, total: UInt64)?
    private var lastNetwork: (received: UInt64, sent: UInt64, at: Date)?

    func start() {
        guard timer == nil else { return }
        // CPU and network speed are differences between two readings. One is
        // taken now and the next soon after, so the dock comes back with live
        // numbers rather than ones from before it went away.
        sample()
        let timer = Timer(fire: Date().addingTimeInterval(0.5), interval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastCPU = nil
        lastNetwork = nil
    }

    private func sample() {
        if let ticks = Self.cpuTicks() {
            if let last = lastCPU, ticks.total > last.total, ticks.busy >= last.busy {
                set(\.cpu, Self.percentStep(Double(ticks.busy - last.busy) / Double(ticks.total - last.total)))
            }
            lastCPU = ticks
        }

        let reading = SystemProbe.memory()
        set(\.memory, reading.total > 0 ? Self.percentStep(reading.used / reading.total) : 0)

        let current = readConnection()
        if connection != current { connection = current }

        if let bytes = Self.networkBytes() {
            let now = Date()
            // Counters are 32-bit per interface and can wrap; skip that sample.
            if let last = lastNetwork, bytes.received >= last.received, bytes.sent >= last.sent {
                let seconds = max(now.timeIntervalSince(last.at), 0.5)
                set(\.downloadRate, Self.kilobyteStep(Double(bytes.received - last.received) / seconds))
                set(\.uploadRate, Self.kilobyteStep(Double(bytes.sent - last.sent) / seconds))
            }
            lastNetwork = (bytes.received, bytes.sent, now)
        }
    }

    // Readings are rounded to what the dock can show — whole percents, whole
    // kilobytes — and published only when that changes, so nothing redraws for
    // a difference nobody could see.

    private func set(_ keyPath: ReferenceWritableKeyPath<DockStats, Double>, _ value: Double) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    private static func percentStep(_ fraction: Double) -> Double {
        (min(max(fraction, 0), 1) * 100).rounded() / 100
    }

    private static func kilobyteStep(_ bytesPerSecond: Double) -> Double {
        (bytesPerSecond / 1000).rounded() * 1000
    }

    // MARK: Connection

    private static let networkStore = SCDynamicStoreCreate(nil, "Notcher" as CFString, nil, nil)
    private let locationManager = CLLocationManager()
    private var askedForLocation = false
    /// Link speeds by interface, looked up once each.
    private var linkSpeeds: [String: String?] = [:]

    private func readConnection() -> Connection {
        guard let primary = Self.primaryInterface() else { return .offline }

        if let wifi = CWWiFiClient.shared().interface(), wifi.interfaceName == primary {
            let name = wifi.ssid()
            if name == nil { askForWiFiNameAccess() }
            // About -90 dBm is unusable, -30 dBm is as good as it gets.
            let signal = min(max((Double(wifi.rssiValue()) + 90) / 60, 0), 1)
            return .wifi(name: name, signal: (signal * 20).rounded() / 20)
        }

        if linkSpeeds[primary] == nil {
            linkSpeeds[primary] = Self.linkSpeed(of: primary)
        }
        return .ethernet(speed: linkSpeeds[primary] ?? nil)
    }

    /// Once, and only when on Wi-Fi: macOS shows the network's name only to
    /// apps with location access.
    private func askForWiFiNameAccess() {
        guard !askedForLocation, locationManager.authorizationStatus == .notDetermined else { return }
        askedForLocation = true
        locationManager.requestWhenInUseAuthorization()
    }

    /// The interface macOS routes through, e.g. "en0".
    private static func primaryInterface() -> String? {
        guard let networkStore,
              let global = SCDynamicStoreCopyValue(networkStore, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return global["PrimaryInterface"] as? String
    }

    private static func linkSpeed(of bsdName: String) -> String? {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
              let interface = interfaces.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == bsdName })
        else { return nil }

        var current: Unmanaged<CFDictionary>?
        var active: Unmanaged<CFDictionary>?
        let found = SCNetworkInterfaceCopyMediaOptions(interface, &current, &active, nil, false)
        // Both come back retained whether or not they are wanted.
        current?.release()
        let options = active?.takeRetainedValue() as? [String: Any]
        guard found, let subtype = options?["MediaSubType"] as? String else { return nil }
        return linkSpeed(fromMediaSubtype: subtype)
    }

    /// "10 Gb/s", "2.5 Gb/s", "1 Gb/s", "100 Mb/s" from a link's media type,
    /// e.g. "10Gbase-T", "2500Base-T", "1000baseT", "100baseTX".
    static func linkSpeed(fromMediaSubtype subtype: String) -> String? {
        guard let match = subtype.firstMatch(of: #/^(\d+(?:\.\d+)?)(G?)base/#.ignoresCase()),
              let number = Double(match.1) else { return nil }
        let megabits = match.2.isEmpty ? number : number * 1000
        guard megabits >= 1000 else { return "\(Int(megabits)) Mb/s" }
        let gigabits = megabits / 1000
        return gigabits == gigabits.rounded() ? "\(Int(gigabits)) Gb/s" : String(format: "%.1f Gb/s", gigabits)
    }

    /// "0 KB/s", "340 KB/s", "1.2 MB/s", "12 MB/s": never more than three
    /// digits, so the column keeps its width.
    static func speedText(_ bytesPerSecond: Double) -> String {
        let kb = (bytesPerSecond / 1000).rounded()
        if kb < 1000 { return "\(Int(kb)) KB/s" }
        let mb = (kb / 100).rounded() / 10
        return mb < 10 ? String(format: "%.1f MB/s", mb) : "\(Int(mb.rounded())) MB/s"
    }

    // MARK: Readings

    private static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        return (busy, busy + idle)
    }

    /// Total bytes in and out of the Ethernet and Wi-Fi interfaces (en*).
    /// VPN tunnels are left out: their traffic already passes through en*.
    private static func networkBytes() -> (received: UInt64, sent: UInt64)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        var received: UInt64 = 0
        var sent: UInt64 = 0
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  let data = entry.ifa_data,
                  String(cString: entry.ifa_name).hasPrefix("en") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            received += UInt64(counters.ifi_ibytes)
            sent += UInt64(counters.ifi_obytes)
        }
        return (received, sent)
    }
}
