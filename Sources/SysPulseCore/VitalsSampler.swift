import Darwin
import Foundation
import IOKit

/// Stateful native sampler for CPU, Mach memory pressure, APFS disk space/I-O, network throughput, and thermal/power.
public actor VitalsSampler {
    private struct CPUTicks {
        let user: UInt64
        let system: UInt64
        let idle: UInt64
        let nice: UInt64
    }

    private struct NetTotals {
        let rxBytes: UInt64
        let txBytes: UInt64
        let timestamp: Date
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
    private var previousNet: NetTotals?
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
        let disk = sampleDiskUsage(now: now)
        let uptime = ProcessInfo.processInfo.systemUptime

        let loads: (Double, Double, Double)
        let swap: (used: UInt64, total: UInt64)
        let diskIO: (readPerSec: Double, writePerSec: Double)
        let net: (rxPerSec: Double, txPerSec: Double)

        if lightweightClosedMode {
            closedTickCounter &+= 1
            loads = (0, 0, 0)
            // Check swap & disk I/O only every 3rd closed tick (~12s) for anomaly alerts; skip getifaddrs unless menu bar net is active.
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
                previousNet = nil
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
        let totals = Self.readNetworkByteTotals()
        defer {
            previousNet = NetTotals(rxBytes: totals.rx, txBytes: totals.tx, timestamp: now)
        }

        guard let prev = previousNet else {
            return (0, 0)
        }

        let dt = now.timeIntervalSince(prev.timestamp)
        guard dt > 0.05 else { return (0, 0) }

        let dRx = totals.rx >= prev.rxBytes ? totals.rx - prev.rxBytes : 0
        let dTx = totals.tx >= prev.txBytes ? totals.tx - prev.txBytes : 0
        return (Double(dRx) / dt, Double(dTx) / dt)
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
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var info = host_cpu_load_info_data_t()
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(Self.hostPort, HOST_CPU_LOAD_INFO, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    private static func readTotalMemoryBytes() -> UInt64 {
        var memSize: UInt64 = 0
        var size = MemoryLayout<UInt64>.stride
        if sysctlbyname("hw.memsize", &memSize, &size, nil, 0) == 0 {
            return memSize
        }
        return ProcessInfo.processInfo.physicalMemory
    }

    private static func readMemoryStats(
        totalBytes: UInt64
    ) -> (usedBytes: UInt64, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64, cachedBytes: UInt64) {
        let pageBytes = cachedPageBytes

        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var vm = vm_statistics64_data_t()
        let kr = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(Self.hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else {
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
        var size = MemoryLayout<xsw_usage>.stride
        if sysctlbyname("vm.swapusage", &xsw, &size, nil, 0) == 0 {
            return (xsw.xsu_used, xsw.xsu_total)
        }
        return (0, 0)
    }

    private static func readMemoryPressure() -> MemoryPressureLevel {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.stride
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            return MemoryPressureLevel(rawKernelValue: level)
        }
        return .unknown
    }

    private static func readLoadAverages() -> (Double, Double, Double) {
        var loads = [Double](repeating: 0, count: 3)
        let res = getloadavg(&loads, 3)
        if res == 3 {
            return (loads[0], loads[1], loads[2])
        }
        return (0, 0, 0)
    }

    private func sampleDiskUsage(now: Date) -> (total: UInt64, free: UInt64, importantFree: UInt64, mountPath: String) {
        if let cached = cachedDiskUsage, now.timeIntervalSince(cached.timestamp) < 60.0 {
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

    private static func readNetworkByteTotals() -> (rx: UInt64, tx: UInt64) {
        var ifaddrsPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrsPtr) == 0, let firstAddr = ifaddrsPtr else {
            return (0, 0)
        }
        defer { freeifaddrs(ifaddrsPtr) }

        var rxTotal: UInt64 = 0
        var txTotal: UInt64 = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = cursor {
            let ifa = current.pointee
            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK),
               let rawData = ifa.ifa_data,
               let cName = ifa.ifa_name {
                let flags = Int32(ifa.ifa_flags)
                let isUp = (flags & IFF_UP) != 0
                let isRunning = (flags & IFF_RUNNING) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0
                // Zero-allocation C byte check for `en*` physical/Wi-Fi interfaces.
                let isEnPrefix = (cName[0] == 0x65 && cName[1] == 0x6E)

                if isUp && isRunning && !isLoopback && isEnPrefix {
                    let data = rawData.assumingMemoryBound(to: if_data.self).pointee
                    rxTotal &+= UInt64(data.ifi_ibytes)
                    txTotal &+= UInt64(data.ifi_obytes)
                }
            }
            cursor = ifa.ifa_next
        }

        return (rxTotal, txTotal)
    }

    private static func readUptime(now: Date) -> TimeInterval {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        if sysctlbyname("kern.boottime", &boottime, &size, nil, 0) == 0, boottime.tv_sec > 0 {
            let bootDate = Date(timeIntervalSince1970: Double(boottime.tv_sec) + Double(boottime.tv_usec) / 1_000_000.0)
            return max(0, now.timeIntervalSince(bootDate))
        }
        return ProcessInfo.processInfo.systemUptime
    }
}
