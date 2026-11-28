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

    @Test func powerLogExtractsSleepWakeDarkWakeAndBoundsRingBuffer() {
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
        #expect(events[0].powerSource == .ac)
        #expect(events[0].chargePercent == 83)
        #expect(events[0].durationSeconds == nil)

        #expect(events[1].kind == .darkWake)
        #expect(events[1].reason == "SMC.OutboxNotEmpty")
        #expect(events[1].powerSource == .battery)
        #expect(events[1].chargePercent == 83)
        #expect(events[1].durationSeconds == 45)

        #expect(events[2].kind == .sleep)
        #expect(events[2].reason == "Idle Sleep")
        #expect(events[2].powerSource == .battery)
        #expect(events[2].chargePercent == 84)
        #expect(events[2].durationSeconds == 3600)

        let capped = PowerDiagnostics.parseLog(sample, limit: 2)
        #expect(capped.map(\.kind) == [.wake, .darkWake])
        #expect(PowerDiagnostics.parseLog(sample, limit: 1).map(\.kind) == [.wake])
        #expect(PowerDiagnostics.parseLog(sample, limit: 0).isEmpty)
    }

    @Test func lsofPortsParsesEscapedNamesPreservesDualStackWildcardsAndRequiresIdentity() throws {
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
            tIPv4
            PTCP
            n*:8080
            TST=LISTEN
            f23
            tIPv6
            PTCP
            n*:8080
            TST=LISTEN
            f24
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

        let id100 = ProcessIdentity(pid: 100, uid: 501, startTime: ProcessStartTime(seconds: 1_700_000_000, microseconds: 42))
        let entries = PortsAndLocks.parsePorts(
            sample,
            defaultProtocol: "TCP",
            currentUID: 501,
            currentPID: 999,
            identityLookup: { $0 == 100 ? id100 : nil }
        )
        #expect(entries.count == 5)
        #expect(entries[0].port == 3000)
        #expect(entries[0].canTerminate == true)
        #expect(entries[0].processIdentity == id100)

        let dualStack = entries.filter { $0.port == 8080 }
        #expect(dualStack.count == 2)
        #expect(Set(dualStack.map(\.ipVersion)) == ["IPv4", "IPv6"])

        let ipv6Loopback = try #require(entries.first { $0.port == 5173 })
        #expect(ipv6Loopback.formattedEndpoint == "[::1]:5173")
        #expect(entries[0].formattedEndpoint == "127.0.0.1:3000")

        #expect(entries[4].command == "Control Center")
        #expect(entries[4].canTerminate == false)

        let withoutIdentity = PortsAndLocks.parsePorts(
            sample,
            defaultProtocol: "TCP",
            currentUID: 501,
            currentPID: 999,
            identityLookup: nil
        )
        #expect(withoutIdentity.allSatisfy { !$0.canTerminate })
    }

    @Test func lsofFileLocksParsesEscapedPathsAndBlocksSelfOrUnverifiedTermination() {
        let sample = """
            p555
            cPreview
            u501
            Lalice
            f4r
            tREG
            n/Volumes/My\\x20Drive/Report.pdf
            p666
            cTransient
            u501
            Lalice
            f4r
            tREG
            n/Volumes/My\\x20Drive/Temp.txt
            p999
            cOpenToolbox
            u501
            Lalice
            f5r
            tREG
            n/Volumes/My\\x20Drive/Notes.txt
            """

        let id555 = ProcessIdentity(pid: 555, uid: 501, startTime: ProcessStartTime(seconds: 100, microseconds: 1))
        let id666Before = ProcessIdentity(pid: 666, uid: 501, startTime: ProcessStartTime(seconds: 100, microseconds: 1))
        let id666After = ProcessIdentity(pid: 666, uid: 501, startTime: ProcessStartTime(seconds: 200, microseconds: 9))
        let lookup = PortsAndLocks.stableIdentityLookup(
            before: [555: id555, 666: id666Before],
            after: [555: id555, 666: id666After],
            uid: 501
        )

        let locks = PortsAndLocks.parseFileLocks(sample, currentUID: 501, currentPID: 999, identityLookup: lookup)
        #expect(locks.count == 3)
        #expect(locks.first(where: { $0.pid == 999 })?.canTerminate == false)
        #expect(locks.first(where: { $0.pid == 666 })?.canTerminate == false)

        let preview = locks.first(where: { $0.pid == 555 })
        #expect(preview?.path == "/Volumes/My Drive/Report.pdf")
        #expect(preview?.canTerminate == true)
    }

    @Test func terminateProcessVerifiesLiveIdentityBeforeSignaling() throws {
        let original = ProcessIdentity(pid: 555, uid: 501, startTime: ProcessStartTime(seconds: 100, microseconds: 10))
        let reused = ProcessIdentity(pid: 555, uid: 501, startTime: ProcessStartTime(seconds: 200, microseconds: 20))
        var signaledPIDs: [Int32] = []

        #expect(throws: PortsAndLocksError.processChanged(555)) {
            try PortsAndLocks.terminateProcess(
                original,
                currentUID: 501,
                currentPID: 999,
                liveLookup: { _ in reused },
                signal: { pid, _ in signaledPIDs.append(pid); return 0 }
            )
        }
        #expect(signaledPIDs.isEmpty)

        #expect(throws: PortsAndLocksError.processNotFound(555)) {
            try PortsAndLocks.terminateProcess(
                original,
                currentUID: 501,
                currentPID: 999,
                liveLookup: { _ in nil },
                signal: { pid, _ in signaledPIDs.append(pid); return 0 }
            )
        }
        #expect(signaledPIDs.isEmpty)

        let selfIdentity = ProcessIdentity(pid: 999, uid: 501, startTime: ProcessStartTime(seconds: 1, microseconds: 0))
        #expect(throws: PortsAndLocksError.protectedProcess(999)) {
            try PortsAndLocks.terminateProcess(
                selfIdentity,
                currentUID: 501,
                currentPID: 999,
                liveLookup: { _ in selfIdentity },
                signal: { pid, _ in signaledPIDs.append(pid); return 0 }
            )
        }
        #expect(signaledPIDs.isEmpty)

        try PortsAndLocks.terminateProcess(
            original,
            currentUID: 501,
            currentPID: 999,
            liveLookup: { _ in original },
            signal: { pid, _ in signaledPIDs.append(pid); return 0 }
        )
        #expect(signaledPIDs == [555])
    }

    @Test func lsofClassificationSeparatesCleanNoMatchFromErrorsAndPartialResults() throws {
        let cleanEmpty = try PortsAndLocks.classifyLsofOutput(status: 1, stdout: "", stderr: "")
        #expect(cleanEmpty == PortsAndLocks.LsofOutcome(stdout: "", warning: nil))

        #expect(throws: PortsAndLocksError.lsofFailed("lsof: WARNING: can't stat() /private/var/root")) {
            _ = try PortsAndLocks.classifyLsofOutput(
                status: 1,
                stdout: "",
                stderr: "lsof: WARNING: can't stat() /private/var/root\n"
            )
        }

        let partial = try PortsAndLocks.classifyLsofOutput(
            status: 1,
            stdout: "p100\ncnode\n",
            stderr: "lsof: WARNING: can't opendir /secret"
        )
        #expect(partial.stdout == "p100\ncnode\n")
        #expect(partial.warning == "lsof: WARNING: can't opendir /secret")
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
        #expect(DefaultAppTarget.urlScheme("http").displayLabel == "http://")
        #expect(DefaultAppTarget.urlScheme("mailto").displayLabel == "mailto:")
        #expect(DefaultAppTarget.urlScheme("tel").displayLabel == "tel:")
        #expect(DefaultAppTarget.urlScheme("magnet").displayLabel == "magnet:")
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

        let codesignReadError = AppInspector.parseCodesignDetails(
            "/tmp/foo: Permission denied", exitStatus: 1
        )
        #expect(codesignReadError.kind == .unavailable)
        #expect(codesignReadError.verificationDetail == "/tmp/foo: Permission denied")

        let pathContainsUnsignedPhrase = AppInspector.parseCodesignDetails(
            """
            Executable=/tmp/code object is not signed at all/Example
            Identifier=com.example.tricky
            Format=Mach-O thin (arm64)
            TeamIdentifier=TEAM123456
            """,
            exitStatus: 0
        )
        #expect(pathContainsUnsignedPhrase.kind == .signed)

        let accepted = AppInspector.parseSpctl(
            "/Applications/Example.app: accepted\nsource=Notarized Developer ID\norigin=Developer ID Application: Example Corp",
            exitStatus: 0
        )
        #expect(accepted.verdict == .accepted)
        #expect(accepted.source == "Notarized Developer ID")
        #expect(accepted.origin == "Developer ID Application: Example Corp")

        let rejected = AppInspector.parseSpctl(
            "/Applications/Local.app: rejected\nsource=no usable signature",
            exitStatus: 3
        )
        #expect(rejected.verdict == .rejected)
        #expect(rejected.source == "no usable signature")

        let spctlError = AppInspector.parseSpctl(
            "/Applications/Missing.app: No such file or directory",
            exitStatus: 1
        )
        #expect(spctlError.verdict == .error)

        let pkgNamedUnsigned = AppInspector.parsePkgutilSignature(
            """
            Package "Unsigned Tools.pkg":
               Status: signed by a developer certificate issued by Apple for distribution
               Notarization: trusted by the Apple notary service
               Signed with a trusted timestamp on: 2026-11-20 10:00:00 +0000
               Certificate Chain:
                1. Developer ID Installer: Example Corp (TEAM123456)
                   Expires: 2027-02-01 22:12:15 +0000
                   SHA256 Fingerprint:
                       AA BB CC DD EE FF
                   ------------------------------------------------------------------------
                2. Developer ID Certification Authority
                   Expires: 2027-02-01 22:12:15 +0000
                   SHA256 Fingerprint:
                       11 22 33 44 55 66
                   ------------------------------------------------------------------------
                3. Apple Root CA
                   Expires: 2035-02-09 21:40:36 +0000
                   SHA256 Fingerprint:
                       77 88 99 AA BB CC
            """,
            exitStatus: 0
        )
        #expect(pkgNamedUnsigned.kind == .signed)
        #expect(pkgNamedUnsigned.isVerified == true)
        #expect(pkgNamedUnsigned.isHardenedRuntime == nil)
        #expect(pkgNamedUnsigned.authorities == [
            "Developer ID Installer: Example Corp (TEAM123456)",
            "Developer ID Certification Authority",
            "Apple Root CA",
        ])

        let pkgReadError = AppInspector.parsePkgutilSignature(
            "Error: could not open package file",
            exitStatus: 1
        )
        #expect(pkgReadError.kind == .unavailable)
        #expect(pkgReadError.isVerified == nil)

        let pkgActuallyUnsigned = AppInspector.parsePkgutilSignature(
            """
            Package "Normal.pkg":
               Status: package is unsigned
            """,
            exitStatus: 1
        )
        #expect(pkgActuallyUnsigned.kind == .unsigned)

        let confirmedNone = AppInspector.classifyEntitlementsOutput(
            exitStatus: 0,
            stdout: Data(),
            stderr: Data("Executable=/Applications/Example.app/Contents/MacOS/Example\n".utf8)
        )
        #expect(confirmedNone.status == .loaded)
        #expect(confirmedNone.entries.isEmpty)

        let entPlist = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
            """.utf8)
        let confirmedPresent = AppInspector.classifyEntitlementsOutput(exitStatus: 0, stdout: entPlist, stderr: Data())
        #expect(confirmedPresent.status == .loaded)
        #expect(confirmedPresent.entries == [EntitlementEntry(key: "com.apple.security.app-sandbox", value: "true")])

        let failedCodesign = AppInspector.classifyEntitlementsOutput(
            exitStatus: 1,
            stdout: Data(),
            stderr: Data("codesign: permission denied\n".utf8)
        )
        #expect(failedCodesign.status == .unavailable("codesign: permission denied"))
        #expect(failedCodesign.entries.isEmpty)

        let malformedPlist = AppInspector.classifyEntitlementsOutput(
            exitStatus: 0,
            stdout: Data("not a plist".utf8),
            stderr: Data()
        )
        if case .unavailable = malformedPlist.status {
        } else {
            Issue.record("Expected .unavailable for malformed entitlements output")
        }
        #expect(pkgActuallyUnsigned.isVerified == nil)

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

    @Test func diskVolumeManagerRequiresVerifiableUUIDAndMountsByUUID() throws {
        let usbUUID = "1111AAAA-2222-3333-4444-555555555555"
        let apfsUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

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
                            "DiskUUID": usbUUID,
                            "Size": 64_000_000_000,
                        ],
                        [
                            "DeviceIdentifier": "disk4s3",
                            "Content": "Microsoft Basic Data",
                            "VolumeName": "NoUUIDStick",
                            "Size": 16_000_000_000,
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
                            "VolumeUUID": apfsUUID,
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
        let inventory = try DiskVolumeManager.parseAllInventoryUUIDs(data)

        #expect(volumes.count == 3)

        let apfs = try #require(volumes.first { $0.deviceIdentifier == "disk5s1" })
        #expect(apfs.canMount == true)
        #expect(try DiskVolumeManager.mountArguments(
            for: apfs, currentExternalUnmounted: volumes, allInventoryUUIDs: inventory
        ) == ["mount", apfsUUID])

        let usb = try #require(volumes.first { $0.deviceIdentifier == "disk4s2" })
        #expect(usb.canMount == true)
        #expect(try DiskVolumeManager.mountArguments(
            for: usb, currentExternalUnmounted: volumes, allInventoryUUIDs: inventory
        ) == ["mount", usbUUID])

        let lowercaseSelected = UnmountedVolume(
            deviceIdentifier: "disk4s2",
            name: "BackupUSB",
            sizeBytes: 64_000_000_000,
            content: "Microsoft Basic Data",
            uuid: usbUUID.lowercased()
        )
        #expect(try DiskVolumeManager.mountArguments(
            for: lowercaseSelected, currentExternalUnmounted: volumes, allInventoryUUIDs: inventory
        ) == ["mount", usbUUID])

        let noUUID = try #require(volumes.first { $0.deviceIdentifier == "disk4s3" })
        #expect(noUUID.canMount == false)

        let swappedNoUUID = UnmountedVolume(
            deviceIdentifier: "disk4s3", name: "DifferentUSB", sizeBytes: 8_000_000_000, content: "DOS_FAT_32", uuid: nil
        )
        #expect(throws: DiskVolumeError.missingVolumeIdentity("NoUUIDStick")) {
            _ = try DiskVolumeManager.mountArguments(
                for: noUUID, currentExternalUnmounted: [swappedNoUUID], allInventoryUUIDs: [:]
            )
        }

        let swappedDifferentUUID = UnmountedVolume(
            deviceIdentifier: "disk4s2",
            name: "BackupUSB",
            sizeBytes: 64_000_000_000,
            content: "Microsoft Basic Data",
            uuid: "99999999-8888-7777-6666-555555555555"
        )
        #expect(throws: DiskVolumeError.volumeChanged("BackupUSB")) {
            _ = try DiskVolumeManager.mountArguments(
                for: usb,
                currentExternalUnmounted: [swappedDifferentUUID],
                allInventoryUUIDs: ["99999999-8888-7777-6666-555555555555": ["disk4s2"]]
            )
        }

        let unfilteredWithInternalAndHiddenClones: [String: Any] = [
            "AllDisksAndPartitions": [
                [
                    "DeviceIdentifier": "disk0",
                    "Partitions": [
                        [
                            "DeviceIdentifier": "disk0s4",
                            "Content": "Microsoft Basic Data",
                            "VolumeName": "InternalClone",
                            "DiskUUID": usbUUID.lowercased(),
                        ],
                    ],
                ],
                [
                    "DeviceIdentifier": "disk3",
                    "APFSVolumes": [
                        [
                            "DeviceIdentifier": "disk3s9",
                            "VolumeName": "HiddenMountedClone",
                            "VolumeUUID": apfsUUID.lowercased(),
                            "MountPoint": "/System/Volumes/HiddenClone",
                        ],
                    ],
                ],
                [
                    "DeviceIdentifier": "disk4",
                    "Partitions": [
                        [
                            "DeviceIdentifier": "disk4s2",
                            "Content": "Microsoft Basic Data",
                            "VolumeName": "BackupUSB",
                            "DiskUUID": usbUUID,
                        ],
                    ],
                ],
                [
                    "DeviceIdentifier": "disk5",
                    "APFSVolumes": [
                        [
                            "DeviceIdentifier": "disk5s1",
                            "VolumeName": "ArchiveAPFS",
                            "VolumeUUID": apfsUUID,
                        ],
                    ],
                ],
            ],
        ]
        let unfilteredData = try PropertyListSerialization.data(
            fromPropertyList: unfilteredWithInternalAndHiddenClones, format: .xml, options: 0
        )
        let unfilteredInventory = try DiskVolumeManager.parseAllInventoryUUIDs(unfilteredData)
        #expect(unfilteredInventory[usbUUID] == ["disk0s4", "disk4s2"])
        #expect(unfilteredInventory[apfsUUID] == ["disk3s9", "disk5s1"])

        #expect(throws: DiskVolumeError.ambiguousVolumeIdentity("BackupUSB")) {
            _ = try DiskVolumeManager.mountArguments(
                for: usb,
                currentExternalUnmounted: [usb],
                allInventoryUUIDs: unfilteredInventory
            )
        }
        #expect(throws: DiskVolumeError.ambiguousVolumeIdentity("ArchiveAPFS")) {
            _ = try DiskVolumeManager.mountArguments(
                for: apfs,
                currentExternalUnmounted: [apfs],
                allInventoryUUIDs: unfilteredInventory
            )
        }
    }
}
