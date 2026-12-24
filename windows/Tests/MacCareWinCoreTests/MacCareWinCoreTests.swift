import Testing
import Foundation
import MacCareCore
@testable import MacCareWinCore

@Suite struct WinPathTests {
    @Test func normalizeSeparatorsDotsAndDrive() {
        #expect(WinPath.normalize("c:/Users/lee//Projects/./app/../web/") == "C:\\Users\\lee\\Projects\\web")
        #expect(WinPath.normalize("C:\\") == "C:\\")
        #expect(WinPath.normalize("\"C:\\Users\\lee\"") == "C:\\Users\\lee")
        #expect(WinPath.normalize("\\\\server\\share\\x") == "\\\\server\\share\\x")
        #expect(WinPath.normalize("/C:/Users/lee/AppData") == "C:\\Users\\lee\\AppData")
    }

    @Test func insideAndRelative() {
        #expect(WinPath.isStrictlyInside("C:\\Users\\Lee\\AppData", parent: "c:\\users\\lee"))
        #expect(!WinPath.isStrictlyInside("C:\\Users\\Lee", parent: "C:\\Users\\Lee"))
        #expect(!WinPath.isStrictlyInside("C:\\Users\\Leeds\\x", parent: "C:\\Users\\Lee"))
        #expect(WinPath.relativeComponents(of: "C:\\Users\\lee\\a\\b", under: "C:\\Users\\lee") == ["a", "b"])
        #expect(WinPath.parent("C:\\Users") == "C:\\")
        #expect(WinPath.lastComponent("C:\\Users\\lee\\file.EXE") == "file.EXE")
        #expect(WinPath.fileExtension("Setup.EXE") == "exe")
        #expect(WinPath.fileExtension(".gitignore") == "")
    }

    @Test func shortPath() {
        #expect(WinPath.shortPath("C:\\Users\\lee\\Downloads\\a.zip", homeDirectory: "C:\\Users\\lee") == "~\\Downloads\\a.zip")
        #expect(WinPath.shortPath("C:\\Users\\lee", homeDirectory: "C:\\Users\\lee") == "~")
        #expect(WinPath.shortPath("D:\\data", homeDirectory: "C:\\Users\\lee") == "D:\\data")
    }
}

@Suite struct WinCleanupSafetyTests {
    let home = "C:\\Users\\lee"

    @Test func allowsCacheFolders() {
        let ok = WinCleanupSafety.validateTrashTarget(path: "C:\\Users\\lee\\AppData\\Local\\npm-cache\\_cacache", homeDirectory: home)
        #expect(ok.isAllowed)
        let temp = WinCleanupSafety.validateTrashTarget(path: "C:\\Users\\lee\\AppData\\Local\\Temp\\big.tmp", homeDirectory: home)
        #expect(temp.isAllowed)
        let download = WinCleanupSafety.validateTrashTarget(path: "C:/Users/lee/Downloads/setup.exe", homeDirectory: home)
        #expect(download.isAllowed)
    }

    @Test func blocksRootsAndSystem() {
        #expect(!WinCleanupSafety.validateTrashTarget(path: "C:\\", homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: "C:\\Windows\\Temp", homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: "C:\\Program Files\\App", homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: "C:\\Users\\other\\x", homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: home, homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: "\\\\server\\share\\x", homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: "", homeDirectory: home).isAllowed)
    }

    @Test func blocksProtectedFolders() {
        for child in ["Documents", "Downloads", "Desktop", "AppData", ".ssh", "OneDrive - Company", "NTUSER.DAT"] {
            #expect(!WinCleanupSafety.validateTrashTarget(path: "\(home)\\\(child)", homeDirectory: home).isAllowed)
        }
        for sub in ["AppData\\Local", "AppData\\Roaming", "AppData\\Local\\Temp", "AppData\\Local\\Microsoft"] {
            #expect(!WinCleanupSafety.validateTrashTarget(path: "\(home)\\\(sub)", homeDirectory: home).isAllowed)
        }
        #expect(!WinCleanupSafety.validateTrashTarget(path: "\(home)\\.ssh\\id_ed25519", homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: "\(home)\\AppData\\Roaming\\Microsoft\\Credentials\\x", homeDirectory: home).isAllowed)
        #expect(!WinCleanupSafety.validateTrashTarget(path: "\(home)\\Projects\\app\\.git\\objects", homeDirectory: home).isAllowed)
    }

    @Test func blocksResolvedLinkOutsideHome() {
        let result = WinCleanupSafety.validateTrashTarget(
            path: "\(home)\\AppData\\Local\\pip\\Cache",
            homeDirectory: home,
            resolvedPath: "C:\\Windows\\System32"
        )
        #expect(!result.isAllowed)
    }

