#if os(Windows)
import Foundation
import WinSDK
import WinSDK.PSAPI
import WinSDK.ToolHelp
import WinSDK.WinReg
import MacCareCore
import MacCareWinCore

/// 맥 `SystemMetricsService`의 Windows 판. 외부 명령 없이 Win32 API로 직접 읽는다.
/// - CPU: GetSystemTimes / 프로세스: Toolhelp + GetProcessTimes / 메모리: GlobalMemoryStatusEx + GetPerformanceInfo
final class SystemMetricsService: @unchecked Sendable {
    private let lock = NSLock()
    private var previousCPUTicks: CPUTickSample?
    private var loadAverager = CPULoadAverager()
    private var lastLoadSample: UInt64 = 0
    private var previousProcessTimes: [UInt32: (cpu: UInt64, wall: UInt64)] = [:]
    private var lastCompressionBytes: UInt64 = 0
    private var previousSelfCPU: UInt64?
    private var previousSelfWall: UInt64?
    private let selfPID: UInt32 = GetCurrentProcessId()
    private let coreCount = max(1, ProcessInfo.processInfo.activeProcessorCount)

    // MARK: - Self CPU

    func readSelfCPUPercent() -> Double {
        guard let cpuNow = processCPUTicks(GetCurrentProcess()) else { return 0 }
        let wallNow = wallTicks()
        lock.lock()
        defer {
            previousSelfCPU = cpuNow
            previousSelfWall = wallNow
            lock.unlock()
        }
        guard let prevCPU = previousSelfCPU, let prevWall = previousSelfWall, wallNow > prevWall else {
            return 0
        }
        return WinMetricsMath.processCPUPercent(
            previousCPUTicks: prevCPU,
            currentCPUTicks: cpuNow,
            elapsedTicks: wallNow - prevWall,
            coreCount: coreCount
        )
    }

    // MARK: - Hardware

    func readHardwareInfo() -> SystemHardwareInfo {
        let bios = "HARDWARE\\DESCRIPTION\\System\\BIOS"
        let vendor = WinRegistry.readString(root: MC_HKEY_LOCAL_MACHINE, subKey: bios, value: "SystemManufacturer") ?? ""
        let product = WinRegistry.readString(root: MC_HKEY_LOCAL_MACHINE, subKey: bios, value: "SystemProductName") ?? "Windows PC"
        let model = vendor.isEmpty || product.lowercased().hasPrefix(vendor.lowercased())
            ? product
            : "\(vendor) \(product)"
        let chip = WinRegistry.readString(
            root: MC_HKEY_LOCAL_MACHINE,
            subKey: "HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0",
            value: "ProcessorNameString"
        ) ?? architectureFallback()

        let ntKey = "SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"
        var productName = WinRegistry.readString(root: MC_HKEY_LOCAL_MACHINE, subKey: ntKey, value: "ProductName") ?? "Windows"
        let build = WinRegistry.readString(root: MC_HKEY_LOCAL_MACHINE, subKey: ntKey, value: "CurrentBuild") ?? ""
        let display = WinRegistry.readString(root: MC_HKEY_LOCAL_MACHINE, subKey: ntKey, value: "DisplayVersion") ?? ""
        // Windows 11도 레지스트리 ProductName은 "Windows 10"으로 남아 있어 빌드 번호로 고친다.
        if let buildNumber = Int(build), buildNumber >= 22_000 {
            productName = productName.replacingOccurrences(of: "Windows 10", with: "Windows 11")
        }
        let osText = [productName, display, build.isEmpty ? "" : "빌드 \(build)"]
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        return SystemHardwareInfo(
            modelIdentifier: model,
            chipSummary: chip.trimmingCharacters(in: .whitespaces),
            totalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            logicalCores: coreCount,
            osVersion: osText
        )
    }

    // MARK: - Snapshot

