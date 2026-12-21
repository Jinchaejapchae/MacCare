import Foundation

public enum MetricsParsers {
    /// 직전/현재 CPU 틱 샘플 차분으로 CPU 사용률(0~100)을 계산한다.
    public static func cpuSnapshot(
        previous: CPUTickSample?,
        current: CPUTickSample,
        coreCount: Int,
        loadAverage: [Double]
    ) -> CPUSnapshot {
        guard let previous else {
            return CPUSnapshot(
                userPercent: 0,
                systemPercent: 0,
                idlePercent: 100,
                totalPercent: 0,
                coreCount: max(1, coreCount),
                loadAverage: loadAverage
            )
        }

        let userDiff = current.user >= previous.user ? current.user - previous.user : 0
        let sysDiff = current.system >= previous.system ? current.system - previous.system : 0
        let idleDiff = current.idle >= previous.idle ? current.idle - previous.idle : 0
        let niceDiff = current.nice >= previous.nice ? current.nice - previous.nice : 0
        let totalDiff = userDiff &+ sysDiff &+ idleDiff &+ niceDiff

        guard totalDiff > 0 else {
            return CPUSnapshot(
                userPercent: 0,
                systemPercent: 0,
                idlePercent: 100,
                totalPercent: 0,
                coreCount: max(1, coreCount),
                loadAverage: loadAverage
            )
        }

        let total = Double(totalDiff)
        let userPct = (Double(userDiff &+ niceDiff) / total) * 100.0
        let sysPct = (Double(sysDiff) / total) * 100.0
        let idlePct = (Double(idleDiff) / total) * 100.0
        let busyPct = min(100, max(0, userPct + sysPct))

        return CPUSnapshot(
            userPercent: min(100, max(0, userPct)),
            systemPercent: min(100, max(0, sysPct)),
            idlePercent: min(100, max(0, idlePct)),
            totalPercent: busyPct,
            coreCount: max(1, coreCount),
            loadAverage: loadAverage
        )
    }

    /// `vm_stat` 텍스트 출력(테스트/폴백용)을 파싱해 MemorySnapshot을 만든다.
    public static func parseVMStat(
        _ output: String,
        totalBytes: UInt64,
        swapUsedBytes: UInt64 = 0,
        swapTotalBytes: UInt64 = 0,
        pressure: MemoryPressureLevel = .normal
    ) -> MemorySnapshot {
        var pageSize: UInt64 = 4096
        if let range = output.range(of: #"page size of (\d+) bytes"#, options: .regularExpression) {
            let digits = output[range].filter { $0.isNumber }
            if let parsed = UInt64(digits), parsed > 0 {
                pageSize = parsed
            }
        }

        func pages(for key: String) -> UInt64 {
            for line in output.split(separator: "\n") {
                if line.hasPrefix(key + ":") {
                    let valuePart = line.dropFirst(key.count + 1)
                    let digits = valuePart.filter { $0.isNumber }
                    return UInt64(digits) ?? 0
                }
            }
            return 0
        }

        let free = pages(for: "Pages free")
        let speculative = pages(for: "Pages speculative")
        let active = pages(for: "Pages active")
        let inactive = pages(for: "Pages inactive")
        let wired = pages(for: "Pages wired down")
        let compressed = pages(for: "Pages occupied by compressor")
        let purgeable = pages(for: "Pages purgeable")
        let external = pages(for: "File-backed pages")
        let anonymous = pages(for: "Anonymous pages")

        // Activity Monitor 스타일: App Memory는 anonymous - purgeable (없으면 active 기반 추정)
        let appPages: UInt64
        if anonymous > 0 {
            appPages = anonymous > purgeable ? anonymous - purgeable : 0
        } else {
            appPages = active
        }
        let cachedPages = external > 0 ? external + purgeable : inactive + purgeable

        return MemorySnapshot(
            totalBytes: totalBytes,
            appBytes: appPages &* pageSize,
            wiredBytes: wired &* pageSize,
            compressedBytes: compressed &* pageSize,
            cachedBytes: cachedPages &* pageSize,
            freeBytes: (free &+ speculative) &* pageSize,
            swapUsedBytes: swapUsedBytes,
            swapTotalBytes: swapTotalBytes,
            pressure: pressure
        )
    }

    /// `sysctl vm.swapusage` 출력에서 (usedBytes, totalBytes)를 파싱한다.
    public static func parseSwapUsage(_ output: String) -> (usedBytes: UInt64, totalBytes: UInt64) {
        let used = extractMegabyteValue(from: output, label: "used = ")
        let total = extractMegabyteValue(from: output, label: "total = ")
        return (used, total)
    }

