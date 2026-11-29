import CoreGraphics
import Darwin
import Foundation

/// Deterministic identity for the benchmark host:
/// `<hw.model>-<memGB>GB-macOS<major.minor>-scale<scale>`
///
/// Results are compared only against baselines recorded on the same machine key (spec §7.8).
public struct MachineProfile: Codable, Equatable, Sendable {
    public var hardwareModel: String
    public var memoryGB: Int
    public var osVersion: String
    public var displayScale: Double
    public var logicalCPUs: Int

    public init(
        hardwareModel: String,
        memoryGB: Int,
        osVersion: String,
        displayScale: Double,
        logicalCPUs: Int = ProcessInfo.processInfo.processorCount
    ) {
        self.hardwareModel = hardwareModel
        self.memoryGB = memoryGB
        self.osVersion = osVersion
        self.displayScale = displayScale
        self.logicalCPUs = logicalCPUs
    }

    public var key: String {
        let scaleText: String
        if displayScale.rounded() == displayScale {
            scaleText = String(Int(displayScale))
        } else {
            scaleText = String(format: "%.2g", displayScale)
        }
        return "\(hardwareModel)-\(memoryGB)GB-macOS\(osVersion)-scale\(scaleText)"
    }

    public var baselineRelativePath: String {
        "perf/baselines/\(key).json"
    }

    public var historyFileName: String {
        "\(key).jsonl"
    }

    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> MachineProfile {
        if let override = environment["READER_BENCH_MACHINE_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty,
           let parsed = parse(key: override) {
            return parsed
        }
        let model = sysctlString("hw.model") ?? "UnknownMac"
        let memBytes = sysctlUInt64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory
        let memGB = max(1, Int((Double(memBytes) / Double(1024 * 1024 * 1024)).rounded()))
        let ver = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(ver.majorVersion).\(ver.minorVersion)"
        let scale = detectDisplayScale()
        return MachineProfile(
            hardwareModel: model,
            memoryGB: memGB,
            osVersion: osVersion,
            displayScale: scale,
            logicalCPUs: max(1, ProcessInfo.processInfo.processorCount)
        )
    }

    public static func parse(key: String) -> MachineProfile? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4 else { return nil }
        let scalePart = parts[parts.count - 1]
        let osPart = parts[parts.count - 2]
        let memPart = parts[parts.count - 3]
        let modelPart = parts[0..<(parts.count - 3)].joined(separator: "-")

        guard !modelPart.isEmpty,
              memPart.hasSuffix("GB"),
              let memGB = Int(memPart.dropLast(2)), memGB > 0,
              osPart.hasPrefix("macOS"),
              scalePart.hasPrefix("scale"),
              let scale = Double(scalePart.dropFirst("scale".count)), scale > 0
        else {
            return nil
        }

        let osVersion = String(osPart.dropFirst("macOS".count))
        let osComponents = osVersion.split(separator: ".")
        guard osComponents.count >= 2, osComponents.allSatisfy({ Int($0) != nil }) else {
            return nil
        }

        return MachineProfile(
            hardwareModel: modelPart,
            memoryGB: memGB,
            osVersion: osVersion,
            displayScale: scale
        )
    }

    public static func isVirtualMachine(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if let override = environment["READER_BENCH_IS_VM"]?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if override == "1" || override.lowercased() == "true" { return true }
            if override == "0" || override.lowercased() == "false" { return false }
        }
        return sysctlInt32("kern.hv_vmm_present") == 1
    }

    private static func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: size_t = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    private static func detectDisplayScale() -> Double {
        let displayID = CGMainDisplayID()
        guard displayID != kCGNullDirectDisplay,
              let mode = CGDisplayCopyDisplayMode(displayID),
              mode.width > 0
        else {
            return 1.0
        }
        let ratio = Double(mode.pixelWidth) / Double(mode.width)
        return ratio > 0 ? ratio : 1.0
    }
}
