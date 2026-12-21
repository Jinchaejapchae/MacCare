import Foundation
import Darwin
import MacCareCore

final class SystemMetricsService: @unchecked Sendable {
    private let lock = NSLock()
    private var previousCPUTicks: CPUTickSample?
    private var previousSelfCPUTime: Double?
    private var previousSelfWallTime: Double?
    private let selfPID: Int32 = getpid()

    /// MacCare 자체의 전체 시스템 CPU 대비 사용률(%)을 실측한다.
    func readSelfCPUPercent() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        let userSec = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
        let sysSec = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
        let cpuNow = userSec + sysSec
        let wallNow = ProcessInfo.processInfo.systemUptime
        let cores = Double(max(1, ProcessInfo.processInfo.processorCount))

        lock.lock()
        defer {
            previousSelfCPUTime = cpuNow
            previousSelfWallTime = wallNow
            lock.unlock()
        }

        guard let prevCPU = previousSelfCPUTime,
              let prevWall = previousSelfWallTime,
              wallNow > prevWall,
              cpuNow >= prevCPU else {
            return 0
        }
        let pct = ((cpuNow - prevCPU) / (wallNow - prevWall)) / cores * 100.0
        return min(100, max(0, pct))
    }

    func readHardwareInfo() -> SystemHardwareInfo {
        let model = sysctlString("hw.model") ?? "Mac"
        let chip = sysctlString("machdep.cpu.brand_string") ?? architectureFallback()
        let totalMem = ProcessInfo.processInfo.physicalMemory
        let cores = ProcessInfo.processInfo.processorCount
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return SystemHardwareInfo(
            modelIdentifier: model,
            chipSummary: chip,
            totalMemoryBytes: totalMem,
            logicalCores: cores,
            osVersion: os
        )
    }

    func collectSnapshot() -> SystemSnapshot {
        let cpu = readCPU()
        let memory = readMemory()
        let disk = readDisk()
        let uptime = ProcessInfo.processInfo.systemUptime
        return SystemSnapshot(
            timestamp: Date(),
            cpu: cpu,
            memory: memory,
            disk: disk,
            uptimeSeconds: uptime
        )
    }

    func readProcesses(limit: Int = 150) -> [ProcessItem] {
        guard let result = ProcessRunner.run(
            executable: "/bin/ps",
            arguments: ["-axo", "pid=,ppid=,pcpu=,rss=,command="],
            timeoutSeconds: 3.0
        ), result.exitCode == 0 else {
            return []
        }
        return MetricsParsers.parsePSOutput(result.stdout, selfPID: selfPID, limit: limit)
    }

    private func readCPU() -> CPUSnapshot {
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }

        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var cpuLoad = host_cpu_load_info_data_t()
        let result = withUnsafeMutablePointer(to: &cpuLoad) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(hostPort, HOST_CPU_LOAD_INFO, intPointer, &count)
            }
        }

        let coreCount = max(1, ProcessInfo.processInfo.processorCount)
        let loadAvg = readLoadAverage()

        guard result == KERN_SUCCESS else {
            return CPUSnapshot(
                userPercent: 0,
                systemPercent: 0,
                idlePercent: 100,
                totalPercent: 0,
                coreCount: coreCount,
                loadAverage: loadAvg
            )
        }

        let current = CPUTickSample(
            user: UInt64(cpuLoad.cpu_ticks.0),
            system: UInt64(cpuLoad.cpu_ticks.1),
            idle: UInt64(cpuLoad.cpu_ticks.2),
            nice: UInt64(cpuLoad.cpu_ticks.3)
        )

        lock.lock()
        let previous = previousCPUTicks
        previousCPUTicks = current
        lock.unlock()

        return MetricsParsers.cpuSnapshot(
            previous: previous,
            current: current,
            coreCount: coreCount,
            loadAverage: loadAvg
        )
    }

    private func readMemory() -> MemorySnapshot {
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }

        var pageSize: vm_size_t = 0
        if host_page_size(hostPort, &pageSize) != KERN_SUCCESS || pageSize == 0 {
            pageSize = vm_size_t(4096)
        }

        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var vmStat = vm_statistics64_data_t()
        let result = withUnsafeMutablePointer(to: &vmStat) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(hostPort, HOST_VM_INFO64, intPointer, &count)
            }
        }

        let swap = readSwapUsage()
        let pressure = readMemoryPressure()

        guard result == KERN_SUCCESS else {
            return MemorySnapshot(
                totalBytes: totalBytes,
                appBytes: 0,
                wiredBytes: 0,
                compressedBytes: 0,
                cachedBytes: 0,
                freeBytes: 0,
                swapUsedBytes: swap.usedBytes,
                swapTotalBytes: swap.totalBytes,
                pressure: pressure
            )
        }

        let ps = UInt64(pageSize)
        let internalPages = UInt64(vmStat.internal_page_count)
        let purgeablePages = UInt64(vmStat.purgeable_count)
        let appPages = internalPages > purgeablePages ? internalPages - purgeablePages : 0
        let wiredPages = UInt64(vmStat.wire_count)
        let compressedPages = UInt64(vmStat.compressor_page_count)
        let cachedPages = UInt64(vmStat.external_page_count) &+ purgeablePages
        let freePages = UInt64(vmStat.free_count) &+ UInt64(vmStat.speculative_count)

        return MemorySnapshot(
            totalBytes: totalBytes,
            appBytes: appPages &* ps,
            wiredBytes: wiredPages &* ps,
            compressedBytes: compressedPages &* ps,
            cachedBytes: cachedPages &* ps,
            freeBytes: freePages &* ps,
            swapUsedBytes: swap.usedBytes,
            swapTotalBytes: swap.totalBytes,
            pressure: pressure
        )
    }

    private func readDisk() -> DiskSnapshot {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]
        guard let values = try? rootURL.resourceValues(forKeys: keys) else {
            return .empty
        }
        let total = UInt64(max(0, values.volumeTotalCapacity ?? 0))
        let strictAvailable = UInt64(max(0, values.volumeAvailableCapacity ?? 0))
        let importantAvailable = UInt64(max(0, values.volumeAvailableCapacityForImportantUsage ?? Int64(strictAvailable)))
        let purgeable = importantAvailable > strictAvailable ? importantAvailable - strictAvailable : 0

        return DiskSnapshot(
            mountPath: "/",
            totalBytes: total,
            availableBytes: strictAvailable,
            purgeableBytes: purgeable
        )
    }

    private func readLoadAverage() -> [Double] {
        var averages = [Double](repeating: 0, count: 3)
        let count = getloadavg(&averages, 3)
        if count == 3 {
            return averages
        }
        return [0, 0, 0]
    }

    private func readSwapUsage() -> (usedBytes: UInt64, totalBytes: UInt64) {
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let status = sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        guard status == 0 else { return (0, 0) }
        return (swap.xsu_used, swap.xsu_total)
    }

    private func readMemoryPressure() -> MemoryPressureLevel {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard status == 0 else { return .normal }
        return MetricsParsers.pressureLevel(fromKernelValue: level)
    }

    private func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        return String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func architectureFallback() -> String {
        #if arch(arm64)
        return "Apple Silicon (arm64)"
        #else
        return "Intel (x86_64)"
        #endif
    }
}
