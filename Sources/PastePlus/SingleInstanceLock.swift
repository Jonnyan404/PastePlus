#if PASTEPLUS_DEBUG_TOOLS
import Darwin
import Foundation

/// 每个调试数据目录一把 `flock` 锁：调试实例可以和正式版并行，但两个实例不能共用同一个目录。
final class SingleInstanceLock {
    private var fileDescriptor: Int32 = -1

    init() {}

    deinit {
        release()
    }

    @discardableResult
    func acquire(at url: URL) -> Bool {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // O_NOFOLLOW：锁文件若被换成符号链接就拒绝打开，避免把别处的文件截断后写入 PID。
        let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return false }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        _ = ftruncate(fd, 0)
        let pidString = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = pidString.withCString { ptr in
            write(fd, ptr, strlen(ptr))
        }
        fileDescriptor = fd
        return true
    }

    func release() {
        guard fileDescriptor >= 0 else { return }
        _ = flock(fileDescriptor, LOCK_UN)
        close(fileDescriptor)
        fileDescriptor = -1
    }
}
#endif
