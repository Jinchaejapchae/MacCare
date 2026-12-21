import Testing
import Foundation
@testable import MacCareCore

@Suite struct MacCareCoreTests {
    @Test func testCPUTickDeltaComputation() {
        let prev = CPUTickSample(user: 1000, system: 500, idle: 3500, nice: 0)
        let curr = CPUTickSample(user: 1200, system: 600, idle: 4200, nice: 0)
        let snap = MetricsParsers.cpuSnapshot(
            previous: prev,
            current: curr,
            coreCount: 8,
            loadAverage: [1.5, 1.2, 1.0]
        )
        XCTAssertEqualAcc(snap.userPercent, 20.0, accuracy: 0.01)
        XCTAssertEqualAcc(snap.systemPercent, 10.0, accuracy: 0.01)
        XCTAssertEqualAcc(snap.idlePercent, 70.0, accuracy: 0.01)
        XCTAssertEqualAcc(snap.totalPercent, 30.0, accuracy: 0.01)
        XCTAssertEqual(snap.coreCount, 8)
    }

    @Test func testCPUTickCounterResetSafety() {
        let prev = CPUTickSample(user: 5000, system: 2000, idle: 9000, nice: 0)
        let curr = CPUTickSample(user: 100, system: 50, idle: 200, nice: 0)
        let snap = MetricsParsers.cpuSnapshot(previous: prev, current: curr, coreCount: 4, loadAverage: [0, 0, 0])
        XCTAssertEqual(snap.totalPercent, 0.0)
        XCTAssertEqual(snap.idlePercent, 100.0)
    }

    @Test func testParseVMStatAppleSiliconPageSize() {
        let sample = """
        Mach Virtual Memory Statistics: (page size of 16384 bytes)
        Pages free:                               10000.
        Pages active:                             50000.
        Pages inactive:                           20000.
        Pages speculative:                         1000.
        Pages wired down:                         15000.
        Pages purgeable:                           2000.
        File-backed pages:                        18000.
        Anonymous pages:                          52000.
        Pages occupied by compressor:             10000.
        """
        let totalBytes: UInt64 = 16 * 1_073_741_824
        let mem = MetricsParsers.parseVMStat(sample, totalBytes: totalBytes, swapUsedBytes: 512_000_000, swapTotalBytes: 2_000_000_000, pressure: .warning)
        XCTAssertEqual(mem.appBytes, 50_000 * 16_384)
        XCTAssertEqual(mem.wiredBytes, 15_000 * 16_384)
        XCTAssertEqual(mem.compressedBytes, 10_000 * 16_384)
        XCTAssertEqual(mem.cachedBytes, 20_000 * 16_384)
        XCTAssertEqual(mem.pressure, .warning)
        XCTAssertEqual(mem.usedBytes, (50_000 + 15_000 + 10_000) * 16_384)
    }

    @Test func testParseSwapUsage() {
        let sample = "vm.swapusage: total = 4096.00M  used = 1536.50M  free = 2559.50M  (encrypted)"
        let swap = MetricsParsers.parseSwapUsage(sample)
        XCTAssertEqual(swap.totalBytes, 4096 * 1_048_576)
        XCTAssertEqual(swap.usedBytes, UInt64(1536.5 * 1_048_576))
    }

    @Test func testParsePSOutputAndProtection() {
        let output = """
            1     0   0.3   18432 /sbin/launchd
          250     1  42.5  300000 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer -daemon
         9999     1   1.2   50000 /Applications/MacCare.app/Contents/MacOS/MacCare
         4321     1  88.4 1048576 /opt/homebrew/bin/node /Users/me/Projects/app/server.js
         5555     1  12.0 2097152 /Applications/Ollama.app/Contents/Resources/ollama serve
        """
        let procs = MetricsParsers.parsePSOutput(output, selfPID: 9999)
        XCTAssertEqual(procs.count, 5)
        XCTAssertEqual(procs.first?.displayName, "node")
        XCTAssertEqual(procs.first?.tag, .dev)
        XCTAssertFalse(procs.first?.isProtected ?? true)

        let launchd = procs.first { $0.pid == 1 }
        XCTAssertTrue(launchd?.isProtected ?? false)

        let ws = procs.first { $0.pid == 250 }
        XCTAssertTrue(ws?.isProtected ?? false)

        let selfProc = procs.first { $0.pid == 9999 }
        XCTAssertTrue(selfProc?.isProtected ?? false)

        let ollama = procs.first { $0.pid == 5555 }
        XCTAssertEqual(ollama?.tag, .ai)
    }

