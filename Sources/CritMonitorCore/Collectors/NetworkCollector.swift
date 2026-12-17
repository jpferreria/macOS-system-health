import Foundation
import Darwin

public struct RawProcessNetSample: Sendable {
    public let pid: pid_t
    public let bytesIn: UInt64
    public let bytesOut: UInt64
    public let tcpRetransmissions: UInt64
}

public struct RawInterfaceSample: Sendable {
    public let primaryInterface: String
    public let isConnected: Bool
    public let totalRxBytes: UInt64
    public let totalTxBytes: UInt64
    public let totalPacketErrors: UInt64
}

public enum NetworkCollector {
    /// Collects system-wide network counters across hardware/tunnel interfaces via getifaddrs
    public static func sampleSystemInterfaces() -> RawInterfaceSample {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return RawInterfaceSample(
                primaryInterface: "en0",
                isConnected: false,
                totalRxBytes: 0,
                totalTxBytes: 0,
                totalPacketErrors: 0
            )
        }
        defer { freeifaddrs(firstAddr) }

        var totalRx: UInt64 = 0
        var totalTx: UInt64 = 0
        var totalErrors: UInt64 = 0
        var activePrimary = "en0"
        var hasActiveInterface = false
        var maxBytesOnInterface: UInt64 = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let ifa = cursor?.pointee {
            let name = String(cString: ifa.ifa_name)
            let flags = Int32(ifa.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback, let addr = ifa.ifa_addr {
                if addr.pointee.sa_family == UInt8(AF_LINK), let dataPtr = ifa.ifa_data {
                    let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                    let rx = UInt64(ifData.ifi_ibytes)
                    let tx = UInt64(ifData.ifi_obytes)
                    let errs = UInt64(ifData.ifi_ierrors) &+ UInt64(ifData.ifi_oerrors)

                    // Only sum physical/tunnel interfaces (en*, bridge*, pdp_ip*) to avoid double-counting utun + en0 unless primary
                    if name.hasPrefix("en") || name.hasPrefix("pdp_ip") {
                        totalRx &+= rx
                        totalTx &+= tx
                        totalErrors &+= errs
                        if (rx &+ tx) > maxBytesOnInterface {
                            maxBytesOnInterface = rx &+ tx
                            activePrimary = name
                        }
                    }
                } else if addr.pointee.sa_family == UInt8(AF_INET) || addr.pointee.sa_family == UInt8(AF_INET6) {
                    if name.hasPrefix("en") || name.hasPrefix("utun") {
                        hasActiveInterface = true
                    }
                }
            }
            cursor = ifa.ifa_next
        }

        return RawInterfaceSample(
            primaryInterface: activePrimary,
            isConnected: hasActiveInterface || (totalRx + totalTx > 0),
            totalRxBytes: totalRx,
            totalTxBytes: totalTx,
            totalPacketErrors: totalErrors
        )
    }

    /// Runs a single snapshot of `/usr/bin/nettop -n -P -L 1 -J bytes_in,bytes_out,re-tx -x`
    /// to obtain per-PID cumulative bytes and TCP retransmissions under standard user permissions.
    public static func samplePerProcessNetwork() -> [pid_t: RawProcessNetSample] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-n", "-P", "-L", "1", "-J", "bytes_in,bytes_out,re-tx", "-x"]

        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return [:]
        }

        let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        try? pipe.fileHandleForReading.close()
        process.waitUntilExit()

        guard let output = String(data: data, encoding: .utf8) else {
            return [:]
        }

        return parseNettopCSV(output)
    }

    public static func parseNettopLine(_ line: Substring) -> RawProcessNetSample? {
        let trimmed = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\r")))
        if trimmed.isEmpty || trimmed.hasPrefix(",") {
            return nil
        }

        let columns = trimmed.split(separator: ",", omittingEmptySubsequences: false)
        guard columns.count >= 4 else { return nil }

        let procWithPid = columns[0]
        guard let lastDot = procWithPid.lastIndex(of: ".") else { return nil }
        let pidString = procWithPid[procWithPid.index(after: lastDot)...]
        guard let pid = pid_t(pidString), pid > 0 else { return nil }

        let bytesIn = UInt64(columns[1]) ?? 0
        let bytesOut = UInt64(columns[2]) ?? 0
        let retx = UInt64(columns[3]) ?? 0

        return RawProcessNetSample(
            pid: pid,
            bytesIn: bytesIn,
            bytesOut: bytesOut,
            tcpRetransmissions: retx
        )
    }

    public static func parseNettopCSV(_ csv: String) -> [pid_t: RawProcessNetSample] {
        var result = [pid_t: RawProcessNetSample]()
        let lines = csv.split(whereSeparator: \.isNewline)

        for line in lines {
            if let sample = parseNettopLine(line) {
                result[sample.pid] = sample
            }
        }

        return result
    }
}

