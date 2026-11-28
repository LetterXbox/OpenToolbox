import Foundation
import Testing

@testable import OpenToolboxCore

@Suite("Mac native utilities Batch 1")
struct MacNativeBatch1Tests {
    @Test func powerAssertionsParsesFlagsProcessesNestedParensAndKernel() {
        let sample = """
            2026-11-28 14:00:00 +0000
            Assertion status system-wide:
               BackgroundTask                 0
               UserIsActive                   1
               PreventUserIdleDisplaySleep    0
               PreventUserIdleSystemSleep     1
               PreventSystemSleep             0
            Listed by owning process:
               pid 412(powerd): [0x0000123400098765] 00:12:34 UserIsActive named: "com.apple.iohideventsystem.queue.tickle"
               pid 9821(Google Chrome Helper (Renderer)): [0x0000567800012345] 01:05:10 PreventUserIdleSystemSleep named: "Playing video"
                   Details: Playing media stream
               pid 774(caffeinate): [0x0000abcd00010001] 00:01:02 PreventUserIdleDisplaySleep named: "caffeinate command-line tool"
            Kernel Assertions: 0x104=USB,MAGICWAKE
               id=501  level=255 0x4=USB creat=2026-11-28 08:00:00 description=com.apple.usb.externaldevice.00100000 owner=AppleUSBXHCI
            Idle sleep preventers: IODisplayWrangler
            """

        let report = PowerDiagnostics.parseAssertions(sample)
        #expect(report.systemFlags["PreventUserIdleSystemSleep"] == true)
        #expect(report.systemFlags["PreventUserIdleDisplaySleep"] == false)
        #expect(report.systemFlags["UserIsActive"] == true)
        #expect(report.assertions.count == 3)
        #expect(report.sleepBlockers.count == 2)

        let chrome = report.assertions[1]
        #expect(chrome.pid == 9821)
        #expect(chrome.processName == "Google Chrome Helper (Renderer)")
        #expect(chrome.assertionType == "PreventUserIdleSystemSleep")
        #expect(chrome.duration == "01:05:10")
        #expect(chrome.name == "Playing video")
        #expect(chrome.details == "Playing media stream")
        #expect(chrome.blocksSleep == true)

        #expect(report.assertions[0].blocksSleep == false)
        #expect(report.kernelAssertions.count == 1)
        #expect(report.kernelAssertions[0].description == "com.apple.usb.externaldevice.00100000")
        #expect(report.kernelAssertions[0].owner == "AppleUSBXHCI")
    }

    @Test func powerLogExtractsSleepWakeDarkWakeAndSkipsNoise() {
        let sample = """
            2026-11-28 09:14:22 +0800 Assertions          \tPID 123(powerd) Created InternalPreventSleep
            2026-11-28 09:14:22 +0800 Sleep               \tEntering Sleep state due to 'Idle Sleep':TCPKeepAlive=active Using Batt (Charge:84%) 3600 secs
            2026-11-28 10:14:22 +0800 DarkWake            \tDarkWake from Deep Idle [CDN] : due to SMC.OutboxNotEmpty/ Using BATT (Charge:83%) 45 secs
            2026-11-28 10:15:07 +0800 Wake Requests       \t[*process=powerd request=TCPKATurnOff]
            2026-11-28 10:15:07 +0800 Wake                \tWake from Deep Idle [CDNVA] : due to EC.LidOpen/Lid Open Using AC (Charge:83%)
            """

        let events = PowerDiagnostics.parseLog(sample, limit: 10)
        #expect(events.count == 3)

        #expect(events[0].kind == .wake)
        #expect(events[0].reason == "EC.LidOpen/Lid Open")
        #expect(events[0].powerSource == "AC")
        #expect(events[0].chargePercent == 83)
        #expect(events[0].durationSeconds == nil)

        #expect(events[1].kind == .darkWake)
        #expect(events[1].reason == "SMC.OutboxNotEmpty")
        #expect(events[1].powerSource == "Battery")
        #expect(events[1].chargePercent == 83)
        #expect(events[1].durationSeconds == 45)

        #expect(events[2].kind == .sleep)
        #expect(events[2].reason == "Idle Sleep")
        #expect(events[2].powerSource == "Battery")
        #expect(events[2].chargePercent == 84)
        #expect(events[2].durationSeconds == 3600)

        #expect(PowerDiagnostics.parseLog(sample, limit: 1).count == 1)
        #expect(PowerDiagnostics.parseLog(sample, limit: 0).isEmpty)
    }