    @Test func testParseDockerDF() {
        let output = """
        Images|3.42GB (68%)
        Containers|12MB (10%)
        Local Volumes|0B (0%)
        Build Cache|1.85GB
        """
        let summary = MetricsParsers.parseDockerDF(output)
        XCTAssertTrue(summary.available)
        XCTAssertEqual(summary.imagesReclaimableBytes, 3_420_000_000)
        XCTAssertEqual(summary.buildCacheReclaimableBytes, 1_850_000_000)
    }

    @Test func testCleanupSafetyAllowsValidTargets() {
        let home = "/Users/tester"
        XCTAssertTrue(CleanupSafety.validateTrashTarget(path: "\(home)/Library/Caches/Homebrew", homeDirectory: home).isAllowed)
        XCTAssertTrue(CleanupSafety.validateTrashTarget(path: "\(home)/Library/Developer/Xcode/DerivedData", homeDirectory: home).isAllowed)
        XCTAssertTrue(CleanupSafety.validateTrashTarget(path: "\(home)/.npm/_cacache", homeDirectory: home).isAllowed)
        XCTAssertTrue(CleanupSafety.validateTrashTarget(path: "\(home)/Projects/old-web/node_modules", homeDirectory: home).isAllowed)
        XCTAssertTrue(CleanupSafety.validateTrashTarget(path: "\(home)/Downloads/installer.dmg", homeDirectory: home).isAllowed)
    }

    @Test func testCleanupSafetyBlocksDangerousTargets() {
        let home = "/Users/tester"
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "/", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: home, homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/Documents", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/Downloads", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/.Trash", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/.ssh/id_rsa", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/documents", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/Library/Caches", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/Library/Keychains/login.keychain-db", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/Projects/app/.GIT/objects", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/Projects/app/.git/objects", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "/System/Library/Caches/foo", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(path: "\(home)/Projects/../../etc/passwd", homeDirectory: home).isAllowed)
        XCTAssertFalse(CleanupSafety.validateTrashTarget(
            path: "\(home)/Projects/symlink-nm/node_modules",
            homeDirectory: home,
            resolvedPath: "/etc/hosts"
        ).isAllowed)
    }

    @Test func testParseHumanByteSizeBinaryAndDecimal() {
        XCTAssertEqual(MetricsParsers.parseHumanByteSize("2GB"), 2_000_000_000)
        XCTAssertEqual(MetricsParsers.parseHumanByteSize("2GiB"), 2_147_483_648)
        XCTAssertEqual(MetricsParsers.parseHumanByteSize("1MiB"), 1_048_576)
        XCTAssertEqual(MetricsParsers.parseHumanByteSize("512KiB"), 524_288)
    }

    @Test func testStaleAndDownloadThresholds() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = now.addingTimeInterval(-45 * 86_400)
        let recentDate = now.addingTimeInterval(-5 * 86_400)

        XCTAssertTrue(CleanupCatalog.shouldReportStaleNodeModules(lastModified: oldDate, now: now, staleDaysThreshold: 30))
        XCTAssertFalse(CleanupCatalog.shouldReportStaleNodeModules(lastModified: recentDate, now: now, staleDaysThreshold: 30))

