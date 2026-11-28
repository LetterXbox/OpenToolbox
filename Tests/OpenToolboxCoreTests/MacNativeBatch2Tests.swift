import Darwin
import Foundation
import Testing

@testable import OpenToolboxCore

@Suite("Mac native utilities Batch 2")
struct MacNativeBatch2Tests {
    @Test func localNetworkParsesDNSProxyAndValidatesBonjourTypes() throws {
        let dnsSample = """
            DNS configuration

            resolver #1
              search domain[0] : home.lan
              nameserver[0] : 192.168.1.1
              nameserver[1] : 1.1.1.1
              if_index : 14 (en0)
              flags    : Request A records
              order    : 200000

            DNS configuration (for scoped queries)

            resolver #1
              domain   : corp.internal
              nameserver[0] : 10.0.0.53
              if_index : 19 (utun4)
              flags    : Scoped, Request A records
            """
        let resolvers = LocalNetworkInspector.parseDNS(dnsSample)
        #expect(resolvers.count == 2)
        #expect(resolvers[0].section == "Standard")
        #expect(resolvers[0].nameservers == ["192.168.1.1", "1.1.1.1"])
        #expect(resolvers[0].searchDomains == ["home.lan"])
        #expect(resolvers[0].interfaceName == "en0")
        #expect(resolvers[0].order == 200_000)

        #expect(resolvers[1].section == "Scoped")
        #expect(resolvers[1].domain == "corp.internal")
        #expect(resolvers[1].interfaceName == "utun4")

        let proxySample = """
            <dictionary> {
              ExceptionsList : <array> {
                0 : *.local
                1 : 169.254/16
              }
              HTTPEnable : 1
              HTTPPort : 8080
              HTTPProxy : 127.0.0.1
              HTTPSEnable : 1
              HTTPSPort : 8443
              HTTPSProxy : 127.0.0.1
              ProxyAutoConfigEnable : 1
              ProxyAutoConfigURLString : http://proxy.local/proxy.pac
              SOCKSEnable : 0
            }
            """
        let proxy = LocalNetworkInspector.parseProxy(proxySample)
        #expect(proxy.hasActiveProxy == true)
        #expect(proxy.httpEnabled == true)
        #expect(proxy.httpHost == "127.0.0.1")
        #expect(proxy.httpPort == 8080)
        #expect(proxy.httpsEnabled == true)
        #expect(proxy.httpsPort == 8443)
        #expect(proxy.socksEnabled == false)
        #expect(proxy.autoConfigEnabled == true)
        #expect(proxy.autoConfigURL == "http://proxy.local/proxy.pac")
        #expect(proxy.exceptions == ["*.local", "169.254/16"])

        #expect(try LocalNetworkInspector.normalizeBonjourServiceType("_HTTP._TCP.") == "_http._tcp")
        #expect(try LocalNetworkInspector.normalizeBonjourServiceType("_sftp-ssh._tcp") == "_sftp-ssh._tcp")
        #expect(throws: LocalNetworkError.self) { try LocalNetworkInspector.normalizeBonjourServiceType("http._tcp") }
        #expect(throws: LocalNetworkError.self) { try LocalNetworkInspector.normalizeBonjourServiceType("_http._sctp") }
        #expect(throws: LocalNetworkError.self) { try LocalNetworkInspector.normalizeBonjourServiceType("_bad name._tcp") }
    }

