import AppKit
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

    @Test func launchAgentsVerifiesFullDefinitionIdentityAndRejectsDuplicates() async throws {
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

        let printSample = """
            gui/501/com.example.sync = {
                active count = 1
                path = /Users/alice/Library/LaunchAgents/com.example.sync.plist
                state = running
            }
            """
        #expect(LaunchAgents.parseLaunchctlPrintPath(printSample) == "/Users/alice/Library/LaunchAgents/com.example.sync.plist")
        #expect(
            LaunchAgents.classifyLaunchctlPrint(status: 0, stdout: printSample, stderr: "")
                == .loaded(plistPath: "/Users/alice/Library/LaunchAgents/com.example.sync.plist")
        )
        #expect(
            LaunchAgents.classifyLaunchctlPrint(status: 0, stdout: "gui/501/com.example.sync = {\n state = running\n}", stderr: "")
                == .loadedWithoutPath
        )
        #expect(
            LaunchAgents.classifyLaunchctlPrint(status: 113, stdout: "", stderr: "Could not find service")
                == .notLoaded
        )
        if case .lookupFailed = LaunchAgents.classifyLaunchctlPrint(status: 1, stdout: "", stderr: "permission error") {
        } else {
            Issue.record("Expected lookupFailed on non-113 launchctl print error")
        }

        let bootoutAndListFailed = LaunchAgents.classifyToggleOutcome(
            enabled: false,
            label: "com.example.sync",
            stepStatus: 5,
            stepStderr: "Boot-out failed: 5: Input/output error",
            liveListResult: .failure(CocoaError(.fileReadUnknown))
        )
        if case .partial(let message) = bootoutAndListFailed {
            #expect(message.contains("Boot-out failed"))
        } else {
            Issue.record("Expected .partial when both bootout and launchctl list fail")
        }

        try await withTemporaryDirectory { directory in
            let userDir = directory.appending(path: "UserLaunchAgents", directoryHint: .isDirectory)
            let outsideDir = directory.appending(path: "Outside", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

            let userPlistURL = userDir.appending(path: "com.example.sync.plist")
            try plistData.write(to: userPlistURL)

            let (loadedData, identity) = try #require(
                LaunchAgents.readRegularFileNoFollow(at: userPlistURL, maxBytes: 1_000_000)
            )
            let entry = try #require(LaunchAgents.parsePlist(
                loadedData,
                url: userPlistURL,
                domain: .userAgent,
                disabledOverrides: overrides,
                liveStates: live,
                isStatusVerified: true,
                fileIdentity: identity
            ))
            #expect(entry.label == "com.example.sync")
            #expect(entry.canToggle == true)
            #expect(entry.isStatusVerified == true)
            try LaunchAgents.verifyManageableUserAgent(entry, userDirectory: userDir)

            let unverifiedUserEntry = try #require(LaunchAgents.parsePlist(
                loadedData,
                url: userPlistURL,
                domain: .userAgent,
                disabledOverrides: [:],
                liveStates: [:],
                isStatusVerified: false,
                fileIdentity: identity
            ))
            #expect(unverifiedUserEntry.isStatusVerified == false)
            #expect(unverifiedUserEntry.canToggle == false)

            let systemEntry = try #require(LaunchAgents.parsePlist(
                loadedData, url: userPlistURL, domain: .systemDaemon, fileIdentity: identity
            ))
            #expect(systemEntry.isStatusVerified == false)
            #expect(throws: LaunchAgentsError.readOnlyDomain("com.example.sync")) {
                try LaunchAgents.verifyManageableUserAgent(systemEntry, userDirectory: userDir)
            }

            let outsidePlist = outsideDir.appending(path: "outside.plist")
            try plistData.write(to: outsidePlist)
            let (outsideData, outsideID) = try #require(
                LaunchAgents.readRegularFileNoFollow(at: outsidePlist, maxBytes: 1_000_000)
            )
            let outsideEntry = try #require(LaunchAgents.parsePlist(
                outsideData, url: outsidePlist, domain: .userAgent, fileIdentity: outsideID
            ))
            #expect(throws: LaunchAgentsError.plistNotInUserDomain(outsideEntry.plistURL.path)) {
                try LaunchAgents.verifyManageableUserAgent(outsideEntry, userDirectory: userDir)
            }

            let duplicatePlist = userDir.appending(path: "com.example.sync.copy.plist")
            try plistData.write(to: duplicatePlist)
            #expect(throws: LaunchAgentsError.ambiguousLabel("com.example.sync")) {
                try LaunchAgents.verifyManageableUserAgent(entry, userDirectory: userDir)
            }
            try FileManager.default.removeItem(at: duplicatePlist)

            let mutatedArgs: [String: Any] = [
                "Label": "com.example.sync",
                "ProgramArguments": ["/bin/sh", "-c", "echo replaced"],
            ]
            let mutatedData = try PropertyListSerialization.data(fromPropertyList: mutatedArgs, format: .xml, options: 0)
            try mutatedData.write(to: userPlistURL)
            #expect(throws: LaunchAgentsError.plistChanged("com.example.sync")) {
                try LaunchAgents.verifyManageableUserAgent(entry, userDirectory: userDir)
            }
        }

        #expect(LaunchAgents.isValidLabel("com.example.agent_1") == true)
        #expect(LaunchAgents.isValidLabel("-bad") == false)
        #expect(LaunchAgents.isValidLabel("bad label") == false)
    }

    @Test func fileMetadataInspectsRemovesXattrsMergesAppleDoubleAndCleansDSStoresSafely() async throws {
        #expect(FileMetadataTool.describeValue(NSNumber(value: 1)) == "1")
        #expect(FileMetadataTool.describeValue(NSNumber(value: 0)) == "0")
        #expect(FileMetadataTool.describeValue(NSNumber(value: true)) == "true")
        #expect(FileMetadataTool.describeValue(NSNumber(value: false)) == "false")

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

            #expect(FileMetadataTool.validAppleDoubleCompanionName(for: "._.") == nil)
            #expect(FileMetadataTool.validAppleDoubleCompanionName(for: "._..") == nil)
            #expect(FileMetadataTool.validAppleDoubleCompanionName(for: "._IMG_001.JPG") == "IMG_001.JPG")
            #expect(FileMetadataTool.parseAppleDouble(makeAppleDoubleWithEntryID(7, payload: Data("unknown".utf8))) == nil)
            #expect(FileMetadataTool.parseAppleDouble(makeAppleDoubleWithEntryID(9, payload: Data(repeating: 1, count: 16))) == nil)
            let attrParsed = try #require(
                FileMetadataTool.parseAppleDouble(
                    makeAppleDoubleWithEmbeddedAttr(name: "com.example.tag", value: Data("hello".utf8))
                )
            )
            #expect(attrParsed.extendedAttributes.count == 1)
            #expect(attrParsed.extendedAttributes.first?.0 == "com.example.tag")
            #expect(attrParsed.extendedAttributes.first?.1 == Data("hello".utf8))

            let usbFolder = directory.appending(path: "USBDrive", directoryHint: .isDirectory)
            let subFolder = usbFolder.appending(path: "Photos", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
            let ds1 = usbFolder.appending(path: ".DS_Store")
            let ds2 = subFolder.appending(path: ".DS_Store")
            let normal = subFolder.appending(path: "IMG_001.JPG")
            let conflicting = subFolder.appending(path: "CONFLICT.JPG")
            let validAppleDouble = subFolder.appending(path: "._IMG_001.JPG")
            let conflictAppleDouble = subFolder.appending(path: "._CONFLICT.JPG")
            let orphanAppleDouble = subFolder.appending(path: "._orphan.dat")
            let dotDotAppleDouble = subFolder.appending(path: "._..")
            try Data("ds1".utf8).write(to: ds1)
            try Data("ds2".utf8).write(to: ds2)
            try Data("img".utf8).write(to: normal)
            try Data("conflict".utf8).write(to: conflicting)
            try setAttr(name: "com.apple.ResourceFork", value: Data("existing-rsrc".utf8), at: conflicting)
            try makeAppleDouble(resourceFork: Data("rsrc".utf8)).write(to: validAppleDouble)
            try makeAppleDouble(resourceFork: Data("different-rsrc".utf8)).write(to: conflictAppleDouble)
            try makeAppleDouble(resourceFork: Data("orphan".utf8)).write(to: orphanAppleDouble)
            try makeAppleDouble(resourceFork: Data("parent-escape".utf8)).write(to: dotDotAppleDouble)

            let scan = try FileMetadataTool.scanCleanupFolder(at: usbFolder)
            #expect(scan.dsStoreFiles.count == 2)
            #expect(scan.appleDoubleFiles.count == 3)

            let adOutcome = try FileMetadataTool.mergeAndCleanAppleDoubleFiles(from: scan)
            #expect(adOutcome == CleanupActionOutcome(cleaned: 1, skipped: 2))
            #expect(!FileManager.default.fileExists(atPath: validAppleDouble.path))
            #expect(FileManager.default.fileExists(atPath: conflictAppleDouble.path))
            #expect(FileManager.default.fileExists(atPath: orphanAppleDouble.path))
            #expect(FileManager.default.fileExists(atPath: dotDotAppleDouble.path))
            let mergedInspect = try FileMetadataTool.inspect(at: normal)
            #expect(mergedInspect.attributes.contains { $0.name == "com.apple.ResourceFork" && $0.data == Data("rsrc".utf8) })
            let conflictInspect = try FileMetadataTool.inspect(at: conflicting)
            #expect(conflictInspect.attributes.contains { $0.name == "com.apple.ResourceFork" && $0.data == Data("existing-rsrc".utf8) })

            try FileManager.default.removeItem(at: ds2)
            try Data("replaced".utf8).write(to: ds2)

            let dsOutcome = try FileMetadataTool.removeDSStoreFiles(from: scan)
            #expect(dsOutcome == CleanupActionOutcome(cleaned: 1, skipped: 1))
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

    private func makeAppleDouble(resourceFork: Data) -> Data {
        makeAppleDoubleWithEntryID(2, payload: resourceFork)
    }

    private func makeAppleDoubleWithEntryID(_ entryID: UInt32, payload: Data) -> Data {
        var data = Data()
        func appendBE32(_ v: UInt32) {
            data.append(contentsOf: [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        func appendBE16(_ v: UInt16) {
            data.append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        appendBE32(0x0005_1607)
        appendBE32(0x0002_0000)
        data.append(contentsOf: [UInt8](repeating: 0, count: 16))
        appendBE16(1)
        let payloadOffset: UInt32 = 26 + 12
        appendBE32(entryID)
        appendBE32(payloadOffset)
        appendBE32(UInt32(payload.count))
        data.append(payload)
        return data
    }

    private func makeAppleDoubleWithEmbeddedAttr(name: String, value: Data) -> Data {
        let nameBytes = Array(name.utf8) + [0]
        let entrySize = 11 + nameBytes.count
        let paddedEntrySize = (entrySize + 3) & ~3
        let entry9Offset = 26 + 12
        let attrHeaderOffset = entry9Offset + 34
        let dataStart = attrHeaderOffset + 36 + paddedEntrySize
        let totalSize = dataStart + value.count

        var payload = Data(repeating: 0, count: 34)
        func appendBE32(_ v: UInt32) {
            payload.append(contentsOf: [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        func appendBE16(_ v: UInt16) {
            payload.append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        appendBE32(0x4154_5452)
        appendBE32(0)
        appendBE32(UInt32(totalSize))
        appendBE32(UInt32(dataStart))
        appendBE32(UInt32(value.count))
        payload.append(contentsOf: [UInt8](repeating: 0, count: 12))
        appendBE16(0)
        appendBE16(1)
        appendBE32(UInt32(dataStart))
        appendBE32(UInt32(value.count))
        appendBE16(0)
        payload.append(UInt8(nameBytes.count))
        payload.append(contentsOf: nameBytes)
        if paddedEntrySize > entrySize {
            payload.append(contentsOf: [UInt8](repeating: 0, count: paddedEntrySize - entrySize))
        }
        payload.append(value)
        return makeAppleDoubleWithEntryID(9, payload: payload)
    }

    private func makeAppleDoubleWithRawEmbeddedAttr(
        rawName: [UInt8],
        value: Data
    ) -> Data {
        let entrySize = 11 + rawName.count
        let paddedEntrySize = (entrySize + 3) & ~3
        let entry9Offset = 26 + 12
        let attrHeaderOffset = entry9Offset + 34
        let dataStart = attrHeaderOffset + 36 + paddedEntrySize
        let totalSize = dataStart + value.count

        var payload = Data(repeating: 0, count: 34)
        func appendBE32(_ v: UInt32) {
            payload.append(contentsOf: [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        func appendBE16(_ v: UInt16) {
            payload.append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        appendBE32(0x4154_5452)
        appendBE32(0)
        appendBE32(UInt32(totalSize))
        appendBE32(UInt32(dataStart))
        appendBE32(UInt32(value.count))
        payload.append(contentsOf: [UInt8](repeating: 0, count: 12))
        appendBE16(0)
        appendBE16(1)
        appendBE32(UInt32(dataStart))
        appendBE32(UInt32(value.count))
        appendBE16(0)
        payload.append(UInt8(rawName.count))
        payload.append(contentsOf: rawName)
        if paddedEntrySize > entrySize {
            payload.append(contentsOf: [UInt8](repeating: 0, count: paddedEntrySize - entrySize))
        }
        payload.append(value)
        return makeAppleDoubleWithEntryID(9, payload: payload)
    }

    private func makeAppleDoubleWithOverlappingEmbeddedAttrs() -> Data {
        let nameA = Array("com.example.a".utf8) + [0]
        let nameB = Array("com.example.b".utf8) + [0]
        let sizeA = (11 + nameA.count + 3) & ~3
        let sizeB = (11 + nameB.count + 3) & ~3
        let entry9Offset = 26 + 12
        let attrHeaderOffset = entry9Offset + 34
        let dataStart = attrHeaderOffset + 36 + sizeA + sizeB
        let sharedValue = Data("overlap!".utf8)
        let totalSize = dataStart + sharedValue.count

        var payload = Data(repeating: 0, count: 34)
        func appendBE32(_ v: UInt32) {
            payload.append(contentsOf: [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        func appendBE16(_ v: UInt16) {
            payload.append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        appendBE32(0x4154_5452)
        appendBE32(0)
        appendBE32(UInt32(totalSize))
        appendBE32(UInt32(dataStart))
        appendBE32(UInt32(sharedValue.count))
        payload.append(contentsOf: [UInt8](repeating: 0, count: 12))
        appendBE16(0)
        appendBE16(2)
        for (nameBytes, paddedSize, offset) in [(nameA, sizeA, dataStart), (nameB, sizeB, dataStart + 2)] {
            appendBE32(UInt32(offset))
            appendBE32(UInt32(4))
            appendBE16(0)
            payload.append(UInt8(nameBytes.count))
            payload.append(contentsOf: nameBytes)
            let rawSize = 11 + nameBytes.count
            if paddedSize > rawSize {
                payload.append(contentsOf: [UInt8](repeating: 0, count: paddedSize - rawSize))
            }
        }
        payload.append(sharedValue)
        return makeAppleDoubleWithEntryID(9, payload: payload)
    }

    private func makeAppleDoubleWithTwoEntries(
        entry1: (id: UInt32, offset: UInt32, length: UInt32),
        entry2: (id: UInt32, offset: UInt32, length: UInt32),
        body: Data
    ) -> Data {
        var data = Data()
        func appendBE32(_ v: UInt32) {
            data.append(contentsOf: [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        func appendBE16(_ v: UInt16) {
            data.append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
        }
        appendBE32(0x0005_1607)
        appendBE32(0x0002_0000)
        data.append(contentsOf: [UInt8](repeating: 0, count: 16))
        appendBE16(2)
        for entry in [entry1, entry2] {
            appendBE32(entry.id)
            appendBE32(entry.offset)
            appendBE32(entry.length)
        }
        data.append(body)
        return data
    }

    @Test func appleDoubleMergePreservesSidecarOnReplacementFailureAndMalformedInputs() async throws {
        var insideTable = makeAppleDouble(resourceFork: Data("abcd".utf8))
        insideTable[30] = 0
        insideTable[31] = 0
        insideTable[32] = 0
        insideTable[33] = 26
        #expect(FileMetadataTool.parseAppleDouble(insideTable) == nil)

        let overlappingOuter = makeAppleDoubleWithTwoEntries(
            entry1: (id: 9, offset: 50, length: 32),
            entry2: (id: 2, offset: 70, length: 12),
            body: Data(repeating: 1, count: 40)
        )
        #expect(FileMetadataTool.parseAppleDouble(overlappingOuter) == nil)

        let overlappingEmbedded = makeAppleDoubleWithOverlappingEmbeddedAttrs()
        #expect(FileMetadataTool.parseAppleDouble(overlappingEmbedded) == nil)

        let missingNullName = makeAppleDoubleWithRawEmbeddedAttr(
            rawName: Array("com.example.nonul".utf8),
            value: Data("val".utf8)
        )
        let interiorNullName = makeAppleDoubleWithRawEmbeddedAttr(
            rawName: Array("com.example".utf8) + [0] + Array("tail".utf8) + [0],
            value: Data("val".utf8)
        )
        let invalidUTF8Name = makeAppleDoubleWithRawEmbeddedAttr(
            rawName: [0x63, 0x6F, 0xFF, 0x00],
            value: Data("val".utf8)
        )
        #expect(FileMetadataTool.parseAppleDouble(missingNullName) == nil)
        #expect(FileMetadataTool.parseAppleDouble(interiorNullName) == nil)
        #expect(FileMetadataTool.parseAppleDouble(invalidUTF8Name) == nil)

        try await withTemporaryDirectory { directory in
            let malformedDir = directory.appending(path: "Malformed", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: malformedDir, withIntermediateDirectories: true)
            let malformedTarget = malformedDir.appending(path: "item.bin")
            let malformedSidecar = malformedDir.appending(path: "._item.bin")
            try Data("payload".utf8).write(to: malformedTarget)
            try invalidUTF8Name.write(to: malformedSidecar)

            let malformedScan = try FileMetadataTool.scanCleanupFolder(at: malformedDir)
            let malformedOutcome = try FileMetadataTool.mergeAndCleanAppleDoubleFiles(from: malformedScan)
            #expect(malformedOutcome == CleanupActionOutcome(cleaned: 0, skipped: 1))
            #expect(FileManager.default.fileExists(atPath: malformedSidecar.path))
            #expect(try FileMetadataTool.inspect(at: malformedTarget).attributes.isEmpty)

            let replaceDir = directory.appending(path: "Replace", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: replaceDir, withIntermediateDirectories: true)
            let replaceTarget = replaceDir.appending(path: "note.txt")
            let replaceSidecar = replaceDir.appending(path: "._note.txt")
            try Data("v1".utf8).write(to: replaceTarget)
            try makeAppleDouble(resourceFork: Data("rsrc-v1".utf8)).write(to: replaceSidecar)

            let replaceScan = try FileMetadataTool.scanCleanupFolder(at: replaceDir)
            let replaceOutcome = try FileMetadataTool.mergeAndCleanAppleDoubleFiles(
                from: replaceScan,
                hooks: FileMetadataTool.AppleDoubleMergeHooks(beforeCommit: { companionURL in
                    let replacement = replaceDir.appending(path: "note.txt.tmp")
                    try? Data("v2".utf8).write(to: replacement)
                    _ = Darwin.rename(replacement.path, companionURL.path)
                })
            )
            #expect(replaceOutcome.cleaned == 0)
            #expect(replaceOutcome.skipped == 1)
            #expect(replaceOutcome.warnings.count == 1)
            #expect(FileManager.default.fileExists(atPath: replaceSidecar.path))

            let partialDir = directory.appending(path: "PartialWrite", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
            let partialTarget = partialDir.appending(path: "photo.jpg")
            let partialSidecar = partialDir.appending(path: "._photo.jpg")
            try Data("jpg".utf8).write(to: partialTarget)
            var finderAndAttr = Data(repeating: 0, count: 34)
            finderAndAttr[0] = 0x54
            let tagName = Array("com.example.tag".utf8) + [0]
            let tagEntryPadded = (11 + tagName.count + 3) & ~3
            let tagValue = Data("tag-val".utf8)
            let entry9Start = 50
            let attrStart = entry9Start + 34
            let dataStart = attrStart + 36 + tagEntryPadded
            let totalSize = dataStart + tagValue.count
            func appendBE32(_ buf: inout Data, _ v: UInt32) {
                buf.append(contentsOf: [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
            }
            func appendBE16(_ buf: inout Data, _ v: UInt16) {
                buf.append(contentsOf: [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)])
            }
            appendBE32(&finderAndAttr, 0x4154_5452)
            appendBE32(&finderAndAttr, 0)
            appendBE32(&finderAndAttr, UInt32(totalSize))
            appendBE32(&finderAndAttr, UInt32(dataStart))
            appendBE32(&finderAndAttr, UInt32(tagValue.count))
            finderAndAttr.append(contentsOf: [UInt8](repeating: 0, count: 12))
            appendBE16(&finderAndAttr, 0)
            appendBE16(&finderAndAttr, 1)
            appendBE32(&finderAndAttr, UInt32(dataStart))
            appendBE32(&finderAndAttr, UInt32(tagValue.count))
            appendBE16(&finderAndAttr, 0)
            finderAndAttr.append(UInt8(tagName.count))
            finderAndAttr.append(contentsOf: tagName)
            finderAndAttr.append(contentsOf: [UInt8](repeating: 0, count: tagEntryPadded - (11 + tagName.count)))
            finderAndAttr.append(tagValue)
            let rsrcData = Data("rsrc-data".utf8)
            let multiEntry = makeAppleDoubleWithTwoEntries(
                entry1: (id: 9, offset: UInt32(entry9Start), length: UInt32(finderAndAttr.count)),
                entry2: (id: 2, offset: UInt32(entry9Start + finderAndAttr.count), length: UInt32(rsrcData.count)),
                body: finderAndAttr + rsrcData
            )
            try multiEntry.write(to: partialSidecar)

            let partialScan = try FileMetadataTool.scanCleanupFolder(at: partialDir)
            var writeCount = 0
            let concurrentFinderInfo = Data(repeating: 0x5A, count: 32)
            let concurrentValue = Data("concurrent-writer".utf8)
            let partialOutcome = try FileMetadataTool.mergeAndCleanAppleDoubleFiles(
                from: partialScan,
                hooks: FileMetadataTool.AppleDoubleMergeHooks(writeAttribute: { fd, name, data in
                    writeCount += 1
                    if writeCount == 1 {
                        let rc = data.withUnsafeBytes {
                            fsetxattr(fd, name, $0.baseAddress, $0.count, 0, XATTR_CREATE)
                        }
                        if rc == 0 {
                            _ = concurrentFinderInfo.withUnsafeBytes {
                                fsetxattr(fd, name, $0.baseAddress, $0.count, 0, XATTR_REPLACE)
                            }
                        }
                        return rc
                    }
                    errno = EIO
                    return -1
                })
            )
            #expect(partialOutcome.cleaned == 0)
            #expect(partialOutcome.skipped == 1)
            #expect(partialOutcome.warnings.first?.contains("com.apple.FinderInfo") == true)
            #expect(FileManager.default.fileExists(atPath: partialSidecar.path))
            let afterPartial = try FileMetadataTool.inspect(at: partialTarget)
            #expect(afterPartial.attributes.contains { $0.name == "com.apple.FinderInfo" && $0.data == concurrentFinderInfo })

            let unlinkDir = directory.appending(path: "UnlinkFail", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: unlinkDir, withIntermediateDirectories: true)
            let unlinkTarget = unlinkDir.appending(path: "clip.mov")
            let unlinkSidecar = unlinkDir.appending(path: "._clip.mov")
            try Data("mov".utf8).write(to: unlinkTarget)
            try makeAppleDouble(resourceFork: Data("initial-rsrc".utf8)).write(to: unlinkSidecar)

            let unlinkScan = try FileMetadataTool.scanCleanupFolder(at: unlinkDir)
            let unlinkOutcome = try FileMetadataTool.mergeAndCleanAppleDoubleFiles(
                from: unlinkScan,
                hooks: FileMetadataTool.AppleDoubleMergeHooks(unlinkStaged: { _, _ in
                    _ = concurrentValue.withUnsafeBytes {
                        setxattr(unlinkTarget.path, "com.apple.ResourceFork", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
                    }
                    errno = EPERM
                    return -1
                })
            )
            #expect(unlinkOutcome.cleaned == 0)
            #expect(unlinkOutcome.skipped == 1)
            #expect(unlinkOutcome.warnings.first?.contains("com.apple.ResourceFork") == true)
            #expect(FileManager.default.fileExists(atPath: unlinkSidecar.path))
            let afterUnlinkFail = try FileMetadataTool.inspect(at: unlinkTarget)
            #expect(afterUnlinkFail.attributes.contains { $0.name == "com.apple.ResourceFork" && $0.data == concurrentValue })

            let sidecarEditDir = directory.appending(path: "SidecarEdit", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: sidecarEditDir, withIntermediateDirectories: true)
            let sidecarEditTarget = sidecarEditDir.appending(path: "doc.pdf")
            let sidecarEditFile = sidecarEditDir.appending(path: "._doc.pdf")
            try Data("pdf".utf8).write(to: sidecarEditTarget)
            let initialSidecarBytes = makeAppleDouble(resourceFork: Data("old-rsrc".utf8))
            let updatedSidecarBytes = makeAppleDouble(resourceFork: Data("new-rsrc-updated".utf8))
            try initialSidecarBytes.write(to: sidecarEditFile)

            let openWriterFD = open(sidecarEditFile.path, O_RDWR)
            try #require(openWriterFD >= 0)
            defer { close(openWriterFD) }

            let sidecarEditScan = try FileMetadataTool.scanCleanupFolder(at: sidecarEditDir)
            let sidecarEditOutcome = try FileMetadataTool.mergeAndCleanAppleDoubleFiles(
                from: sidecarEditScan,
                hooks: FileMetadataTool.AppleDoubleMergeHooks(beforeCommit: { _ in
                    _ = lseek(openWriterFD, 0, SEEK_SET)
                    _ = ftruncate(openWriterFD, 0)
                    _ = updatedSidecarBytes.withUnsafeBytes { raw in
                        Darwin.write(openWriterFD, raw.baseAddress, raw.count)
                    }
                })
            )
            #expect(sidecarEditOutcome.cleaned == 0)
            #expect(sidecarEditOutcome.skipped == 1)
            #expect(sidecarEditOutcome.warnings.first?.contains("com.apple.ResourceFork") == true)
            #expect(FileManager.default.fileExists(atPath: sidecarEditFile.path))
            #expect(try Data(contentsOf: sidecarEditFile) == updatedSidecarBytes)

            let midReadDir = directory.appending(path: "MidReadEdit", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: midReadDir, withIntermediateDirectories: true)
            let midReadTarget = midReadDir.appending(path: "big.bin")
            let midReadSidecar = midReadDir.appending(path: "._big.bin")
            try Data("bin".utf8).write(to: midReadTarget)
            let largeRsrc = Data(repeating: 0x41, count: 24_576)
            let largeSidecarBytes = makeAppleDouble(resourceFork: largeRsrc)
            try largeSidecarBytes.write(to: midReadSidecar)

            let midReadWriterFD = open(midReadSidecar.path, O_RDWR)
            try #require(midReadWriterFD >= 0)
            defer { close(midReadWriterFD) }

            let midReadScan = try FileMetadataTool.scanCleanupFolder(at: midReadDir)
            var chunkReads = 0
            let patchBytes: [UInt8] = [0x42, 0x42, 0x42, 0x42]
            let midReadOutcome = try FileMetadataTool.mergeAndCleanAppleDoubleFiles(
                from: midReadScan,
                hooks: FileMetadataTool.AppleDoubleMergeHooks(onVerifyChunkRead: {
                    chunkReads += 1
                    if chunkReads == 1 {
                        _ = patchBytes.withUnsafeBytes { raw in
                            Darwin.pwrite(midReadWriterFD, raw.baseAddress, raw.count, 38)
                        }
                    }
                })
            )
            #expect(chunkReads >= 2)
            #expect(midReadOutcome.cleaned == 0)
            #expect(midReadOutcome.skipped == 1)
            #expect(midReadOutcome.warnings.first?.contains("com.apple.ResourceFork") == true)
            #expect(FileManager.default.fileExists(atPath: midReadSidecar.path))
            let preservedMidRead = try Data(contentsOf: midReadSidecar)
            #expect(preservedMidRead.count == largeSidecarBytes.count)
            #expect(Array(preservedMidRead[38..<42]) == patchBytes)
        }
    }

    @Test func packageInspectorPreservesSpacesAndRefusesEscapingSymlinks() async throws {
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

        let bomOutput = ".\n./bin\n./ leading space.txt \n"
        #expect(PackageInspector.parseLsbomOutput(bomOutput) == [
            "bin",
            " leading space.txt ",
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
            filesOutput: "Example.app\n spaced name \n"
        )
        #expect(receipt.files == ["Example.app", " spaced name "])

        try await withTemporaryDirectory { directory in
            let staging = directory.appending(path: "staging", directoryHint: .isDirectory)
            let expanded = staging.appending(path: "expanded", directoryHint: .isDirectory)
            let boms = staging.appending(path: "boms", directoryHint: .isDirectory)
            let sub = expanded.appending(path: "Comp.pkg", directoryHint: .isDirectory)
            let outside = directory.appending(path: "secret.xml")
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: boms, withIntermediateDirectories: true)
            try xml.write(to: outside)
            try FileManager.default.createSymbolicLink(at: sub.appending(path: "PackageInfo"), withDestinationURL: outside)
            try FileManager.default.createSymbolicLink(at: sub.appending(path: "Bom"), withDestinationURL: outside)

            let scanned = PackageInspector.scanExpandedComponents(stagingRoot: staging, bomCopiesDir: boms)
            #expect(scanned.isEmpty)

            let oversizedSub = expanded.appending(path: "Oversized.pkg", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: oversizedSub, withIntermediateDirectories: true)
            try xml.write(to: oversizedSub.appending(path: "PackageInfo"))
            try Data(repeating: 0x42, count: 64).write(to: oversizedSub.appending(path: "Bom"))

            let oversizedScanned = PackageInspector.scanExpandedComponents(
                stagingRoot: staging,
                bomCopiesDir: boms,
                maxBomBytes: 16
            )
            #expect(oversizedScanned.count == 1)
            #expect(oversizedScanned.first?.verifiedBomURL == nil)
            #expect(oversizedScanned.first?.bomUnavailableReason != nil)

            let healthyBom = boms.appending(path: "healthy.bom")
            let brokenBom = boms.appending(path: "broken.bom")
            let built = try await PackageInspector.buildComponents(
                from: [
                    PackageInspector.ScannedComponent(
                        name: "Broken.pkg",
                        info: parsed,
                        verifiedBomURL: brokenBom,
                        bomUnavailableReason: nil
                    ),
                    PackageInspector.ScannedComponent(
                        name: "Healthy.pkg",
                        info: PackageInspector.ParsedPackageInfo(
                            identifier: "com.example.healthy",
                            version: "1.0",
                            installLocation: "/Applications",
                            payloadFileCount: 1,
                            payloadKB: 4
                        ),
                        verifiedBomURL: healthyBom,
                        bomUnavailableReason: nil
                    ),
                ],
                runLsbom: { url in
                    if url == brokenBom {
                        throw NSError(
                            domain: "PackageInspectorTest",
                            code: 1,
                            userInfo: [NSLocalizedDescriptionKey: "corrupt bom"]
                        )
                    }
                    return Data(".\n./Healthy.app\n".utf8)
                }
            )
            #expect(built.count == 2)
            let healthyComp = try #require(built.first { $0.identifier == "com.example.healthy" })
            let brokenComp = try #require(built.first { $0.identifier == "com.example.tool" })
            #expect(healthyComp.files == ["Healthy.app"])
            #expect(healthyComp.bomUnavailableReason == nil)
            #expect(brokenComp.files.isEmpty)
            #expect(brokenComp.bomUnavailableReason?.contains("corrupt bom") == true)

            await #expect(throws: CancellationError.self) {
                _ = try await PackageInspector.buildComponents(
                    from: [
                        PackageInspector.ScannedComponent(
                            name: "Cancel.pkg",
                            info: parsed,
                            verifiedBomURL: brokenBom,
                            bomUnavailableReason: nil
                        ),
                    ],
                    runLsbom: { _ in throw CancellationError() }
                )
            }
        }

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

    @Test func plistToolPreservesJSONNullsAndDetectsJSONScalars() async throws {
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
        #expect(fromBinary.supportsPlistOutput == true)
        #expect(fromBinary.xmlString?.contains("<key>name</key>") == true)
        #expect(fromBinary.jsonString.contains("\"name\" : \"OpenToolbox\""))
        #expect(fromBinary.jsonString.contains("3q2+7w=="))

        let jsonWithNull = try PlistTool.convert(Data(#"{"key":"value","drop":null,"items":[1,null,2]}"#.utf8))
        #expect(jsonWithNull.detectedFormat == .json)
        #expect(jsonWithNull.supportsPlistOutput == false)
        #expect(jsonWithNull.plistIncompatibilityPath == "$.drop")
        #expect(jsonWithNull.jsonString.contains("\"drop\" : null"))
        #expect(jsonWithNull.jsonString.contains("null"))

        let jsonScalar = try PlistTool.convert(Data("true".utf8))
        #expect(jsonScalar.detectedFormat == .json)
        #expect(jsonScalar.xmlString?.contains("<true/>") == true)

        try await withTemporaryDirectory { directory in
            let output = OutputDirectory(baseDirectory: directory)
            #expect(throws: PlistToolError.nullValueNotSupported("$.drop")) {
                _ = try PlistTool.export(jsonWithNull, as: .xml, preferredBaseName: "NullDoc", output: output)
            }
            let jsonExport = try PlistTool.export(jsonWithNull, as: .json, preferredBaseName: "NullDoc", output: output)
            let jsonContents = try String(contentsOf: jsonExport, encoding: .utf8)
            #expect(jsonContents.contains("\"drop\" : null"))

            let binExport = try PlistTool.export(fromBinary, as: .binary, preferredBaseName: "Sample", output: output)
            #expect(binExport.lastPathComponent == "Sample.plist")
            let reread = try PlistTool.convert(try Data(contentsOf: binExport))
            #expect(reread.detectedFormat == .binary)
        }
    }

    @Test @MainActor func clipboardInspectorGuardsMutationsByChangeCountAndFormatsPreviews() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        pasteboard.setString("first", forType: .string)
        let firstSnapshot = ClipboardInspector.capture(from: pasteboard)
        #expect(firstSnapshot.hasPlainText == true)

        pasteboard.clearContents()
        pasteboard.setString("newer-secret", forType: .string)

        #expect(ClipboardInspector.clear(expectedChangeCount: firstSnapshot.changeCount, on: pasteboard) == .clipboardChanged)
        #expect(
            ClipboardInspector.stripFormattingToPlainText(expectedChangeCount: firstSnapshot.changeCount, on: pasteboard)
                == .clipboardChanged
        )
        #expect(pasteboard.string(forType: .string) == "newer-secret")

        let currentSnapshot = ClipboardInspector.capture(from: pasteboard)
        let negativeIndexEntry = ClipboardTypeEntry(
            itemIndex: -1,
            typeIdentifier: NSPasteboard.PasteboardType.string.rawValue,
            displayName: "Plain Text",
            isImage: false
        )
        let negativeResult = ClipboardInspector.loadPreview(
            for: negativeIndexEntry,
            expectedChangeCount: currentSnapshot.changeCount,
            from: pasteboard
        )
        if case .unavailable = negativeResult {
        } else {
            Issue.record("Expected .unavailable for negative clipboard itemIndex")
        }
        #expect(ClipboardInspector.clear(expectedChangeCount: currentSnapshot.changeCount, on: pasteboard) == .succeeded)
        #expect(pasteboard.pasteboardItems?.isEmpty != false)

        let textPreview = ClipboardInspector.buildPreview(for: Data("Hello, macOS!".utf8), isImage: false)
        #expect(textPreview.textPreview == "Hello, macOS!")
        #expect(textPreview.isTruncated == false)

        let bplist = try PropertyListSerialization.data(
            fromPropertyList: ["hello": "world"], format: .binary, options: 0
        )
        let plistPreview = ClipboardInspector.buildPreview(for: bplist, isImage: false)
        #expect(plistPreview.textPreview?.contains("<key>hello</key>") == true)

        let rawBinary = Data([0x00, 0x01, 0xFF, 0xFE, 0x41, 0x42])
        let binPreview = ClipboardInspector.buildPreview(for: rawBinary, isImage: false)
        #expect(binPreview.textPreview == nil)
        #expect(binPreview.hexPreview.contains("00 01 ff fe 41 42"))
        #expect(binPreview.hexPreview.contains("....AB"))

        let imagePreview = ClipboardInspector.buildPreview(for: Data("not text".utf8), isImage: true)
        #expect(imagePreview.textPreview == nil)

        let hugeText = Data(repeating: UInt8(ascii: "A"), count: ClipboardInspector.maxTextPreviewBytes + 100)
        let hugePreview = ClipboardInspector.buildPreview(for: hugeText, isImage: false)
        #expect(hugePreview.isTruncated == true)
    }
}
