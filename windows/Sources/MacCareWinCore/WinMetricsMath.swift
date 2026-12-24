import Foundation
import MacCareCore

/// Windows 계측값(GetSystemTimes, GlobalMemoryStatusEx, GetPerformanceInfo 등)을
/// 맥과 같은 `CPUSnapshot`·`MemorySnapshot` 모델로 바꾸는 순수 계산.
public enum WinMetricsMath {
    /// FILETIME 두 32비트 값을 100ns 단위 정수로 합친다.
    public static func fileTimeTicks(low: UInt32, high: UInt32) -> UInt64 {
        (UInt64(high) << 32) | UInt64(low)
    }

    /// GetSystemTimes 값(커널 시간에는 유휴 시간이 포함됨)을 맥의 틱 샘플로 바꾼다.
    public static func cpuTickSample(idle: UInt64, kernel: UInt64, user: UInt64) -> CPUTickSample {
        let system = kernel >= idle ? kernel - idle : 0
        return CPUTickSample(user: user, system: system, idle: idle, nice: 0)
    }

    /// 프로세스 하나의 CPU 사용률(전체 코어 대비 %).
    public static func processCPUPercent(
        previousCPUTicks: UInt64,
        currentCPUTicks: UInt64,
        elapsedTicks: UInt64,
        coreCount: Int
    ) -> Double {
        guard elapsedTicks > 0, currentCPUTicks >= previousCPUTicks else { return 0 }
        let used = Double(currentCPUTicks - previousCPUTicks)
        let available = Double(elapsedTicks) * Double(max(1, coreCount))
        return min(100, max(0, used / available * 100.0))
    }

    /// 메모리 압력. Windows에는 macOS 같은 커널 압력 값이 없어 사용률과 커밋 비율로 정한다.
    public static func pressureLevel(memoryLoadPercent: Double, commitRatio: Double) -> MemoryPressureLevel {
        if memoryLoadPercent >= 92 || commitRatio >= 0.95 {
            return .critical
        }
        if memoryLoadPercent >= 82 || commitRatio >= 0.85 {
            return .warning
        }
        return .normal
    }

    /// 계측값을 맥과 같은 메모리 모델로 정리한다.
    /// - 앱: 사용 중 메모리에서 압축·커널 고정 메모리를 뺀 나머지
    /// - 와이어드: 커널 비페이징 풀 (항상 RAM에 남는 커널 메모리)
    /// - 압축: "Memory Compression" 프로세스의 작업 집합
    /// - 스왑: 커밋된 메모리 중 RAM에 다 못 들어가는 부분(페이지 파일 사용 추정치)
    public static func memorySnapshot(
        totalPhysical: UInt64,
        availablePhysical: UInt64,
        memoryLoadPercent: Double,
        commitTotal: UInt64,
        commitLimit: UInt64,
        systemCache: UInt64,
        kernelNonpaged: UInt64,
        compressionWorkingSet: UInt64
    ) -> MemorySnapshot {
        let used = totalPhysical > availablePhysical ? totalPhysical - availablePhysical : 0
        let compressed = min(used, compressionWorkingSet)
        let wired = min(used - compressed, kernelNonpaged)
        let app = used - compressed - wired

        let pageFileTotal = commitLimit > totalPhysical ? commitLimit - totalPhysical : 0
        let overCommit = commitTotal > used ? commitTotal - used : 0
        let swapUsed = min(pageFileTotal, overCommit)
        let commitRatio = commitLimit > 0 ? Double(commitTotal) / Double(commitLimit) : 0

        return MemorySnapshot(
            totalBytes: totalPhysical,
            appBytes: app,
            wiredBytes: wired,
            compressedBytes: compressed,
            cachedBytes: systemCache,
            freeBytes: availablePhysical,
            swapUsedBytes: swapUsed,
            swapTotalBytes: pageFileTotal,
            pressure: pressureLevel(memoryLoadPercent: memoryLoadPercent, commitRatio: commitRatio)
        )
    }
}

/// Windows에는 Load Average가 없어서, 맥 화면의 1분·5분·15분 칸에
/// 같은 시간 창의 평균 CPU 사용률(%)을 지수 이동 평균으로 계산해 넣는다.
public struct CPULoadAverager: Sendable {
    public private(set) var values: [Double] = [0, 0, 0]
    private var initialized = false
    private let windows: [Double] = [60, 300, 900]

    public init() {}

    public mutating func add(percent: Double, elapsedSeconds: Double) -> [Double] {
        let sample = min(100, max(0, percent))
        guard initialized else {
            values = [sample, sample, sample]
            initialized = true
            return values
        }
        let dt = max(0.1, elapsedSeconds)
        for index in values.indices {
            let alpha = 1 - exp(-dt / windows[index])
            values[index] += alpha * (sample - values[index])
        }
        return values
    }
}
