import Foundation

/// Einfache blockierende TCP-Verbindung mit Lese-Timeout (BSD-Sockets).
final class Connection {
    private var fd: Int32 = -1

    init(host: String, port: UInt16, timeout: TimeInterval) throws {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let ai = res else {
            throw ScanError.network("Host \(host) nicht gefunden")
        }
        defer { freeaddrinfo(res) }

        fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
        guard fd >= 0 else { throw ScanError.network("socket() fehlgeschlagen") }

        // Verbinden mit Timeout (nicht blockierend + poll)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let rc = connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
        if rc != 0 && errno != EINPROGRESS {
            close(); throw ScanError.network("Verbindung zu \(host):\(port) fehlgeschlagen (\(errno))")
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        if poll(&pfd, 1, Int32(timeout * 1000)) <= 0 {
            close(); throw ScanError.network("Zeitüberschreitung beim Verbinden mit \(host):\(port)")
        }
        var soErr: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &len)
        if soErr != 0 { close(); throw ScanError.network("Verbindung zu \(host):\(port) abgelehnt (\(soErr))") }
        _ = fcntl(fd, F_SETFL, flags)
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { close() }

    func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    func send(_ data: Data) throws {
        try data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var off = 0
            while off < p.count {
                let n = Darwin.send(fd, p.baseAddress! + off, p.count - off, 0)
                if n <= 0 { throw ScanError.network("Senden fehlgeschlagen (\(errno))") }
                off += n
            }
        }
    }

    /// Liest verfügbare Bytes; wartet höchstens `timeout` Sekunden.
    /// Gibt nil bei Zeitüberschreitung zurück, leere Daten bei Verbindungsende.
    func receive(max: Int = 65536, timeout: TimeInterval) throws -> Data? {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let r = poll(&pfd, 1, Int32(timeout * 1000))
        if r == 0 { return nil }
        if r < 0 { throw ScanError.network("poll() fehlgeschlagen (\(errno))") }
        var buf = [UInt8](repeating: 0, count: max)
        let n = recv(fd, &buf, max, 0)
        if n < 0 { throw ScanError.network("Empfangen fehlgeschlagen (\(errno))") }
        return Data(buf[0..<n])
    }
}
