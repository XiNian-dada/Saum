import Darwin
import Foundation
import IOKit


struct NetworkInterfaceCounter: Sendable, Equatable {
    let identity: UInt32
    let rxBytes: UInt64
    let txBytes: UInt64
}

struct NetworkRateAccumulator: Sendable {
    private struct Baseline: Sendable {
        let rx: UInt64
        let tx: UInt64
        let at: Date
    }
    private var baselines: [UInt32: Baseline] = [:]

    mutating func sample(_ counters: [NetworkInterfaceCounter], at now: Date) -> (rxPerSec: Double, txPerSec: Double) {
        var rxRate = 0.0, txRate = 0.0
        var next: [UInt32: Baseline] = [:]
        next.reserveCapacity(counters.count)
        for item in counters {
            if let previous = baselines[item.identity] {
                let dt = now.timeIntervalSince(previous.at)
                if dt > 0.05, item.rxBytes >= previous.rx, item.txBytes >= previous.tx {
                    rxRate += Double(item.rxBytes - previous.rx) / dt
                    txRate += Double(item.txBytes - previous.tx) / dt
                }
            }
            next[item.identity] = Baseline(rx: item.rxBytes, tx: item.txBytes, at: now)
        }
        baselines = next
        return (rxRate, txRate)
    }
}

