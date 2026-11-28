import Foundation

public struct MountedVolume: Equatable, Identifiable, Sendable {
    public let url: URL
    public let name: String
    public let capacityBytes: Int?
    public let uuid: String?
    public let isEjectable: Bool?
    public let isRemovable: Bool?
    public let isInternal: Bool?
    public let isRootFileSystem: Bool?
    public let isLocal: Bool?

    public var id: URL { url }

    public static func ejectCandidates(from volumes: [MountedVolume]) -> [MountedVolume] {
        volumes.filter { volume in
            volume.url.path != "/" && volume.isRootFileSystem == false && volume.isLocal == true
                && volume.isInternal != true
                && (volume.isEjectable == true || volume.isRemovable == true || volume.isInternal == false)
        }
    }

    public static func mounted() -> [MountedVolume] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeTotalCapacityKey, .volumeUUIDStringKey, .volumeIsEjectableKey,
            .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes])
        let resourceKeys = Set(keys)
        return (urls ?? []).map { url in
            let values = (try? url.resourceValues(forKeys: resourceKeys)) ?? URLResourceValues()
            return MountedVolume(
                url: url, name: values.volumeName ?? url.lastPathComponent, capacityBytes: values.volumeTotalCapacity,
                uuid: values.volumeUUIDString, isEjectable: values.volumeIsEjectable,
                isRemovable: values.volumeIsRemovable, isInternal: values.volumeIsInternal,
                isRootFileSystem: values.volumeIsRootFileSystem, isLocal: values.volumeIsLocal
            )
        }
    }
}

public struct UnmountedVolume: Equatable, Hashable, Identifiable, Sendable {
    public let deviceIdentifier: String
    public let name: String
    public let sizeBytes: Int64?
    public let content: String?
    public let uuid: String?

    public var id: String { uuid.map { "\(deviceIdentifier)-\($0)" } ?? deviceIdentifier }
    public var canMount: Bool {
        uuid.map(DiskVolumeManager.isValidUUID) ?? false
    }

    public init(
        deviceIdentifier: String,
        name: String,
        sizeBytes: Int64?,
        content: String?,
        uuid: String?
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.name = name
        self.sizeBytes = sizeBytes
        self.content = content
        self.uuid = uuid
    }
}

public enum DiskVolumeError: Error, Equatable, LocalizedError {
    case invalidDeviceIdentifier(String)
    case missingVolumeIdentity(String)
    case ambiguousVolumeIdentity(String)
    case volumeChanged(String)
    case invalidMountPoint(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDeviceIdentifier(let identifier):
            coreLocalized("“\(identifier)” is not a valid partition identifier.")
        case .missingVolumeIdentity(let name):
            coreLocalized("“\(name)” does not have a verifiable volume UUID and cannot be mounted safely here.")
        case .ambiguousVolumeIdentity(let name):
            coreLocalized("More than one volume shares the UUID of “\(name)”. Mount it in Disk Utility instead.")
        case .volumeChanged(let name):
            coreLocalized("“\(name)” changed since it was listed. Refresh and try again.")
        case .invalidMountPoint(let path):
            coreLocalized("“\(path)” cannot be unmounted safely.")
        }
    }
}

public enum DiskVolumeManager {
    private static let diskutil = "/usr/sbin/diskutil"

    private static let excludedPartitionContents: Set<String> = [
        "EFI",
        "Apple_APFS",
        "Apple_APFS_ISC",
        "Apple_APFS_Recovery",
        "Apple_Boot",
        "Apple_CoreStorage",
        "Apple_Partition_Map",
        "Apple_Free",
        "GUID_partition_scheme",
        "FDisk_partition_scheme",
        "Microsoft Reserved",
    ]

    private static let excludedAPFSRoles: Set<String> = [
        "System",
        "Preboot",
        "Recovery",
        "VM",
        "Update",
        "xART",
        "iSCPreboot",
        "Hardware",
        "Baseband",
    ]

    public static func isValidPartitionIdentifier(_ identifier: String) -> Bool {
        guard identifier.hasPrefix("disk") else { return false }
        let rest = identifier.dropFirst(4)
        let components = rest.split(separator: "s", omittingEmptySubsequences: false)
        guard components.count == 2 || components.count == 3 else { return false }
        return components.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    public static func isValidUUID(_ value: String) -> Bool {
        normalizedUUID(value) != nil
    }

    public static func normalizedUUID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.hasPrefix("-"), let parsed = UUID(uuidString: trimmed) else { return nil }
        return parsed.uuidString
    }

    static func parseAllInventoryUUIDs(_ plistData: Data) throws -> [String: Set<String>] {
        let raw = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        guard let root = raw as? [String: Any],
              let disks = root["AllDisksAndPartitions"] as? [[String: Any]]
        else {
            return [:]
        }

        var occurrences: [String: Set<String>] = [:]

        func record(_ dict: [String: Any]) {
            guard let device = dict["DeviceIdentifier"] as? String, !device.isEmpty else { return }
            for key in ["VolumeUUID", "DiskUUID"] {
                if let rawUUID = dict[key] as? String, let normalized = normalizedUUID(rawUUID) {
                    occurrences[normalized, default: []].insert(device)
                }
            }
        }

        for disk in disks {
            record(disk)
            if let partitions = disk["Partitions"] as? [[String: Any]] {
                for partition in partitions { record(partition) }
            }
            if let apfsVolumes = disk["APFSVolumes"] as? [[String: Any]] {
                for volume in apfsVolumes { record(volume) }
            }
        }

        return occurrences
    }

