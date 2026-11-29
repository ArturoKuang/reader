import Darwin
import Foundation

public struct IdleStatus: Equatable, Sendable {
    public var loadAverage1m: Double
    public var logicalCPUs: Int
    public var maxRecommendedLoad: Double

    public var isIdle: Bool {
        loadAverage1m <= maxRecommendedLoad
    }

    public var summary: String {
        String(
            format: "load1m=%.2f (CPUs=%d, idle threshold=%.2f)",
            loadAverage1m, logicalCPUs, maxRecommendedLoad
        )
    }
}

public final class BenchLock {
    private let fd: Int32
    public let path: String

    private init(fd: Int32, path: String) {
        self.fd = fd
        self.path = path
    }

    public static func acquire(at path: String, wait: Bool = true) throws -> BenchLock {
        let dir = (path as NSString).deletingLastPathComponent
        if !dir.isEmpty {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        let fd = open(path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [
                NSLocalizedDescriptionKey: "failed to open benchmark lockfile \(path): \(String(cString: strerror(errno)))",
            ])
        }
        let op = wait ? LOCK_EX : (LOCK_EX | LOCK_NB)
        if flock(fd, op) != 0 {
            let err = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err), userInfo: [
                NSLocalizedDescriptionKey: "failed to acquire benchmark lockfile \(path): \(String(cString: strerror(errno)))",
            ])
        }
        return BenchLock(fd: fd, path: path)
    }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}

public enum IdleChecker {
    public static func check(logicalCPUs: Int = ProcessInfo.processInfo.processorCount) -> IdleStatus {
        var averages = [Double](repeating: 0, count: 3)
        let count = getloadavg(&averages, 3)
        let load1m = count >= 1 ? averages[0] : 0
        let cpus = max(1, logicalCPUs)
        let threshold = max(2.0, Double(cpus) * 0.75)
        return IdleStatus(loadAverage1m: load1m, logicalCPUs: cpus, maxRecommendedLoad: threshold)
    }
}