/// Stateful native sampler for CPU, Mach memory pressure, APFS disk space/I-O, network throughput, and thermal/power.
/// Invariant: VM counts use the host page size. Used bytes sum app, wired, and compressed pages, while cache is external plus purgeable.
/// Troubleshooting: failed kernel reads return empty or unknown samples without changing previous-rate baselines.
public actor VitalsSampler {
    private struct CPUTicks {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
    }


    private struct DiskIOTotals {
        let readBytes: UInt64
        let writeBytes: UInt64
        let timestamp: Date
    }

    private struct DiskUsageCache {
        let total: UInt64
        let free: UInt64
        let importantFree: UInt64
        let mountPath: String
        let timestamp: Date
    }

    private var previousCPU: CPUTicks?
    private var networkRates = NetworkRateAccumulator()
    private let networkStatsProvider: @Sendable () -> [NetworkInterfaceCounter]
    private var previousDiskIO: DiskIOTotals?
    private var cachedDiskUsage: DiskUsageCache?
    private var closedTickCounter: UInt64 = 0
    private var lastClosedSwap: (used: UInt64, total: UInt64) = (0, 0)
    private var lastClosedDiskIO: (readPerSec: Double, writePerSec: Double) = (0, 0)
    private let cachedTotalMemoryBytes: UInt64
    private let cachedLogicalCores: Int
    private static let hostPort: host_t = mach_host_self()
    private static let cachedPageBytes: UInt64 = {
        var pageSize: vm_size_t = 0
        host_page_size(hostPort, &pageSize)
        return UInt64(pageSize > 0 ? pageSize : 16384)
    }()
    private let smcClient = SMCClient()

    public init() {
        self.networkStatsProvider = Self.readNetworkInterfaceCounters
        self.cachedTotalMemoryBytes = Self.readTotalMemoryBytes()
        self.cachedLogicalCores = max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    init(networkStatsProvider: @escaping @Sendable () -> [NetworkInterfaceCounter]) {
        self.networkStatsProvider = networkStatsProvider
        self.cachedTotalMemoryBytes = Self.readTotalMemoryBytes()
        self.cachedLogicalCores = max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// Samples current system vitals using zero-fork Darwin/Mach/IOKit APIs.
    public func sample(
        preloadedThermalPower: SMCThermalPowerSnapshot? = nil,
        includeThermalPower: Bool = true,
        lightweightClosedMode: Bool = false,
        includeGPU: Bool = false,
        includeNetwork: Bool = false
    ) -> SystemVitals {
        let now = Date()

        let cpu = sampleCPU()
        let mem = Self.readMemoryStats(totalBytes: cachedTotalMemoryBytes)
        let pressure = Self.readMemoryPressure()
        let disk = sampleDiskUsage(now: now, lightweightClosedMode: lightweightClosedMode)
        let uptime = ProcessInfo.processInfo.systemUptime

        let loads: (Double, Double, Double)
        let swap: (used: UInt64, total: UInt64)
        let diskIO: (readPerSec: Double, writePerSec: Double)
        let net: (rxPerSec: Double, txPerSec: Double)

        if lightweightClosedMode {
            closedTickCounter &+= 1
            loads = (0, 0, 0)
            // Check swap and disk I/O every 3rd closed tick for anomaly alerts, and skip getifaddrs unless menu bar net is active.
            if closedTickCounter % 3 == 1 {
                swap = Self.readSwapUsage()
                lastClosedSwap = swap
                diskIO = sampleDiskIO(now: now)
                lastClosedDiskIO = diskIO
            } else {
                swap = lastClosedSwap
                diskIO = lastClosedDiskIO
            }
            if includeNetwork {
                net = sampleNetwork(now: now)
            } else {
                networkRates = NetworkRateAccumulator()
                net = (0, 0)
            }
        } else {
            loads = Self.readLoadAverages()
            swap = Self.readSwapUsage()
            diskIO = sampleDiskIO(now: now)
            net = sampleNetwork(now: now)
        }
        let thermalPower: SMCThermalPowerSnapshot
        if let preloadedThermalPower {
            thermalPower = preloadedThermalPower
        } else if includeThermalPower {
            thermalPower = smcClient.readThermalAndPower()
        } else {
            thermalPower = SMCThermalPowerSnapshot(socPeakTempC: nil, batteryTempC: nil, systemPowerW: nil, adapterPowerW: nil, batteryPowerW: nil)
        }

        return SystemVitals(
            timestamp: now,
            cpuTotalPercent: cpu.total,
            cpuUserPercent: cpu.user,
            cpuSystemPercent: cpu.system,
            load1: loads.0,
            load5: loads.1,
            load15: loads.2,
            logicalCores: cachedLogicalCores,
            memoryTotalBytes: cachedTotalMemoryBytes,
            memoryUsedBytes: mem.usedBytes,
            memoryAppBytes: mem.appBytes,
            memoryWiredBytes: mem.wiredBytes,
            memoryCompressedBytes: mem.compressedBytes,
            memoryCachedBytes: mem.cachedBytes,
            swapUsedBytes: swap.used,
            swapTotalBytes: swap.total,
            memoryPressure: pressure,
            diskTotalBytes: disk.total,
            diskFreeBytes: disk.free,
            diskImportantFreeBytes: disk.importantFree,
            diskMountPath: disk.mountPath,
            diskReadBytesPerSec: diskIO.readPerSec,
            diskWriteBytesPerSec: diskIO.writePerSec,
            netRxBytesPerSec: net.rxPerSec,
            netTxBytesPerSec: net.txPerSec,
            uptimeSeconds: uptime,
            socPeakTempC: thermalPower.socPeakTempC,
            systemPowerW: thermalPower.systemPowerW,
            gpuUtilizationPercent: includeGPU ? Self.readGPUUtilization() : nil
        )
    }

    /// Use the busiest reporting accelerator on multi-GPU Macs. Drivers without a
    /// utilization counter do not contribute a reading.
    private static func readGPUUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue,
                  (0...100).contains(percent) else { continue }
            busiest = max(busiest ?? percent, percent)
        }
        return busiest
    }

    private func sampleCPU() -> (total: Double, user: Double, system: Double) {
        guard let current = Self.readCPUTicks() else {
            return (0, 0, 0)
        }
        defer { previousCPU = current }

        guard let prev = previousCPU else {
            return (0, 0, 0)
        }

        let dUser = current.user >= prev.user ? current.user - prev.user : 0
        let dSystem = current.system >= prev.system ? current.system - prev.system : 0
        let dIdle = current.idle >= prev.idle ? current.idle - prev.idle : 0
        let dNice = current.nice >= prev.nice ? current.nice - prev.nice : 0

        let totalTicks = Double(dUser + dSystem + dIdle + dNice)
        guard totalTicks > 0 else { return (0, 0, 0) }

        let userPct = Double(dUser + dNice) / totalTicks * 100.0
        let sysPct = Double(dSystem) / totalTicks * 100.0
        let totalPct = min(100.0, max(0.0, userPct + sysPct))
        return (totalPct, userPct, sysPct)
    }

    private func sampleNetwork(now: Date) -> (rxPerSec: Double, txPerSec: Double) {
        networkRates.sample(networkStatsProvider(), at: now)
    }

    private func sampleDiskIO(now: Date) -> (readPerSec: Double, writePerSec: Double) {
        let totals = Self.readDiskIOByteTotals()
        defer {
            previousDiskIO = DiskIOTotals(readBytes: totals.read, writeBytes: totals.write, timestamp: now)
        }

        guard let prev = previousDiskIO else {
            return (0, 0)
        }

        let dt = now.timeIntervalSince(prev.timestamp)
        guard dt > 0.05 else { return (0, 0) }

        let dRead = totals.read >= prev.readBytes ? totals.read - prev.readBytes : 0
        let dWrite = totals.write >= prev.writeBytes ? totals.write - prev.writeBytes : 0
        return (Double(dRead) / dt, Double(dWrite) / dt)
    }

    private static func readDiskIOByteTotals() -> (read: UInt64, write: UInt64) {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == kIOReturnSuccess else {
            return (0, 0)
        }
        defer { IOObjectRelease(iter) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0

        var entry = IOIteratorNext(iter)
        while entry != 0 {
            if let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] {
                totalRead &+= (stats["Bytes (Read)"] as? UInt64) ?? 0
                totalWrite &+= (stats["Bytes (Write)"] as? UInt64) ?? 0
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iter)
        }
        return (totalRead, totalWrite)
    }

    private static func readCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        guard readHostStatistics(HOST_CPU_LOAD_INFO, into: &info) == KERN_SUCCESS else { return nil }
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    private static func readTotalMemoryBytes() -> UInt64 {
        var memSize: UInt64 = 0
        if readSysctl("hw.memsize", into: &memSize) {
            return memSize
        }
        return ProcessInfo.processInfo.physicalMemory
    }

    private static func readMemoryStats(
        totalBytes: UInt64
    ) -> (usedBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64, cachedBytes: UInt64) {
        let pageBytes = cachedPageBytes

        var vm = vm_statistics64_data_t()
        guard readHostStatistics(HOST_VM_INFO64, into: &vm) == KERN_SUCCESS else {
            return (0, 0, 0, 0, 0)
        }

        let internalPages = UInt64(vm.internal_page_count)
        let purgeablePages = UInt64(vm.purgeable_count)
        let appPages = internalPages > purgeablePages ? (internalPages - purgeablePages) : 0

        let appBytes = appPages * pageBytes
        let wiredBytes = UInt64(vm.wire_count) * pageBytes
        let compressedBytes = UInt64(vm.compressor_page_count) * pageBytes
        let rawUsed = appBytes + wiredBytes + compressedBytes
        let usedBytes = totalBytes > 0 ? min(rawUsed, totalBytes) : rawUsed
        let cachedBytes = (UInt64(vm.external_page_count) + purgeablePages) * pageBytes

        return (usedBytes, appBytes, wiredBytes, compressedBytes, cachedBytes)
    }

    private static func readSwapUsage() -> (used: UInt64, total: UInt64) {
        var xsw = xsw_usage()
        if readSysctl("vm.swapusage", into: &xsw) {
            return (xsw.xsu_used, xsw.xsu_total)
        }
        return (0, 0)
    }

    /// Side-effect-free live snapshot of Mach memory counters and `vm.swapusage` for before/after reclaim diffs.
    public static func sampleMemorySnapshot() -> MemoryReclaimSnapshot {
        let totalBytes = readTotalMemoryBytes()
        let mem = readMemoryStats(totalBytes: totalBytes)
        let swap = readSwapUsage()
        return MemoryReclaimSnapshot(
            usedBytes: mem.usedBytes,
            cachedBytes: mem.cachedBytes,
            compressedBytes: mem.compressedBytes,
            swapUsedBytes: swap.used,
            capturedAt: Date()
        )
    }

    private static func readMemoryPressure() -> MemoryPressureLevel {
        var level: Int32 = 0
        if readSysctl("kern.memorystatus_vm_pressure_level", into: &level) {
            return MemoryPressureLevel(rawKernelValue: level)
        }
        return .unknown
    }

    private static func readSysctl<Value>(_ name: String, into value: inout Value) -> Bool {
        var size = MemoryLayout<Value>.stride
        return withUnsafeMutableBytes(of: &value) { buffer in
            sysctlbyname(name, buffer.baseAddress, &size, nil, 0) == 0
        }
    }

    private static func readHostStatistics<Value>(_ flavor: Int32, into value: inout Value) -> kern_return_t {
        var count = mach_msg_type_number_t(
            MemoryLayout<Value>.stride / MemoryLayout<integer_t>.stride
        )
        return withUnsafeMutablePointer(to: &value) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
                host_statistics64(Self.hostPort, host_flavor_t(flavor), words, &count)
            }
        }
    }

    private static func readLoadAverages() -> (Double, Double, Double) {
        var loads = [Double](repeating: 0, count: 3)
        let res = getloadavg(&loads, 3)
        if res == 3 {
            return (loads[0], loads[1], loads[2])
        }
        return (0, 0, 0)
    }

    private func sampleDiskUsage(now: Date, lightweightClosedMode: Bool) -> (total: UInt64, free: UInt64, importantFree: UInt64, mountPath: String) {
        let cacheTTL = lightweightClosedMode ? 300.0 : 60.0
        if let cached = cachedDiskUsage, now.timeIntervalSince(cached.timestamp) < cacheTTL {
            return (cached.total, cached.free, cached.importantFree, cached.mountPath)
        }
        let fresh = Self.readDiskUsage()
        cachedDiskUsage = DiskUsageCache(
            total: fresh.total,
            free: fresh.free,
            importantFree: fresh.importantFree,
            mountPath: fresh.mountPath,
            timestamp: now
        )
        return fresh
    }

    private static func readDiskUsage() -> (total: UInt64, free: UInt64, importantFree: UInt64, mountPath: String) {
        let preferredPath = "/System/Volumes/Data"
        var st = statfs()
        let path: String
        if statfs(preferredPath, &st) == 0 {
            path = preferredPath
        } else if statfs("/", &st) == 0 {
            path = "/"
        } else {
            return (0, 0, 0, "/")
        }

        let blockSize = UInt64(st.f_bsize)
        let total = UInt64(st.f_blocks) * blockSize
        let free = UInt64(st.f_bavail) * blockSize

        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let importantFree = UInt64(max(0, values?.volumeAvailableCapacityForImportantUsage ?? Int64(free)))

        return (total, free, importantFree, path)
    }

    static func readNetworkInterfaceCounters() -> [NetworkInterfaceCounter] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, u_int(mib.count), &bytes, &size, nil, 0) == 0 else { return [] }
        var result: [NetworkInterfaceCounter] = []
        let minPrefixSize = 4
        let ifHeader2Size = MemoryLayout<if_msghdr2>.size
        var offset = 0
        while offset + minPrefixSize <= size {
            let (messageLength, messageType) = bytes.withUnsafeBytes { raw -> (Int, UInt8) in
                let msglen = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                let msgtype = raw.loadUnaligned(fromByteOffset: offset + 3, as: UInt8.self)
                return (msglen, msgtype)
            }
            guard messageLength >= minPrefixSize, offset + messageLength <= size else { break }
            if messageType == UInt8(truncatingIfNeeded: RTM_IFINFO2), messageLength >= ifHeader2Size {
                let header = bytes.withUnsafeBytes { raw in
                    raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                }
                if (header.ifm_flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                   (header.ifm_flags & IFF_LOOPBACK) == 0 {
                    var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
                    let hasName = name.withUnsafeMutableBufferPointer { buffer in
                        if_indextoname(UInt32(header.ifm_index), buffer.baseAddress) != nil
                    }
                    let asciiE = CChar(UInt8(ascii: "e"))
                    let asciiN = CChar(UInt8(ascii: "n"))
                    if hasName, name[0] == asciiE, name[1] == asciiN {
                        result.append(
                            NetworkInterfaceCounter(
                                identity: UInt32(header.ifm_index),
                                rxBytes: header.ifm_data.ifi_ibytes,
                                txBytes: header.ifm_data.ifi_obytes
                            )
                        )
                    }
                }
            }
            offset += messageLength
        }
        return result
    }
}