    public static func parseUnmountedExternalVolumes(_ plistData: Data) throws -> [UnmountedVolume] {
        let raw = try PropertyListSerialization.propertyList(from: plistData, format: nil)
        guard let root = raw as? [String: Any],
              let disks = root["AllDisksAndPartitions"] as? [[String: Any]]
        else {
            return []
        }

        var results: [UnmountedVolume] = []
        var seen: Set<String> = []

        for disk in disks {
            if let partitions = disk["Partitions"] as? [[String: Any]] {
                for partition in partitions {
                    guard let device = partition["DeviceIdentifier"] as? String,
                          isValidPartitionIdentifier(device),
                          seen.insert(device).inserted
                    else { continue }

                    let mountPoint = (partition["MountPoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard mountPoint == nil || mountPoint?.isEmpty == true else { continue }

                    let content = partition["Content"] as? String
                    if let content, excludedPartitionContents.contains(content) { continue }

                    let rawName = (partition["VolumeName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = (rawName?.isEmpty == false) ? rawName! : device
                    let size = (partition["Size"] as? NSNumber)?.int64Value
                    let uuid = verifiedUUID(from: partition)

                    results.append(UnmountedVolume(
                        deviceIdentifier: device,
                        name: name,
                        sizeBytes: size,
                        content: content,
                        uuid: uuid
                    ))
                }
            }

            if let apfsVolumes = disk["APFSVolumes"] as? [[String: Any]] {
                for volume in apfsVolumes {
                    guard let device = volume["DeviceIdentifier"] as? String,
                          isValidPartitionIdentifier(device),
                          seen.insert(device).inserted
                    else { continue }

                    let mountPoint = (volume["MountPoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard mountPoint == nil || mountPoint?.isEmpty == true else { continue }

                    if volume["OSInternal"] as? Bool == true { continue }
                    if let roles = volume["Roles"] as? [String],
                       roles.contains(where: { excludedAPFSRoles.contains($0) })
                    {
                        continue
                    }

                    let rawName = (volume["VolumeName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = (rawName?.isEmpty == false) ? rawName! : device
                    let size = (volume["Size"] as? NSNumber)?.int64Value
                    let uuid = verifiedUUID(from: volume)

                    results.append(UnmountedVolume(
                        deviceIdentifier: device,
                        name: name,
                        sizeBytes: size,
                        content: "APFS",
                        uuid: uuid
                    ))
                }
            }
        }

        return results.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func verifiedUUID(from dictionary: [String: Any]) -> String? {
        for key in ["VolumeUUID", "DiskUUID"] {
            if let raw = dictionary[key] as? String,
               let normalized = normalizedUUID(raw)
            {
                return normalized
            }
        }
        return nil
    }

    static func mountArguments(
        for volume: UnmountedVolume,
        currentExternalUnmounted: [UnmountedVolume],
        allInventoryUUIDs: [String: Set<String>]
    ) throws -> [String] {
        guard isValidPartitionIdentifier(volume.deviceIdentifier) else {
            throw DiskVolumeError.invalidDeviceIdentifier(volume.deviceIdentifier)
        }
        guard let rawUUID = volume.uuid, let targetUUID = normalizedUUID(rawUUID) else {
            throw DiskVolumeError.missingVolumeIdentity(volume.name)
        }
        let allDevicesWithUUID = allInventoryUUIDs[targetUUID] ?? []
        if allDevicesWithUUID.count > 1 {
            throw DiskVolumeError.ambiguousVolumeIdentity(volume.name)
        }
        guard let onlyDevice = allDevicesWithUUID.first, onlyDevice == volume.deviceIdentifier else {
            throw DiskVolumeError.volumeChanged(volume.name)
        }
        let matchingExternal = currentExternalUnmounted.filter {
            $0.uuid.flatMap(normalizedUUID) == targetUUID
        }
        if matchingExternal.count > 1 {
            throw DiskVolumeError.ambiguousVolumeIdentity(volume.name)
        }
        guard let match = matchingExternal.first,
              match.deviceIdentifier == volume.deviceIdentifier,
              match.canMount
        else {
            throw DiskVolumeError.volumeChanged(volume.name)
        }
        return ["mount", targetUUID]
    }

    @MainActor
    public static func unmountedExternalVolumes() async throws -> [UnmountedVolume] {
        let data = try await MacUtilityCommand.run(diskutil, arguments: ["list", "-plist", "external"])
        return try parseUnmountedExternalVolumes(data)
    }

    @MainActor
    public static func mount(_ volume: UnmountedVolume) async throws {
        let currentExternal = try await unmountedExternalVolumes()
        let fullInventoryData = try await MacUtilityCommand.run(diskutil, arguments: ["list", "-plist"])
        let allInventoryUUIDs = try parseAllInventoryUUIDs(fullInventoryData)
        let arguments = try mountArguments(
            for: volume,
            currentExternalUnmounted: currentExternal,
            allInventoryUUIDs: allInventoryUUIDs
        )
        _ = try await MacUtilityCommand.run(diskutil, arguments: arguments)
    }

    @MainActor
    public static func unmount(_ volume: MountedVolume) async throws {
        let path = volume.url.path
        guard path.hasPrefix("/"), path != "/" else {
            throw DiskVolumeError.invalidMountPoint(path)
        }
        guard let current = MountedVolume.mounted().first(where: { $0.url == volume.url }),
              current == volume,
              !MountedVolume.ejectCandidates(from: [current]).isEmpty
        else {
            throw DiskVolumeError.volumeChanged(volume.name)
        }
        _ = try await MacUtilityCommand.run(diskutil, arguments: ["unmount", path])
    }
}