/// Persistent streaming reader for `/usr/bin/nettop -P -L 0` backed by a PTY so libc
/// line-buffers output and emits frames immediately without spawning a new process per tick.
public final class NettopStreamCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var latestSnapshot: [pid_t: RawProcessNetSample] = [:]
    private var currentGeneration: UInt64 = 0
    private var isRunning: Bool = false
    private var currentProcess: Process?
    private var currentMasterFD: Int32 = -1
    private let sampleIntervalSeconds: Int
    private let recycleIntervalSeconds: TimeInterval
    private let queue = DispatchQueue(label: "com.critmonitor.nettop-stream", qos: .utility)

    public init(sampleIntervalSeconds: Int = 2, recycleIntervalSeconds: TimeInterval = 900.0) {
        self.sampleIntervalSeconds = max(1, sampleIntervalSeconds)
        self.recycleIntervalSeconds = max(5.0, recycleIntervalSeconds)
    }

    deinit {
        stop()
    }

    private static func terminateProcessSafely(_ proc: Process) {
        guard proc.isRunning else { return }
        proc.terminate()
        for _ in 0..<5 {
            if !proc.isRunning { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            Darwin.kill(proc.processIdentifier, SIGKILL)
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    public func start() {
        lock.lock()
        if isRunning {
            lock.unlock()
            return
        }
        isRunning = true
        lock.unlock()

        queue.async { [weak self] in
            self?.runLoop()
        }
    }

    public func stop() {
        let proc: Process?
        let fd: Int32

        lock.lock()
        isRunning = false
        proc = currentProcess
        fd = currentMasterFD
        currentProcess = nil
        currentMasterFD = -1
        lock.unlock()

        if fd >= 0 {
            Darwin.close(fd)
        }
        if let proc {
            Self.terminateProcessSafely(proc)
        }
    }

    public func latestSamples() -> [pid_t: RawProcessNetSample] {
        lock.lock()
        defer { lock.unlock() }
        return latestSnapshot
    }

    public func latestSnapshotWithGeneration() -> (generation: UInt64, samples: [pid_t: RawProcessNetSample]) {
        lock.lock()
        defer { lock.unlock() }
        return (currentGeneration, latestSnapshot)
    }

    private func shouldContinueRunning() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    private func commitFrame(_ frame: [pid_t: RawProcessNetSample]) {
        guard !frame.isEmpty else { return }
        lock.lock()
        latestSnapshot = frame
        lock.unlock()
    }

    private func runLoop() {
        while shouldContinueRunning() {
            var masterFD: Int32 = -1
            var slaveFD: Int32 = -1

            guard Darwin.openpty(&masterFD, &slaveFD, nil, nil, nil) == 0 else {
                Thread.sleep(forTimeInterval: 2.0)
                continue
            }

            var tio = termios()
            if tcgetattr(slaveFD, &tio) == 0 {
                tio.c_lflag &= ~tcflag_t(ECHO)
                tio.c_oflag &= ~tcflag_t(ONLCR)
                _ = tcsetattr(slaveFD, TCSANOW, &tio)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
            process.arguments = [
                "-n",
                "-P",
                "-L", "0",
                "-J", "bytes_in,bytes_out,re-tx",
                "-x",
                "-s", "\(sampleIntervalSeconds)"
            ]
            // Keep stdin attached to the open PTY slave so nettop's STDIN kqueue source
            // stays idle instead of spinning in a 100%+ CPU EOF loop on /dev/null.
            process.standardInput = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: false)
            process.standardOutput = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: false)
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                Darwin.close(slaveFD)
                Darwin.close(masterFD)
                Thread.sleep(forTimeInterval: 2.0)
                continue
            }

            // Close the slave descriptor in the parent so EOF/HUP works cleanly
            Darwin.close(slaveFD)

            lock.lock()
            let stillRunning = isRunning
            if stillRunning {
                currentProcess = process
                currentMasterFD = masterFD
                currentGeneration &+= 1
            }
            lock.unlock()

            if !stillRunning {
                Self.terminateProcessSafely(process)
                process.waitUntilExit()
                Darwin.close(masterFD)
                return
            }

            let sessionStart = Date()
            var didPlannedRecycle = false
            var lineBuffer = Data()
            var inProgressFrame: [pid_t: RawProcessNetSample] = [:]
            var readBuffer = [UInt8](repeating: 0, count: 65536)

            while shouldContinueRunning() {
                if Date().timeIntervalSince(sessionStart) >= recycleIntervalSeconds {
                    didPlannedRecycle = true
                    break
                }

                var pfd = pollfd(fd: masterFD, events: Int16(POLLIN), revents: 0)
                let pollResult = Darwin.poll(&pfd, 1, 150)

                if pollResult > 0 {
                    if (pfd.revents & Int16(POLLIN)) != 0 {
                        let bytesRead = readBuffer.withUnsafeMutableBytes { ptr in
                            Darwin.read(masterFD, ptr.baseAddress, ptr.count)
                        }
                        if bytesRead > 0 {
                            lineBuffer.append(contentsOf: readBuffer[0..<bytesRead])

                            while let newlineIdx = lineBuffer.firstIndex(of: 0x0A) {
                                let length = lineBuffer.distance(from: lineBuffer.startIndex, to: newlineIdx)
                                let lineData = lineBuffer.prefix(length)
                                lineBuffer.removeFirst(length + 1)

                                if let rawLine = String(data: lineData, encoding: .utf8) {
                                    let trimmed = rawLine.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\r")))
                                    if trimmed.hasPrefix(",") {
                                        if !inProgressFrame.isEmpty {
                                            commitFrame(inProgressFrame)
                                            inProgressFrame = [:]
                                        }
                                    } else if let sample = NetworkCollector.parseNettopLine(trimmed[...]) {
                                        inProgressFrame[sample.pid] = sample
                                    }
                                }
                            }
                        } else if bytesRead == 0 {
                            break
                        } else if errno != EINTR && errno != EAGAIN {
                            break
                        }
                    } else if (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                        break
                    }
                } else if pollResult == 0 {
                    // Frame flush boundary after nettop finishes writing a snapshot
                    if !inProgressFrame.isEmpty {
                        commitFrame(inProgressFrame)
                        inProgressFrame = [:]
                    }
                } else {
                    if errno == EINTR {
                        continue
                    }
                    break
                }
            }

            var fdToClose: Int32 = -1
            lock.lock()
            if currentProcess === process {
                currentProcess = nil
            }
            if currentMasterFD == masterFD {
                fdToClose = masterFD
                currentMasterFD = -1
            }
            lock.unlock()

            Self.terminateProcessSafely(process)
            process.waitUntilExit()

            if fdToClose >= 0 {
                Darwin.close(fdToClose)
            }

            if shouldContinueRunning() {
                Thread.sleep(forTimeInterval: didPlannedRecycle ? 0.1 : 2.0)
            }
        }
    }
}