        XCTAssertTrue(CleanupCatalog.shouldReportDownload(sizeBytes: 150_000_000, lastModified: recentDate, now: now, staleDaysThreshold: 30, largeMBThreshold: 100))
        XCTAssertTrue(CleanupCatalog.shouldReportDownload(sizeBytes: 25_000_000, lastModified: oldDate, now: now, staleDaysThreshold: 30, largeMBThreshold: 100))
        XCTAssertFalse(CleanupCatalog.shouldReportDownload(sizeBytes: 25_000_000, lastModified: recentDate, now: now, staleDaysThreshold: 30, largeMBThreshold: 100))
    }

    @Test func testFormatters() {
        XCTAssertEqual(Formatters.shortPath("/Users/me/Projects/MacCare", homeDirectory: "/Users/me"), "~/Projects/MacCare")
        XCTAssertEqual(Formatters.uptime(90_061), "1일 1시간")
        XCTAssertEqual(Formatters.menuBarText(style: .both, cpuPercent: 18.4, memoryPercent: 64.9), "C 18% · R 65%")
        XCTAssertEqual(Formatters.menuBarText(style: .iconOnly, cpuPercent: 18, memoryPercent: 64), "")
    }

    @Test func testAppLeftoverNormalization() {
        XCTAssertEqual(AppLeftoversMatcher.normalizeIdentifier(from: "com.spotify.client.savedState"), "com.spotify.client")
        XCTAssertEqual(AppLeftoversMatcher.normalizeIdentifier(from: "com.spotify.client.plist"), "com.spotify.client")
        XCTAssertEqual(AppLeftoversMatcher.normalizeIdentifier(from: "com.spotify.client.binarycookies"), "com.spotify.client")
        XCTAssertEqual(AppLeftoversMatcher.normalizeIdentifier(from: "UB8T346G9K.group.com.vendor.oldapp"), "com.vendor.oldapp")
        XCTAssertEqual(AppLeftoversMatcher.normalizeIdentifier(from: "group.com.vendor.oldapp"), "com.vendor.oldapp")
    }

    @Test func testAppLeftoverDetectionAndProtection() {
        let installed = [
            InstalledAppRecord(bundleID: "com.spotify.client", name: "Spotify"),
            InstalledAppRecord(bundleID: "com.google.Chrome", name: "Google Chrome"),
            InstalledAppRecord(bundleID: "com.tinyspeck.slackmacgap", name: "Slack")
        ]

        // 삭제된 앱은 탐지되어야 함
        XCTAssertTrue(AppLeftoversMatcher.isOrphaned(entryName: "com.removed.sampleapp", installedApps: installed))
        XCTAssertTrue(AppLeftoversMatcher.isOrphaned(entryName: "com.google.drivefs", installedApps: installed))
        XCTAssertTrue(AppLeftoversMatcher.isOrphaned(entryName: "com.removed.sampleapp.plist", installedApps: installed))
        XCTAssertTrue(AppLeftoversMatcher.isOrphaned(entryName: "2HCKV38DAK.group.com.removed.sampleapp", installedApps: installed))

        // 설치된 앱 및 헬퍼/하위 항목은 보호되어야 함
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "com.spotify.client", installedApps: installed))
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "com.spotify.client.helper", installedApps: installed))
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "com.google.Chrome.plist", installedApps: installed))
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "com.tinyspeck.slackmacgap", installedApps: installed))

        // 실행 중인 앱 보호
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(
            entryName: "com.temp.runner",
            installedApps: installed,
            runningBundleIDs: ["com.temp.runner"]
        ))

        // 시스템 / 보호 / 비-역도메인 이름은 절대 잔여물로 올리지 않음
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "com.apple.Safari", installedApps: installed))
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "group.com.apple.notes", installedApps: installed))
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "com.jinchaejapchae.maccare", installedApps: installed))
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "CrashReporter", installedApps: installed))
        XCTAssertFalse(AppLeftoversMatcher.isOrphaned(entryName: "RandomFolder", installedApps: installed))
    }

    @Test func testInstallerFileDetectionInDownloads() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let recent = now.addingTimeInterval(-2 * 86_400)
        let eightDaysAgo = now.addingTimeInterval(-8 * 86_400)

        XCTAssertTrue(CleanupCatalog.isInstallerFile("App.dmg"))
        XCTAssertTrue(CleanupCatalog.isInstallerFile("Setup.PKG"))
        XCTAssertFalse(CleanupCatalog.isInstallerFile("notes.pdf"))

        XCTAssertTrue(CleanupCatalog.shouldReportDownload(
            sizeBytes: 25_000_000,
            lastModified: recent,
            now: now,
            staleDaysThreshold: 30,
            largeMBThreshold: 100,
            fileName: "App.dmg"
        ))
        XCTAssertTrue(CleanupCatalog.shouldReportDownload(
            sizeBytes: 2_000_000,
            lastModified: eightDaysAgo,
            now: now,
            staleDaysThreshold: 30,
            largeMBThreshold: 100,
            fileName: "Tool.pkg"
        ))
        XCTAssertFalse(CleanupCatalog.shouldReportDownload(
            sizeBytes: 25_000_000,
            lastModified: recent,
            now: now,
            staleDaysThreshold: 30,
            largeMBThreshold: 100,
            fileName: "video.mp4"
        ))
    }

    @Test func testAutoCleanPolicyThrottlingAndActiveTools() {
        let settings = AppSettings.defaultSettings(homeDirectory: "/Users/me")
        XCTAssertTrue(AutoCleanPolicy.shouldRunBackgroundScan(currentCPUPercent: 20, memoryPressure: .normal, settings: settings).allowed)
        XCTAssertFalse(AutoCleanPolicy.shouldRunBackgroundScan(currentCPUPercent: 60, memoryPressure: .normal, settings: settings).allowed)
        XCTAssertFalse(AutoCleanPolicy.shouldRunBackgroundScan(currentCPUPercent: 15, memoryPressure: .critical, settings: settings).allowed)

        let active = AutoCleanPolicy.activeRuleIDs(fromProcessCommands: [
            "/opt/homebrew/bin/node /Users/me/app/server.js",
            "/Applications/Xcode.app/Contents/MacOS/Xcode"
        ])
        XCTAssertTrue(active.contains("dev-npm"))
        XCTAssertTrue(active.contains("dev-xcode-derived"))
        XCTAssertTrue(active.contains("dev-spm"))
        XCTAssertFalse(active.contains("dev-pip"))
        XCTAssertFalse(active.contains("dev-cargo"))
    }

    @Test func testAutoCleanPolicyPriorityAndFiltering() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldDate = now.addingTimeInterval(-48 * 3_600)
        let recentDate = now.addingTimeInterval(-2 * 3_600)
        let settings = AppSettings.defaultSettings(homeDirectory: "/Users/me")

        let bigBrew = CleanupItem(
            id: "dev-homebrew::/Users/me/Library/Caches/Homebrew",
            category: .developerCaches,
            name: "Homebrew",
            path: "/Users/me/Library/Caches/Homebrew",
            sizeBytes: 700_000_000,
            lastModified: oldDate,
            note: "",
            risk: .safe,
            action: .trashPath,
            recommendedSelected: true
        )
        let medPip = CleanupItem(
            id: "dev-pip::/Users/me/Library/Caches/pip",
            category: .developerCaches,
            name: "pip",
            path: "/Users/me/Library/Caches/pip",
            sizeBytes: 180_000_000,
            lastModified: oldDate,
            note: "",
            risk: .safe,
            action: .trashPath,
            recommendedSelected: true
        )
        let smallUv = CleanupItem(
            id: "dev-uv::/Users/me/.cache/uv",
            category: .developerCaches,
            name: "uv",
            path: "/Users/me/.cache/uv",
            sizeBytes: 70_000_000,
            lastModified: oldDate,
            note: "",
            risk: .safe,
            action: .trashPath,
            recommendedSelected: true
        )
        let activeNpm = CleanupItem(
            id: "dev-npm::/Users/me/.npm/_cacache",
            category: .developerCaches,
            name: "npm",
            path: "/Users/me/.npm/_cacache",
            sizeBytes: 900_000_000,
            lastModified: oldDate,
            note: "",
            risk: .safe,
            action: .trashPath,
            recommendedSelected: true
        )
        let recentCargo = CleanupItem(
            id: "dev-cargo::/Users/me/.cargo/registry/cache",
            category: .developerCaches,
            name: "cargo",
            path: "/Users/me/.cargo/registry/cache",
            sizeBytes: 600_000_000,
            lastModified: recentDate,
            note: "",
            risk: .safe,
            action: .trashPath,
            recommendedSelected: true
        )
        let aiModel = CleanupItem(
            id: "ai-hf-hub::/Users/me/.cache/huggingface/hub/foo",
            category: .localAIModels,
            name: "HF Model",
            path: "/Users/me/.cache/huggingface/hub/foo",
            sizeBytes: 5_000_000_000,
            lastModified: oldDate,
            note: "",
            risk: .review,
            action: .trashPath,
            recommendedSelected: false
        )

        let proposal = AutoCleanPolicy.buildProposal(
            candidates: [smallUv, medPip, aiModel, recentCargo, activeNpm, bigBrew],
            activeRuleIDs: ["dev-npm"],
            snoozedPaths: ["/users/me/library/caches/pip": now.addingTimeInterval(3_600)],
            now: now,
            settings: settings,
            diskUsedPercent: 60
        )

        XCTAssertEqual(proposal.map { $0.item.name }, ["Homebrew", "uv"])
        XCTAssertEqual(proposal[0].priority, .p1)
        XCTAssertEqual(proposal[1].priority, .p3)

        // 디스크 82% 사용 시 180MB 안전 캐시는 P1로 승격
        let elevated = AutoCleanPolicy.classifyPriority(for: medPip, diskUsedPercent: 82)
        XCTAssertEqual(elevated.priority, .p1)
    }

    @Test func testAppSettingsBackwardsCompatibleDecode() throws {
        let oldJSON = #"{"refreshIntervalSeconds":2,"menuBarStyle":"CPU + RAM","staleDaysThreshold":30,"largeDownloadMBThreshold":100,"devScanRoots":[],"alertCPUThreshold":85,"alertRAMThreshold":85}"#
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(oldJSON.utf8))
        XCTAssertTrue(decoded.autoMonitorEnabled)
        XCTAssertEqual(decoded.autoMonitorIntervalMinutes, 15)
        XCTAssertEqual(decoded.autoMonitorGraceHours, 24)
    }
}
