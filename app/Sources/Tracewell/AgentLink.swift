import Darwin
import Foundation

/// The private line between `Tracewell mcp` (started by an agent) and the running app: a Unix socket
/// in Tracewell's own Application Support folder, readable only by this user, carrying one JSON
/// object per line. Nothing listens on the network.
enum AgentLink {
    static var socketPath: String { AppPaths.support.appendingPathComponent("agent.sock").path }

    static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        return addr
    }

    static func encode(_ obj: [String: Any]) -> Data? {
        guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        d.append(0x0A)
        return d
    }

    static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Connects to a running Tracewell. nil when it isn't running.
    static func connect(path: String = socketPath) -> Int32? {
        guard var addr = address(path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard r == 0 else { close(fd); return nil }
        noSigPipe(fd)
        return fd
    }
}

/// One end of the line: reads newline-delimited JSON, writes it back.
final class LineConn: @unchecked Sendable {
    let fd: Int32
    var onMessage: (([String: Any]) -> Void)?
    var onClose: (() -> Void)?
    private var buffer = Data()
    private var source: DispatchSourceRead?
    private let writeQueue = DispatchQueue(label: "tracewell.agent.write")
    private let lock = NSLock()

    init(fd: Int32) { self.fd = fd }

    func start(queue: DispatchQueue) {
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in self?.readAvailable() }
        s.setCancelHandler { [fd] in close(fd) }
        source = s
        s.resume()
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 65_536)
        let n = read(fd, &chunk, chunk.count)
        guard n > 0 else { finish(); return }
        buffer.append(contentsOf: chunk[0..<n])
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { onMessage?(obj) }
        }
    }

    func send(_ obj: [String: Any]) {
        guard let d = AgentLink.encode(obj) else { return }
        writeQueue.async { [fd] in
            d.withUnsafeBytes { p in
                var off = 0
                while off < d.count {
                    let w = write(fd, p.baseAddress! + off, d.count - off)
                    if w <= 0 { break }
                    off += w
                }
            }
        }
    }

    func finish() {
        lock.lock()
        let s = source
        source = nil
        lock.unlock()
        guard let s else { return }
        s.cancel()
        onClose?()
    }
}

/// The app's side: accepts agent bridges on the socket.
final class AgentSocketServer: @unchecked Sendable {
    let queue = DispatchQueue(label: "tracewell.agent")
    var onConnect: ((LineConn) -> Void)?
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?
    private(set) var path = ""

    func start(path: String) -> Bool {
        self.path = path
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)
        guard var addr = AgentLink.address(path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); return false }
        chmod(path, 0o600)
        listenFD = fd
        let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        s.setEventHandler { [weak self] in
            let c = accept(fd, nil, nil)
            guard c >= 0, let self else { return }
            AgentLink.noSigPipe(c)
            let conn = LineConn(fd: c)
            self.onConnect?(conn)
            conn.start(queue: self.queue)
        }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
        return true
    }

    func stop() {
        source?.cancel()
        source = nil
        if !path.isEmpty { unlink(path) }
    }
}