    @Test func launchAgentsParsesPlistOverridesLiveStateAndValidatesDomain() async throws {
        let plistDict: [String: Any] = [
            "Label": "com.example.sync",
            "ProgramArguments": ["/usr/local/bin/sync", "--watch"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "StartInterval": 300,
            "Disabled": false,
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)

        let disabledOutput = """
            disabled services = {
                "com.example.sync" => disabled
                "com.example.other" => enabled
            }
            """
        let overrides = LaunchAgents.parsePrintDisabled(disabledOutput)
        #expect(overrides["com.example.sync"] == true)
        #expect(overrides["com.example.other"] == false)

        let listOutput = """
            PID\tStatus\tLabel
            4321\t0\tcom.example.sync
            -\t78\tcom.example.stopped
            """
        let live = LaunchAgents.parseLaunchctlList(listOutput)
        #expect(live["com.example.sync"] == LaunchctlProcessState(pid: 4321, lastExitStatus: 0))
        #expect(live["com.example.stopped"] == LaunchctlProcessState(pid: nil, lastExitStatus: 78))

        try await withTemporaryDirectory { directory in
            let userDir = directory.appending(path: "UserLaunchAgents", directoryHint: .isDirectory)
            let outsideDir = directory.appending(path: "Outside", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

            let userPlistURL = userDir.appending(path: "com.example.sync.plist")
            try plistData.write(to: userPlistURL)

            let entry = try #require(LaunchAgents.parsePlist(
                plistData,
                url: userPlistURL,
                domain: .userAgent,
                disabledOverrides: overrides,
                liveStates: live
            ))
            #expect(entry.label == "com.example.sync")
            #expect(entry.runAtLoad == true)
            #expect(entry.keepAlive == true)
            #expect(entry.startIntervalSeconds == 300)
            #expect(entry.isEffectivelyDisabled == true)
            #expect(entry.runningPID == 4321)
            #expect(entry.commandSummary == "/usr/local/bin/sync --watch")

            try LaunchAgents.verifyManageableUserAgent(entry, userDirectory: userDir)

            let systemEntry = try #require(LaunchAgents.parsePlist(plistData, url: userPlistURL, domain: .systemDaemon))
            #expect(throws: LaunchAgentsError.readOnlyDomain("com.example.sync")) {
                try LaunchAgents.verifyManageableUserAgent(systemEntry, userDirectory: userDir)
            }

            let outsidePlist = outsideDir.appending(path: "outside.plist")
            try plistData.write(to: outsidePlist)
            let outsideEntry = try #require(LaunchAgents.parsePlist(plistData, url: outsidePlist, domain: .userAgent))
            #expect(throws: LaunchAgentsError.plistNotInUserDomain(outsideEntry.plistURL.path)) {
                try LaunchAgents.verifyManageableUserAgent(outsideEntry, userDirectory: userDir)
            }