    @Test func lsofPortsParsesEscapedNamesIPv6AndDeduplicates() {
        let sample = """
            p100
            cnode
            u501
            Lalice
            f20
            tIPv4
            PTCP
            n127.0.0.1:3000
            TST=LISTEN
            f21
            tIPv4
            PTCP
            n127.0.0.1:3000
            TST=LISTEN
            f22
            tIPv6
            PTCP
            n[::1]:5173
            TST=LISTEN
            p200
            cControl\\x20Center
            u0
            Lroot
            f12
            tIPv4
            PTCP
            n*:7000
            TST=LISTEN
            """

        let entries = PortsAndLocks.parsePorts(sample, defaultProtocol: "TCP", currentUID: 501, currentPID: 999)
        #expect(entries.count == 3)

        #expect(entries[0].pid == 100)
        #expect(entries[0].command == "node")
        #expect(entries[0].address == "127.0.0.1")
        #expect(entries[0].port == 3000)
        #expect(entries[0].canTerminate == true)

        #expect(entries[1].address == "::1")
        #expect(entries[1].port == 5173)

        #expect(entries[2].pid == 200)
        #expect(entries[2].command == "Control Center")
        #expect(entries[2].address == "*")
        #expect(entries[2].port == 7000)
        #expect(entries[2].canTerminate == false)
    }

    @Test func lsofFileLocksParsesEscapedPathsAndBlocksSelfTermination() {
        let sample = """
            p555
            cPreview
            u501
            Lalice
            f4r
            tREG
            n/Volumes/My\\x20Drive/Report.pdf
            p999
            cOpenToolbox
            u501
            Lalice
            f5r
            tREG
            n/Volumes/My\\x20Drive/Notes.txt
            """

        let locks = PortsAndLocks.parseFileLocks(sample, currentUID: 501, currentPID: 999)
        #expect(locks.count == 2)
        #expect(locks[0].command == "OpenToolbox")
        #expect(locks[0].canTerminate == false)
        #expect(locks[1].command == "Preview")
        #expect(locks[1].path == "/Volumes/My Drive/Report.pdf")
        #expect(locks[1].canTerminate == true)
    }

    @Test func lsofEndpointParsingAndUnescaping() {
        #expect(PortsAndLocks.parseEndpoint("*:8080")?.port == 8080)
        #expect(PortsAndLocks.parseEndpoint("[::1]:5432")?.address == "::1")
        #expect(PortsAndLocks.parseEndpoint("127.0.0.1:5353->127.0.0.1:9999")?.port == 5353)
        #expect(PortsAndLocks.parseEndpoint("*:*") == nil)
        #expect(PortsAndLocks.parseEndpoint("invalid") == nil)
        #expect(PortsAndLocks.unescapeLsof("Hello\\x20World") == "Hello World")
        #expect(PortsAndLocks.unescapeLsof("caf\\xc3\\xa9") == "café")
    }