    @Test func processProtection() {
        #expect(WinCleanupSafety.isProtectedProcess(pid: 4, exeName: "System", selfPID: 999))
        #expect(WinCleanupSafety.isProtectedProcess(pid: 1200, exeName: "explorer.exe", selfPID: 999))
        #expect(WinCleanupSafety.isProtectedProcess(pid: 999, exeName: "whatever.exe", selfPID: 999))
        #expect(!WinCleanupSafety.isProtectedProcess(pid: 1300, exeName: "node.exe", selfPID: 999))
    }

    @Test func processTags() {
        #expect(WinCleanupSafety.classifyProcessTag(exeName: "ollama.exe", imagePath: "C:\\Users\\lee\\AppData\\Local\\Programs\\Ollama\\ollama.exe") == .ai)
        #expect(WinCleanupSafety.classifyProcessTag(exeName: "node.exe", imagePath: "C:\\Program Files\\nodejs\\node.exe") == .dev)
        #expect(WinCleanupSafety.classifyProcessTag(exeName: "msedge.exe", imagePath: "C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe") == .browser)
        #expect(WinCleanupSafety.classifyProcessTag(exeName: "svchost.exe", imagePath: "C:\\Windows\\System32\\svchost.exe") == .system)
    }
}

@Suite struct WinCatalogTests {
    @Test func rulePathsResolveUnderUserFolders() {
        let folders = WinUserFolders(home: "C:\\Users\\lee")
        #expect(folders.localAppData == "C:\\Users\\lee\\AppData\\Local")
        let npm = WinCleanupCatalog.rules.first { $0.id == "dev-npm" }!
        #expect(npm.fullPath(in: folders) == "C:\\Users\\lee\\AppData\\Local\\npm-cache\\_cacache")
        for rule in WinCleanupCatalog.rules {
            let path = rule.fullPath(in: folders)
            #expect(WinCleanupSafety.validateTrashTarget(path: path, homeDirectory: folders.home).isAllowed || rule.rule.enumerateChildren,
                    "규칙 경로가 안전 검사에 막힘: \(path)")
        }
    }

    @Test func ruleIDsAreUnique() {
        let ids = WinCleanupCatalog.rules.map { $0.id }
        #expect(Set(ids).count == ids.count)
    }

    @Test func autoSafeRulesExcludeModelsAndBrowsers() {
        let ids = WinCleanupCatalog.autoSafeRuleIDs
        #expect(ids.contains("dev-npm"))
        #expect(ids.contains("dev-pip"))
        #expect(!ids.contains("dev-pnpm"))
        #expect(!ids.contains("ai-hf-hub"))
        #expect(!ids.contains("sys-user-temp"))
        #expect(!ids.contains("sys-chrome-cache"))
        for id in ids {
            #expect(WinCleanupCatalog.activeProcessKeywordsByRuleID[id] != nil, "작업 중 보호 키워드 없음: \(id)")
        }
    }

    @Test func activeRulesFromWindowsExeNames() {
        let active = AutoCleanPolicy.activeRuleIDs(
            fromProcessCommands: ["node.exe", "explorer.exe"],
            keywordsByRuleID: WinCleanupCatalog.activeProcessKeywordsByRuleID
        )
        #expect(active.contains("dev-npm"))
        #expect(active.contains("dev-yarn"))
        #expect(!active.contains("dev-pip"))
    }

    @Test func proposalUsesWindowsRuleIDs() {
        let now = Date()
        let old = now.addingTimeInterval(-3 * 86_400)
        let item = CleanupItem(
            id: "dev-npm::C:\\Users\\lee\\AppData\\Local\\npm-cache\\_cacache",
            category: .developerCaches,
            name: "npm",
            path: "C:\\Users\\lee\\AppData\\Local\\npm-cache\\_cacache",
            sizeBytes: 900_000_000,
            lastModified: old,
            note: "",
            risk: .safe,
            action: .trashPath,
            recommendedSelected: true
        )
        let proposal = AutoCleanPolicy.buildProposal(
            candidates: [item],
            activeRuleIDs: [],
            snoozedPaths: [:],
            now: now,
            settings: AppSettings(),
            diskUsedPercent: 50,
            allowedRuleIDs: WinCleanupCatalog.autoSafeRuleIDs
        )
        #expect(proposal.count == 1)
        #expect(proposal.first?.priority == .p1)
    }

    @Test func downloadsRule() {
        let now = Date()
        #expect(WinCleanupCatalog.shouldReportDownload(sizeBytes: 20_000_000, lastModified: now, now: now, staleDaysThreshold: 30, largeMBThreshold: 100, fileName: "Setup.exe"))
        #expect(WinCleanupCatalog.shouldReportDownload(sizeBytes: 200_000_000, lastModified: now, now: now, staleDaysThreshold: 30, largeMBThreshold: 100, fileName: "video.mp4"))
        #expect(!WinCleanupCatalog.shouldReportDownload(sizeBytes: 5_000_000, lastModified: now, now: now, staleDaysThreshold: 30, largeMBThreshold: 100, fileName: "notes.pdf"))
    }

    @Test func defaultScanRoots() {
        let settings = WinCleanupCatalog.defaultSettings(homeDirectory: "C:\\Users\\lee")
        #expect(settings.devScanRoots.contains("C:\\Users\\lee\\source\\repos"))
        #expect(settings.devScanRoots.allSatisfy { $0.hasPrefix("C:\\Users\\lee\\") })
    }
}