    private static func extractMegabyteValue(from text: String, label: String) -> UInt64 {
        guard let labelRange = text.range(of: label) else { return 0 }
        let suffix = text[labelRange.upperBound...]
        let token = suffix.prefix { !$0.isWhitespace }
        guard !token.isEmpty else { return 0 }
        let upper = token.uppercased()
        let multiplier: Double
        if upper.hasSuffix("G") {
            multiplier = 1_073_741_824.0
        } else if upper.hasSuffix("M") {
            multiplier = 1_048_576.0
        } else if upper.hasSuffix("K") {
            multiplier = 1_024.0
        } else {
            multiplier = 1.0
        }
        let numeric = token.prefix { $0.isNumber || $0 == "." }
        guard let value = Double(numeric) else { return 0 }
        return UInt64(max(0, value * multiplier))
    }

    /// `/bin/ps -axo pid=,ppid=,pcpu=,rss=,command=` 출력을 파싱한다.
    public static func parsePSOutput(
        _ output: String,
        selfPID: Int32,
        limit: Int = 150
    ) -> [ProcessItem] {
        var items: [ProcessItem] = []
        items.reserveCapacity(128)

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let parts = line.split(maxSplits: 4, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 5,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  let cpu = Double(parts[2]),
                  let rssKB = UInt64(parts[3]) else {
                continue
            }

            let command = String(parts[4])
            let displayName = extractDisplayName(from: command)
            let isProtected = CleanupSafety.isProtectedProcess(
                pid: pid,
                displayName: displayName,
                command: command,
                selfPID: selfPID
            )
            let tag = CleanupSafety.classifyProcessTag(displayName: displayName, command: command)

            items.append(
                ProcessItem(
                    pid: pid,
                    ppid: ppid,
                    cpuPercent: max(0, cpu),
                    memoryBytes: rssKB &* 1_024,
                    command: command,
                    displayName: displayName,
                    isProtected: isProtected,
                    tag: tag
                )
            )
        }

        // 기본은 CPU + RAM 가중 상위만 유지해 UI 렌더링 부하 방지
        items.sort { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent {
                return lhs.cpuPercent > rhs.cpuPercent
            }
            return lhs.memoryBytes > rhs.memoryBytes
        }

        if items.count > limit {
            let topByCPU = Array(items.prefix(limit))
            let topByRAM = Array(items.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(limit))
            var merged: [Int32: ProcessItem] = [:]
            for item in topByCPU { merged[item.pid] = item }
            for item in topByRAM { merged[item.pid] = item }
            return Array(merged.values)
        }

        return items
    }

    public static func extractDisplayName(from command: String) -> String {
        // .app 번들 경로인 경우 앱 이름을 우선 추출한다.
        if let appRange = command.range(of: ".app/") {
            let prefix = String(command[..<appRange.lowerBound])
            let appName = (prefix as NSString).lastPathComponent
            if !appName.isEmpty {
                if command.contains("Helper") {
                    if let helperRange = command.range(of: ".app/Contents/MacOS/") {
                        let helperName = command[helperRange.upperBound...]
                            .split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
                        if !helperName.isEmpty {
                            return helperName
                        }
                    }
                }
                return appName
            }
        }

        let firstToken = command.split(separator: " ", maxSplits: 1).first.map(String.init) ?? command
        let last = (firstToken as NSString).lastPathComponent
        return last.isEmpty ? firstToken : last
    }

    /// `docker system df --format '{{.Type}}|{{.Reclaimable}}'` 출력을 파싱한다.
    public static func parseDockerDF(_ output: String) -> DockerSummary {
        var imagesBytes: UInt64 = 0
        var buildCacheBytes: UInt64 = 0
        var parsedAny = false

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = rawLine.split(separator: "|", maxSplits: 1)
            guard parts.count == 2 else { continue }
            parsedAny = true
            let type = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let reclaimablePart = parts[1].split(separator: "(", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let parsed = parseHumanByteSize(reclaimablePart)
            if type.contains("image") {
                imagesBytes = parsed
            } else if type.contains("build cache") {
                buildCacheBytes = parsed
            }
        }

        return DockerSummary(
            available: parsedAny,
            imagesReclaimableBytes: imagesBytes,
            buildCacheReclaimableBytes: buildCacheBytes,
            rawOutput: output
        )
    }

    public static func parseHumanByteSize(_ raw: String) -> UInt64 {
        let trimmed = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard !trimmed.isEmpty else { return 0 }
        let numeric = trimmed.prefix { $0.isNumber || $0 == "." }
        let unit = trimmed.dropFirst(numeric.count).trimmingCharacters(in: .whitespaces)
        guard let value = Double(numeric) else { return 0 }
        let multiplier: Double
        switch unit {
        case "B": multiplier = 1
        case "KB": multiplier = 1_000
        case "KIB": multiplier = 1_024
        case "MB": multiplier = 1_000_000
        case "MIB": multiplier = 1_048_576
        case "GB": multiplier = 1_000_000_000
        case "GIB": multiplier = 1_073_741_824
        case "TB": multiplier = 1_000_000_000_000
        case "TIB": multiplier = 1_099_511_627_776
        default: multiplier = 1
        }
        return UInt64(max(0, value * multiplier))
    }

    public static func pressureLevel(fromKernelValue value: Int32) -> MemoryPressureLevel {
        switch value {
        case 4...: return .critical
        case 2...3: return .warning
        default: return .normal
        }
    }
}