    func collectSnapshot() -> SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(),
            cpu: readCPU(),
            memory: readMemory(),
            disk: readDisk(),
            uptimeSeconds: Double(GetTickCount64()) / 1_000.0
        )
    }

    private func readCPU() -> CPUSnapshot {
        var idle = FILETIME()
        var kernel = FILETIME()
        var user = FILETIME()
        guard GetSystemTimes(&idle, &kernel, &user) else {
            return CPUSnapshot(userPercent: 0, systemPercent: 0, idlePercent: 100, totalPercent: 0, coreCount: coreCount, loadAverage: [0, 0, 0])
        }
        let current = WinMetricsMath.cpuTickSample(
            idle: ticks(idle),
            kernel: ticks(kernel),
            user: ticks(user)
        )

        lock.lock()
        let previous = previousCPUTicks
        previousCPUTicks = current
        let averages = loadAverager.values
        lock.unlock()

        let base = MetricsParsers.cpuSnapshot(previous: previous, current: current, coreCount: coreCount, loadAverage: averages)
        guard previous != nil else { return base }

        let now = GetTickCount64()
        lock.lock()
        let elapsed = lastLoadSample == 0 ? 2.0 : Double(now - lastLoadSample) / 1_000.0
        lastLoadSample = now
        let updated = loadAverager.add(percent: base.totalPercent, elapsedSeconds: elapsed)
        lock.unlock()

        return CPUSnapshot(
            userPercent: base.userPercent,
            systemPercent: base.systemPercent,
            idlePercent: base.idlePercent,
            totalPercent: base.totalPercent,
            coreCount: coreCount,
            loadAverage: updated
        )
    }

    private func readMemory() -> MemorySnapshot {
        var status = MEMORYSTATUSEX()
        status.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        guard GlobalMemoryStatusEx(&status) else { return .empty }

        var perf = PERFORMANCE_INFORMATION()
        perf.cb = DWORD(MemoryLayout<PERFORMANCE_INFORMATION>.size)
        let hasPerf = K32GetPerformanceInfo(&perf, perf.cb)
        let page = UInt64(hasPerf ? perf.PageSize : 4_096)

        lock.lock()
        let compression = lastCompressionBytes
        lock.unlock()

        return WinMetricsMath.memorySnapshot(
            totalPhysical: UInt64(status.ullTotalPhys),
            availablePhysical: UInt64(status.ullAvailPhys),
            memoryLoadPercent: Double(status.dwMemoryLoad),
            commitTotal: hasPerf ? UInt64(perf.CommitTotal) * page : 0,
            commitLimit: hasPerf ? UInt64(perf.CommitLimit) * page : UInt64(status.ullTotalPageFile),
            systemCache: hasPerf ? UInt64(perf.SystemCache) * page : 0,
            kernelNonpaged: hasPerf ? UInt64(perf.KernelNonpaged) * page : 0,
            compressionWorkingSet: compression
        )
    }

    private func readDisk() -> DiskSnapshot {
        let drive = (Win32.environment("SystemDrive") ?? "C:") + "\\"
        var freeToCaller = ULARGE_INTEGER()
        var total = ULARGE_INTEGER()
        var totalFree = ULARGE_INTEGER()
        let ok = GetDiskFreeSpaceExW(Win32.wide(drive), &freeToCaller, &total, &totalFree)
        guard ok else { return .empty }
        return DiskSnapshot(
            mountPath: drive,
            totalBytes: UInt64(total.QuadPart),
            availableBytes: UInt64(freeToCaller.QuadPart),
            purgeableBytes: 0
        )
    }

    // MARK: - Processes

    func readProcesses(limit: Int = 150) -> [ProcessItem] {
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0),
              snapshot != MC_INVALID_HANDLE_VALUE else {
            return []
        }
        defer { _ = CloseHandle(snapshot) }

        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        guard Process32FirstW(snapshot, &entry) else { return [] }

        let wall = wallTicks()
        var newTimes: [UInt32: (cpu: UInt64, wall: UInt64)] = [:]
        lock.lock()
        let oldTimes = previousProcessTimes
        lock.unlock()

        var items: [ProcessItem] = []
        var compressionBytes: UInt64 = 0
        repeat {
            let pid = entry.th32ProcessID
            let exeName = Win32.string(fromTuple: entry.szExeFile)
            var cpuPercent = 0.0
            var memory: UInt64 = 0
            var imagePath = exeName

            if pid != 0, let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) {
                if let cpu = processCPUTicks(handle) {
                    newTimes[pid] = (cpu, wall)
                    if let old = oldTimes[pid], wall > old.wall {
                        cpuPercent = WinMetricsMath.processCPUPercent(
                            previousCPUTicks: old.cpu,
                            currentCPUTicks: cpu,
                            elapsedTicks: wall - old.wall,
                            coreCount: coreCount
                        )
                    }
                }
                var counters = PROCESS_MEMORY_COUNTERS()
                counters.cb = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS>.size)
                if K32GetProcessMemoryInfo(handle, &counters, counters.cb) {
                    memory = UInt64(counters.WorkingSetSize)
                }
                if let path = imageName(handle) {
                    imagePath = path
                }
                _ = CloseHandle(handle)
            }

            let display = WinCleanupSafety.processBaseName(exeName).isEmpty ? exeName : stripExe(exeName)
            if display.lowercased() == "memory compression" {
                compressionBytes = memory
            }

            items.append(ProcessItem(
                pid: Int32(bitPattern: pid),
                ppid: Int32(bitPattern: entry.th32ParentProcessID),
                cpuPercent: cpuPercent,
                memoryBytes: memory,
                command: imagePath,
                displayName: display,
                isProtected: WinCleanupSafety.isProtectedProcess(pid: pid, exeName: exeName, selfPID: selfPID),
                tag: WinCleanupSafety.classifyProcessTag(exeName: exeName, imagePath: imagePath)
            ))
        } while Process32NextW(snapshot, &entry)

        lock.lock()
        previousProcessTimes = newTimes
        lastCompressionBytes = compressionBytes
        lock.unlock()

        let sorted = items
            .filter { $0.pid != 0 && $0.pid != Int32(bitPattern: selfPID) }
            .sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.memoryBytes > rhs.memoryBytes
            }
        return Array(sorted.prefix(max(1, limit)))
    }

    /// 자동 감지가 "작업 중" 판단에 쓰는 실행 파일 이름 목록 (예: node.exe).
    func runningExecutableNames() -> [String] {
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0),
              snapshot != MC_INVALID_HANDLE_VALUE else {
            return []
        }
        defer { _ = CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        guard Process32FirstW(snapshot, &entry) else { return [] }
        var names: [String] = []
        repeat {
            names.append(Win32.string(fromTuple: entry.szExeFile).lowercased())
        } while Process32NextW(snapshot, &entry)
        return names
    }

    /// 실행 중인 프로그램의 실행 파일 경로 목록 (앱 잔여물 판단용).
    func runningImagePaths() -> [String] {
        readProcesses(limit: 1_000).map { $0.command }
    }

    // MARK: - Helpers

    private func ticks(_ time: FILETIME) -> UInt64 {
        WinMetricsMath.fileTimeTicks(low: time.dwLowDateTime, high: time.dwHighDateTime)
    }

    private func wallTicks() -> UInt64 {
        var now = FILETIME()
        GetSystemTimeAsFileTime(&now)
        return ticks(now)
    }

    private func processCPUTicks(_ handle: HANDLE?) -> UInt64? {
        var creation = FILETIME()
        var exit = FILETIME()
        var kernel = FILETIME()
        var user = FILETIME()
        guard GetProcessTimes(handle, &creation, &exit, &kernel, &user) else { return nil }
        return ticks(kernel) &+ ticks(user)
    }

    private func imageName(_ handle: HANDLE?) -> String? {
        var buffer = [WCHAR](repeating: 0, count: 1_024)
        var size = DWORD(buffer.count)
        guard QueryFullProcessImageNameW(handle, 0, &buffer, &size) else { return nil }
        return Win32.string(from: buffer)
    }

    private func stripExe(_ name: String) -> String {
        name.lowercased().hasSuffix(".exe") ? String(name.dropLast(4)) : name
    }

    private func architectureFallback() -> String {
        #if arch(arm64)
        return "ARM64 프로세서"
        #else
        return "x64 프로세서"
        #endif
    }
}
#endif
