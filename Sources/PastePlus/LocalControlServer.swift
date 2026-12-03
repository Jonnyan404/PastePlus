#if PASTEPLUS_DEBUG_TOOLS
import Darwin
import Foundation
import PastePlusCore
import Security

/// 调试版的本地控制通道：Unix Domain Socket（目录 0700、socket 0600、`getpeereid` 校验同一用户）
/// 加 256 位随机会话令牌，按行收发 JSON-RPC 2.0。只在调试构建里存在。
final class LocalControlServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (ControlRPCRequest) async -> ControlRPCResponse

    enum StartError: LocalizedError {
        case pathTooLong(String, Int)
        case tokenWriteFailed(String)
        case socketFailed(String, Int32)

        var errorDescription: String? {
            switch self {
            case .pathTooLong(let path, let limit):
                return "Socket path is longer than \(limit - 1) bytes: \(path). Use a shorter --data-dir."
            case .tokenWriteFailed(let reason):
                return "Unable to write the session token: \(reason)"
            case .socketFailed(let call, let code):
                return "\(call) failed: \(String(cString: strerror(code)))"
            }
        }
    }

    private let socketURL: URL
    private let tokenURL: URL
    private let handler: RequestHandler
    private let queue = DispatchQueue(label: "local.pasteplus.control-server", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "local.pasteplus.control-server.io", qos: .userInitiated, attributes: .concurrent)
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private(set) var sessionToken: String = ""

    init(socketURL: URL, tokenURL: URL, handler: @escaping RequestHandler) {
        self.socketURL = socketURL
        self.tokenURL = tokenURL
        self.handler = handler
    }

    deinit {
        stop()
    }

    func start() throws {
        stop()

        var addr = sockaddr_un()
        let pathBytes = Array(socketURL.path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            throw StartError.pathTooLong(socketURL.path, maxLen)
        }

        let dir = socketURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(dir.path, 0o700)

        unlink(socketURL.path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw StartError.socketFailed("socket()", errno)
        }

        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
                dst[pathBytes.count] = 0
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            unlink(socketURL.path)
            throw StartError.socketFailed("bind()", err)
        }
        _ = chmod(socketURL.path, 0o600)

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            unlink(socketURL.path)
            throw StartError.socketFailed("listen()", err)
        }

        var flags = fcntl(fd, F_GETFL, 0)
        flags |= O_NONBLOCK
        _ = fcntl(fd, F_SETFL, flags)

        // 先确保 socket 已 bind 且 listen 成功，再以 0600 + O_NOFOLLOW 写入令牌文件，
        // 避免启动失败残留假令牌，也让外部把“令牌文件出现”当作真正的就绪信号。
        let token = Self.generateSessionToken()
        sessionToken = token
        do {
            try Self.writeTokenFile(token, to: tokenURL)
        } catch {
            close(fd)
            unlink(socketURL.path)
            unlink(tokenURL.path)
            throw error
        }

        serverFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler { [fd] in
            close(fd)
        }
        acceptSource = source
        source.resume()
        DiagnosticLogger.info(.launch, "control server listening path=\(socketURL.path)")
    }

    func stop() {
        if let acceptSource {
            acceptSource.cancel()
            self.acceptSource = nil
        } else if serverFD >= 0 {
            close(serverFD)
        }
        serverFD = -1
        unlink(socketURL.path)
        try? FileManager.default.removeItem(at: tokenURL)
    }

    private func acceptPendingConnections() {
        guard serverFD >= 0 else { return }
        while true {
            var clientAddr = sockaddr_un()
            var addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(serverFD, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                break
            }

            // Clear O_NONBLOCK inherited from the listening socket on macOS/BSD.
            var clientFlags = fcntl(clientFD, F_GETFL, 0)
            if clientFlags >= 0 {
                clientFlags &= ~O_NONBLOCK
                _ = fcntl(clientFD, F_SETFL, clientFlags)
            }

            // Verify peer UID matches current user.
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(clientFD, &peerUID, &peerGID) == 0, peerUID == geteuid() else {
                close(clientFD)
                continue
            }

            ioQueue.async { [weak self] in
                self?.handleClient(fd: clientFD)
            }
        }
    }

    /// 读取一行请求后交给异步任务处理，再切回专用 I/O 队列写回响应，避免在 Swift 协作线程池上执行阻塞 write()。
    private func handleClient(fd: Int32) {
        var timeout = timeval(tv_sec: 15, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if count == 0 { break }
            buffer.append(contentsOf: chunk[0..<count])
            if buffer.contains(0x0A) { break }
            if buffer.count > 4 * 1024 * 1024 { break }
        }

        guard let lineData = buffer.split(separator: 0x0A, maxSplits: 1).first, !lineData.isEmpty else {
            close(fd)
            return
        }

        let request: ControlRPCRequest
        do {
            request = try JSONDecoder().decode(ControlRPCRequest.self, from: Data(lineData))
        } catch {
            Self.respond(
                .failure(id: nil, code: ControlRPCError.parseError, message: "JSON parse error: \(error.localizedDescription)"),
                to: fd
            )
            return
        }
        guard request.token == sessionToken else {
            Self.respond(
                .failure(id: request.id, code: ControlRPCError.unauthorized, message: "Invalid or missing session token."),
                to: fd
            )
            return
        }

        let handler = self.handler
        let ioQueue = self.ioQueue
        Task {
            let response = await handler(request)
            ioQueue.async {
                Self.respond(response, to: fd)
            }
        }
    }

    /// 写回一行 JSON 并关闭连接。
    private static func respond(_ response: ControlRPCResponse, to fd: Int32) {
        defer { close(fd) }
        guard var payload = try? JSONEncoder().encode(response) else { return }
        payload.append(0x0A)
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if n == 0 { break }
                written += n
            }
        }
    }

    private static func writeTokenFile(_ token: String, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw StartError.tokenWriteFailed(String(cString: strerror(errno)))
        }
        defer { close(fd) }
        _ = fchmod(fd, 0o600)
        let bytes = Array(token.utf8)
        var written = 0
        try bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while written < raw.count {
                let n = write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw StartError.tokenWriteFailed(String(cString: strerror(errno)))
                }
                if n == 0 {
                    throw StartError.tokenWriteFailed("short write")
                }
                written += n
            }
        }
    }

    private static func generateSessionToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            arc4random_buf(&bytes, bytes.count)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
#endif