            let tamperedDict: [String: Any] = ["Label": "com.example.changed"]
            let tamperedData = try PropertyListSerialization.data(fromPropertyList: tamperedDict, format: .xml, options: 0)
            try tamperedData.write(to: userPlistURL)
            #expect(throws: LaunchAgentsError.plistChanged("com.example.sync")) {
                try LaunchAgents.verifyManageableUserAgent(entry, userDirectory: userDir)
            }
        }

        #expect(LaunchAgents.isValidLabel("com.example.agent_1") == true)
        #expect(LaunchAgents.isValidLabel("-bad") == false)
        #expect(LaunchAgents.isValidLabel("bad label") == false)
    }

    @Test func fileMetadataInspectsRemovesXattrsTogglesFlagsAndCleansDSStoresSafely() async throws {
        try await withTemporaryDirectory { directory in
            let sampleFile = directory.appending(path: "doc.txt")
            try Data("hello".utf8).write(to: sampleFile)

            let whereFroms = try PropertyListSerialization.data(
                fromPropertyList: ["https://example.com/file.pdf"],
                format: .binary,
                options: 0
            )
            let noteData = Data("custom note".utf8)
            try setAttr(name: "com.apple.metadata:kMDItemWhereFroms", value: whereFroms, at: sampleFile)
            try setAttr(name: "com.example.note", value: noteData, at: sampleFile)

            let inspection = try FileMetadataTool.inspect(at: sampleFile)
            #expect(inspection.attributes.count == 2)
            let whereItem = try #require(inspection.attributes.first { $0.name == "com.apple.metadata:kMDItemWhereFroms" })
            #expect(whereItem.preview == "https://example.com/file.pdf")

            try FileMetadataTool.removeAttribute(named: "com.example.note", matching: inspection)
            let afterRemove = try FileMetadataTool.inspect(at: sampleFile)
            #expect(afterRemove.attributes.map(\.name) == ["com.apple.metadata:kMDItemWhereFroms"])

            let updatedWhere = try PropertyListSerialization.data(
                fromPropertyList: ["https://changed.example/other.pdf"],
                format: .binary,
                options: 0
            )
            try setAttr(name: "com.apple.metadata:kMDItemWhereFroms", value: updatedWhere, at: sampleFile)
            #expect(throws: FileMetadataError.attributeChanged("com.apple.metadata:kMDItemWhereFroms")) {
                try FileMetadataTool.removeAttribute(named: "com.apple.metadata:kMDItemWhereFroms", matching: inspection)
            }

            let fresh = try FileMetadataTool.inspect(at: sampleFile)
            let hiddenFlags = try FileMetadataTool.setHidden(true, matching: fresh)
            #expect(hiddenFlags.isHidden == true)
            let clearedFlags = try FileMetadataTool.setHidden(false, matching: fresh)
            #expect(clearedFlags.isHidden == false)

            #expect(throws: FileMetadataError.protectedDirectory("/")) {
                _ = try FileMetadataTool.validateCleanupRoot(URL(fileURLWithPath: "/"))
            }
            #expect(throws: FileMetadataError.protectedDirectory("/System")) {
                _ = try FileMetadataTool.validateCleanupRoot(URL(fileURLWithPath: "/System"))
            }

            let usbFolder = directory.appending(path: "USBDrive", directoryHint: .isDirectory)
            let subFolder = usbFolder.appending(path: "Photos", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
            let ds1 = usbFolder.appending(path: ".DS_Store")
            let ds2 = subFolder.appending(path: ".DS_Store")
            let appleDouble = subFolder.appending(path: "._IMG_001.JPG")
            let normal = subFolder.appending(path: "IMG_001.JPG")
            try Data("ds1".utf8).write(to: ds1)
            try Data("ds2".utf8).write(to: ds2)
            try Data("ad".utf8).write(to: appleDouble)
            try Data("img".utf8).write(to: normal)

            let scan = try FileMetadataTool.scanCleanupFolder(at: usbFolder)
            #expect(scan.dsStoreFiles.count == 2)
            #expect(scan.appleDoubleFiles.count == 1)

            try FileManager.default.removeItem(at: ds2)
            try Data("replaced".utf8).write(to: ds2)

            let outcome = FileMetadataTool.removeDSStoreFiles(from: scan)
            #expect(outcome.removed == 1)
            #expect(outcome.failed == 1)
            #expect(!FileManager.default.fileExists(atPath: ds1.path))
            #expect(FileManager.default.fileExists(atPath: ds2.path))
            #expect(FileManager.default.fileExists(atPath: normal.path))
        }
    }

    private func setAttr(name: String, value: Data, at url: URL) throws {
        let rc = value.withUnsafeBytes {
            setxattr(url.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        try #require(rc == 0)
    }

    @Test func packageInspectorParsesPackageInfoLsbomAndReceipts() throws {
        let xml = Data("""
            <?xml version="1.0" encoding="utf-8"?>
            <pkg-info identifier="com.example.tool" version="2.4.1" install-location="/usr/local">
                <payload numberOfFiles="42" installKBytes="1024"/>
            </pkg-info>
            """.utf8)
        let parsed = try #require(PackageInspector.parsePackageInfoXML(xml))
        #expect(parsed.identifier == "com.example.tool")
        #expect(parsed.version == "2.4.1")
        #expect(parsed.installLocation == "/usr/local")
        #expect(parsed.payloadFileCount == 42)
        #expect(parsed.payloadKB == 1024)

        let bomOutput = """
            .
            ./bin
            ./bin/example
            ./share/man/man1/example.1
            """
        #expect(PackageInspector.parseLsbomOutput(bomOutput) == [
            "bin",
            "bin/example",
            "share/man/man1/example.1",
        ])

        let receiptPlist = try PropertyListSerialization.data(
            fromPropertyList: [
                "pkg-version": "1.2.3",
                "volume": "/",
                "install-location": "Applications",
                "install-time": 1_700_000_000,
            ] as [String: Any],
            format: .xml,
            options: 0
        )
        let receipt = PackageInspector.parseInstalledReceipt(
            packageID: "com.example.app",
            infoPlist: receiptPlist,
            filesOutput: "Example.app\nExample.app/Contents/Info.plist\n"
        )
        #expect(receipt.version == "1.2.3")
        #expect(receipt.installLocation == "Applications")
        #expect(receipt.files.count == 2)

        #expect(PackageInspector.isValidReceiptID("com.apple.pkg.CLTools") == true)
        #expect(PackageInspector.isValidReceiptID("-flag") == false)
        #expect(PackageInspector.isValidReceiptID("bad/id") == false)
    }

    @Test func diskImageCreatorSanitizesVolumeNameAndKeepsPassphraseOutOfArguments() throws {
        #expect(try DiskImageCreator.sanitizedVolumeName(" My/Backup:2026 ") == "My-Backup-2026")
        #expect(throws: DiskImageError.emptyVolumeName) { try DiskImageCreator.sanitizedVolumeName("   ") }
        #expect(throws: DiskImageError.emptyVolumeName) { try DiskImageCreator.sanitizedVolumeName("..") }

        let args = DiskImageCreator.buildArguments(
            sourceFolder: URL(fileURLWithPath: "/tmp/src"),
            volumeName: "Backup",
            format: .compressed,
            encrypted: true,
            destination: URL(fileURLWithPath: "/tmp/Backup.dmg")
        )
        #expect(args == [
            "create", "-volname", "Backup", "-srcfolder", "/tmp/src",
            "-format", "UDZO", "-encryption", "AES-256", "-stdinpass", "/tmp/Backup.dmg",
        ])

        let stdin = try #require(try DiskImageCreator.stdinPayload(passphrase: "s3cret!"))
        #expect(stdin == Data("s3cret!".utf8) + Data([0]))
        #expect(try DiskImageCreator.stdinPayload(passphrase: nil) == nil)
        #expect(throws: DiskImageError.emptyPassphrase) { _ = try DiskImageCreator.stdinPayload(passphrase: "") }
        #expect(throws: DiskImageError.passphraseContainsNull) {
            _ = try DiskImageCreator.stdinPayload(passphrase: "a\0b")
        }
    }

    @Test func plistToolConvertsBinaryXMLAndJSONWithDatesAndData() async throws {
        let original: [String: Any] = [
            "name": "OpenToolbox",
            "enabled": true,
            "count": 42,
            "created": Date(timeIntervalSince1970: 1_700_000_000),
            "blob": Data([0xDE, 0xAD, 0xBE, 0xEF]),
        ]
        let binaryPlist = try PropertyListSerialization.data(fromPropertyList: original, format: .binary, options: 0)

        let fromBinary = try PlistTool.convert(binaryPlist)
        #expect(fromBinary.detectedFormat == .binary)
        #expect(fromBinary.xmlString.contains("<key>name</key>"))
        #expect(fromBinary.jsonString.contains("\"name\" : \"OpenToolbox\""))
        #expect(fromBinary.jsonString.contains("3q2+7w=="))

        let fromJSON = try PlistTool.convert(Data(#"{"key":"value","drop":null,"items":[1,null,2]}"#.utf8))
        #expect(fromJSON.detectedFormat == .json)
        #expect(fromJSON.xmlString.contains("<string>value</string>"))
        #expect(!fromJSON.xmlString.contains("<key>drop</key>"))

        try await withTemporaryDirectory { directory in
            let output = OutputDirectory(baseDirectory: directory)
            let exported = try PlistTool.export(fromBinary, as: .binary, preferredBaseName: "Sample", output: output)
            #expect(exported.lastPathComponent == "Sample.plist")
            let reread = try PlistTool.convert(try Data(contentsOf: exported))
            #expect(reread.detectedFormat == .binary)
        }
    }

    @Test func clipboardInspectorFormatsTextBinaryPlistHexAndTruncation() throws {
        let textPreview = ClipboardInspector.buildPreview(for: Data("Hello, macOS!".utf8), isImage: false)
        #expect(textPreview.text == "Hello, macOS!")
        #expect(textPreview.truncated == false)

        let bplist = try PropertyListSerialization.data(
            fromPropertyList: ["hello": "world"], format: .binary, options: 0
        )
        let plistPreview = ClipboardInspector.buildPreview(for: bplist, isImage: false)
        #expect(plistPreview.text?.contains("<key>hello</key>") == true)

        let rawBinary = Data([0x00, 0x01, 0xFF, 0xFE, 0x41, 0x42])
        let binPreview = ClipboardInspector.buildPreview(for: rawBinary, isImage: false)
        #expect(binPreview.text == nil)
        #expect(binPreview.hex.contains("00 01 ff fe 41 42"))
        #expect(binPreview.hex.contains("....AB"))

        let imagePreview = ClipboardInspector.buildPreview(for: Data("not text".utf8), isImage: true)
        #expect(imagePreview.text == nil)

        let hugeText = Data(repeating: UInt8(ascii: "A"), count: ClipboardInspector.maxTextPreviewBytes + 100)
        let hugePreview = ClipboardInspector.buildPreview(for: hugeText, isImage: false)
        #expect(hugePreview.truncated == true)
    }
}