@Suite struct WinMetricsMathTests {
    @Test func cpuFromSystemTimes() {
        let prev = WinMetricsMath.cpuTickSample(idle: 7_000, kernel: 9_000, user: 1_000)
        let curr = WinMetricsMath.cpuTickSample(idle: 14_000, kernel: 17_000, user: 3_000)
        let snap = MetricsParsers.cpuSnapshot(previous: prev, current: curr, coreCount: 8, loadAverage: [0, 0, 0])
        // 구간: idle 7000, system(kernel-idle) 1000, user 2000 → 합 10000
        #expect(abs(snap.totalPercent - 30.0) < 0.01)
        #expect(abs(snap.userPercent - 20.0) < 0.01)
        #expect(abs(snap.systemPercent - 10.0) < 0.01)
    }

    @Test func fileTime() {
        #expect(WinMetricsMath.fileTimeTicks(low: 1, high: 1) == 4_294_967_297)
    }

    @Test func processCPU() {
        let pct = WinMetricsMath.processCPUPercent(previousCPUTicks: 0, currentCPUTicks: 5_000_000, elapsedTicks: 10_000_000, coreCount: 4)
        #expect(abs(pct - 12.5) < 0.001)
        #expect(WinMetricsMath.processCPUPercent(previousCPUTicks: 10, currentCPUTicks: 5, elapsedTicks: 100, coreCount: 1) == 0)
    }

    @Test func memoryModel() {
        let gb: UInt64 = 1_073_741_824
        let mem = WinMetricsMath.memorySnapshot(
            totalPhysical: 16 * gb,
            availablePhysical: 6 * gb,
            memoryLoadPercent: 62,
            commitTotal: 14 * gb,
            commitLimit: 20 * gb,
            systemCache: 3 * gb,
            kernelNonpaged: gb / 2,
            compressionWorkingSet: gb
        )
        #expect(mem.usedBytes == 10 * gb)
        #expect(mem.compressedBytes == gb)
        #expect(mem.wiredBytes == gb / 2)
        #expect(mem.swapTotalBytes == 4 * gb)
        #expect(mem.swapUsedBytes == 4 * gb)
        #expect(mem.pressure == .normal)
    }

    @Test func pressure() {
        #expect(WinMetricsMath.pressureLevel(memoryLoadPercent: 95, commitRatio: 0.5) == .critical)
        #expect(WinMetricsMath.pressureLevel(memoryLoadPercent: 85, commitRatio: 0.5) == .warning)
        #expect(WinMetricsMath.pressureLevel(memoryLoadPercent: 50, commitRatio: 0.96) == .critical)
    }

    @Test func loadAverager() {
        var avg = CPULoadAverager()
        #expect(avg.add(percent: 50, elapsedSeconds: 2) == [50, 50, 50])
        let next = avg.add(percent: 100, elapsedSeconds: 60)
        #expect(next[0] > next[1] && next[1] > next[2])
        #expect(next[0] < 100 && next[2] > 50)
    }
}

@Suite struct WinLeftoverTests {
    @Test func orphanDetection() {
        let tokens = WinLeftoversMatcher.tokens(from: ["Spotify", "Spotify AB", "Discord", "Visual Studio Code"])
        #expect(!WinLeftoversMatcher.isOrphaned(folderName: "Spotify", knownTokens: tokens))
        #expect(!WinLeftoversMatcher.isOrphaned(folderName: "discord", knownTokens: tokens))
        #expect(WinLeftoversMatcher.isOrphaned(folderName: "OldPhotoEditor", knownTokens: tokens))
        #expect(!WinLeftoversMatcher.isOrphaned(folderName: "Microsoft", knownTokens: tokens))
        #expect(!WinLeftoversMatcher.isOrphaned(folderName: "MicrosoftEdgeUpdate", knownTokens: tokens))
        #expect(!WinLeftoversMatcher.isOrphaned(folderName: "abc", knownTokens: tokens))
        #expect(!WinLeftoversMatcher.isOrphaned(folderName: "{1234-5678}", knownTokens: tokens))
        #expect(!WinLeftoversMatcher.isOrphaned(folderName: "카카오", knownTokens: tokens))
    }
}