    @Test func defaultAppsValidatesExtensionsAndURLSchemes() throws {
        #expect(try DefaultApps.normalizeExtension(".MD ") == "md")
        #expect(try DefaultApps.normalizeExtension("..tar") == "tar")
        #expect(try DefaultApps.normalizeExtension("c++") == "c++")
        #expect(throws: DefaultAppsError.self) { try DefaultApps.normalizeExtension("") }
        #expect(throws: DefaultAppsError.self) { try DefaultApps.normalizeExtension("a/b") }
        #expect(throws: DefaultAppsError.self) { try DefaultApps.normalizeExtension("bad ext") }

        #expect(try DefaultApps.normalizeScheme("HTTPS://example.com") == "https")
        #expect(try DefaultApps.normalizeScheme("mailto:") == "mailto")
        #expect(try DefaultApps.normalizeScheme("custom+app-1.0") == "custom+app-1.0")
        #expect(throws: DefaultAppsError.self) { try DefaultApps.normalizeScheme("123http") }
        #expect(throws: DefaultAppsError.self) { try DefaultApps.normalizeScheme("") }
        #expect(throws: DefaultAppsError.self) { try DefaultApps.normalizeScheme("bad scheme") }
    }

    @Test func appInspectorParsesArchitecturesCodesignSpctlPkgutilAndEntitlements() throws {
        let universal = try #require(AppInspector.parseArchitectures("x86_64 arm64\n"))
        #expect(universal.architectures == ["x86_64", "arm64"])
        #expect(universal.summary.contains("Universal"))

        let armOnly = try #require(AppInspector.parseArchitectures("arm64"))
        #expect(armOnly.summary.contains("Apple Silicon"))

        let signedOutput = """
            Executable=/Applications/Example.app/Contents/MacOS/Example
            Identifier=com.example.app
            Format=app bundle with Mach-O universal (x86_64 arm64)
            CodeDirectory v=20500 size=1024 flags=0x10000(runtime) hashes=12+7 location=embedded
            Signature size=8912
            Authority=Developer ID Application: Example Corp (TEAM123456)
            Authority=Developer ID Certification Authority
            Authority=Apple Root CA
            Timestamp=Nov 20, 2026 at 10:00:00
            TeamIdentifier=TEAM123456
            """
        let signed = AppInspector.parseCodesignDetails(signedOutput, exitStatus: 0)
        #expect(signed.kind == .signed)
        #expect(signed.identifier == "com.example.app")
        #expect(signed.teamIdentifier == "TEAM123456")
        #expect(signed.isHardenedRuntime == true)
        #expect(signed.authorities.count == 3)
        #expect(signed.timestamp == "Nov 20, 2026 at 10:00:00")

        let adHocOutput = """
            Identifier=com.example.local
            Format=app bundle with Mach-O universal
            CodeDirectory v=20400 size=512 flags=0x2(adhoc) hashes=4+2 location=embedded
            Signature=adhoc
            TeamIdentifier=not set
            """
        let adHoc = AppInspector.parseCodesignDetails(adHocOutput, exitStatus: 0)
        #expect(adHoc.kind == .adHoc)
        #expect(adHoc.teamIdentifier == nil)
        #expect(adHoc.isHardenedRuntime == false)

        let unsigned = AppInspector.parseCodesignDetails(
            "/tmp/foo: code object is not signed at all", exitStatus: 1
        )
        #expect(unsigned.kind == .unsigned)

        let accepted = AppInspector.parseSpctl(
            "/Applications/Example.app: accepted\nsource=Notarized Developer ID\norigin=Developer ID Application: Example Corp",
            exitStatus: 0
        )
        #expect(accepted.accepted == true)
        #expect(accepted.source == "Notarized Developer ID")
        #expect(accepted.origin == "Developer ID Application: Example Corp")

        let rejected = AppInspector.parseSpctl(
            "/Applications/Local.app: rejected\nsource=no usable signature",
            exitStatus: 3
        )
        #expect(rejected.accepted == false)
        #expect(rejected.source == "no usable signature")

        let pkgSigned = AppInspector.parsePkgutilSignature(
            """
            Package "Installer.pkg":
               Status: signed by a developer certificate issued by Apple for distribution
               Certificate Chain:
                1. Developer ID Installer: Example Corp (TEAM123456)
                2. Developer ID Certification Authority
                3. Apple Root CA
            """,
            exitStatus: 0
        )
        #expect(pkgSigned.kind == .signed)
        #expect(pkgSigned.isVerified == true)
        #expect(pkgSigned.authorities.count == 3)

        let entitlementsPlist = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>com.apple.security.app-sandbox</key>
                <true/>
                <key>com.apple.security.network.client</key>
                <false/>
                <key>com.apple.application-identifier</key>
                <string>TEAM123456.com.example.app</string>
            </dict>
            </plist>
            """.utf8)
        let parsedEnt = AppInspector.parseEntitlements(entitlementsPlist)
        #expect(parsedEnt.entries.count == 3)
        #expect(parsedEnt.entries[0] == EntitlementEntry(key: "com.apple.application-identifier", value: "TEAM123456.com.example.app"))
        #expect(parsedEnt.entries[1] == EntitlementEntry(key: "com.apple.security.app-sandbox", value: "true"))
        #expect(parsedEnt.entries[2] == EntitlementEntry(key: "com.apple.security.network.client", value: "false"))
    }

    @Test func diskVolumeManagerParsesUnmountedExternalPartitionsAndFiltersSystemOnes() throws {
        let plist: [String: Any] = [
            "AllDisksAndPartitions": [
                [
                    "DeviceIdentifier": "disk4",
                    "Partitions": [
                        [
                            "DeviceIdentifier": "disk4s1",
                            "Content": "EFI",
                            "VolumeName": "EFI",
                            "Size": 209_715_200,
                        ],
                        [
                            "DeviceIdentifier": "disk4s2",
                            "Content": "Microsoft Basic Data",
                            "VolumeName": "BackupUSB",
                            "VolumeUUID": "UUID-USB-1",
                            "Size": 64_000_000_000,
                        ],
                        [
                            "DeviceIdentifier": "disk4s3",
                            "Content": "Microsoft Basic Data",
                            "VolumeName": "AlreadyMounted",
                            "MountPoint": "/Volumes/AlreadyMounted",
                            "Size": 32_000_000_000,
                        ],
                        [
                            "DeviceIdentifier": "disk4s4",
                            "Content": "Apple_APFS",
                            "Size": 128_000_000_000,
                        ],
                    ],
                ],
                [
                    "DeviceIdentifier": "disk5",
                    "APFSVolumes": [
                        [
                            "DeviceIdentifier": "disk5s1",
                            "VolumeName": "ArchiveAPFS",
                            "VolumeUUID": "UUID-APFS-1",
                            "Size": 128_000_000_000,
                            "OSInternal": false,
                            "Roles": ["Data"],
                        ],
                        [
                            "DeviceIdentifier": "disk5s2",
                            "VolumeName": "Preboot",
                            "OSInternal": true,
                            "Roles": ["Preboot"],
                        ],
                        [
                            "DeviceIdentifier": "disk5s3",
                            "VolumeName": "MountedAPFS",
                            "MountPoint": "/Volumes/MountedAPFS",
                        ],
                    ],
                ],
            ],
        ]

        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let volumes = try DiskVolumeManager.parseUnmountedExternalVolumes(data)

        #expect(volumes.count == 2)
        #expect(volumes[0].deviceIdentifier == "disk5s1")
        #expect(volumes[0].name == "ArchiveAPFS")
        #expect(volumes[0].content == "APFS")
        #expect(volumes[1].deviceIdentifier == "disk4s2")
        #expect(volumes[1].name == "BackupUSB")

        #expect(DiskVolumeManager.isValidPartitionIdentifier("disk4s2") == true)
        #expect(DiskVolumeManager.isValidPartitionIdentifier("disk5s1s1") == true)
        #expect(DiskVolumeManager.isValidPartitionIdentifier("disk4") == false)
        #expect(DiskVolumeManager.isValidPartitionIdentifier("-force") == false)
        #expect(DiskVolumeManager.isValidPartitionIdentifier("disk4s2;rm") == false)
    }
}
