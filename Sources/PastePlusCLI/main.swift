#if PASTEPLUS_DEBUG_TOOLS
import Darwin
import Foundation
import PastePlusCore

/// `pasteplus-cli`：通过调试版 PastePlus 的本地控制通道（0600 Unix Domain Socket，按行 JSON-RPC 2.0）
/// 驱动自调试和自截图。默认连接 PastePlus Debug.app 的数据目录，也可用 `--data-dir` 指定。
@main
struct PastePlusCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        var dataDir: String? = ProcessInfo.processInfo.environment["PASTEPLUS_DATA_DIR"]
        var positional: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--data-dir", i + 1 < args.count {
                dataDir = args[i + 1]
                i += 2
                continue
            }
            if arg.hasPrefix("--data-dir=") {
                dataDir = String(arg.dropFirst("--data-dir=".count))
                i += 1
                continue
            }
            positional.append(arg)
            i += 1
        }

        guard !positional.isEmpty else {
            printUsage()
            exit(1)
        }

        let supportDir: URL
        if let dataDir, !dataDir.isEmpty {
            supportDir = URL(fileURLWithPath: (dataDir as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
            // 与 DebugDataDirectory.defaultFolderName 一致；正式版没有控制通道。
            supportDir = base.appendingPathComponent("PastePlus Debug", isDirectory: true)
        }

        let socketURL = supportDir.appendingPathComponent("run/control.sock")
        let tokenURL = supportDir.appendingPathComponent("run/control.token")

        guard let token = try? String(contentsOf: tokenURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            fputs("Error: control token not found at \(tokenURL.path). Start PastePlus with --control-plane.\n", stderr)
            exit(2)
        }

        let request: ControlRPCRequest
        switch positional[0] {
        case "status":
            request = ControlRPCRequest(token: token, method: "state.dump")
        case "quit":
            request = ControlRPCRequest(token: token, method: "app.quit")
        case "rpc":
            guard positional.count >= 2 else {
                fputs("Usage: pasteplus-cli [--data-dir <dir>] rpc <method> [jsonParams]\n", stderr)
                exit(1)
            }
            let method = positional[1]
            var params: [String: ControlJSONValue]? = nil
            if positional.count >= 3 {
                let raw = positional[2]
                guard let data = raw.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode([String: ControlJSONValue].self, from: data) else {
                    fputs("Error: invalid JSON params.\n", stderr)
                    exit(1)
                }
                params = decoded
            }
            request = ControlRPCRequest(token: token, method: method, params: params)
        case "clipboard":
            guard positional.count >= 2, positional[1] == "search" else {
                fputs("Usage: pasteplus-cli clipboard search <query> [--limit N]\n", stderr)
                exit(1)
            }
            // 先取出 `--limit N`，剩下的才是查询词，避免只写 `--limit` 时被当成关键词。
            var searchArgs = Array(positional.dropFirst(2))
            var limit = 10
            if let idx = searchArgs.firstIndex(of: "--limit") {
                guard idx + 1 < searchArgs.count, let n = Int(searchArgs[idx + 1]) else {
                    fputs("Usage: pasteplus-cli clipboard search <query> [--limit N]\n", stderr)
                    exit(1)
                }
                limit = n
                searchArgs.removeSubrange(idx...(idx + 1))
            }
            let query = searchArgs.joined(separator: " ")
            request = ControlRPCRequest(
                token: token,
                method: "clipboard.search",
                params: ["query": .string(query), "limit": .int(Int64(limit))]
            )
        case "todo":
            if positional.count >= 2, positional[1] == "list" {
                request = ControlRPCRequest(token: token, method: "todo.list")
            } else if positional.count >= 3, positional[1] == "create" {
                request = ControlRPCRequest(
                    token: token,
                    method: "todo.create",
                    params: ["title": .string(positional[2])]
                )
            } else {
                fputs("Usage: pasteplus-cli todo list | pasteplus-cli todo create <title>\n", stderr)
                exit(1)
            }
        case "pin":
            if positional.count >= 2, positional[1] == "clear" {
                request = ControlRPCRequest(token: token, method: "pin.clear")
            } else {
                fputs("Usage: pasteplus-cli pin clear\n", stderr)
                exit(1)
            }
        default:
            printUsage()
            exit(1)
        }

        do {
            let responseData = try sendRequest(request, to: socketURL)
            if let str = String(data: responseData, encoding: .utf8) {
                print(str.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            if let decoded = try? JSONDecoder().decode(ControlRPCResponse.self, from: responseData),
               decoded.error != nil {
                exit(3)
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(4)
        }
    }

    private static func sendRequest(_ request: ControlRPCRequest, to socketURL: URL) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: "PastePlusCLI", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "socket() failed"])
        }
        defer { close(fd) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketURL.path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < maxLen else {
            throw NSError(domain: "PastePlusCLI", code: 1, userInfo: [NSLocalizedDescriptionKey: "socket path too long"])
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
                dst[pathBytes.count] = 0
            }
        }

        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            throw NSError(
                domain: "PastePlusCLI",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "connect(\(socketURL.path)) failed (errno=\(errno))"]
            )
        }

        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < payload.count {
                let n = write(fd, base.advanced(by: written), payload.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if n == 0 { break }
                written += n
            }
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            response.append(contentsOf: chunk[0..<n])
            if response.contains(0x0A) { break }
        }
        return response
    }

    private static func printUsage() {
        let text = """
        Usage: pasteplus-cli [--data-dir <dir>] <command>
        Commands:
          status
          rpc <method> [jsonParams]
          clipboard search <query> [--limit N]
          todo list | todo create <title>
          pin clear
          quit
        """
        fputs(text + "\n", stderr)
    }
}
#else
import Foundation

/// 不带调试工具的构建（release 配置）没有控制通道，CLI 只给出提示。
@main
struct PastePlusCLI {
    static func main() {
        FileHandle.standardError.write(Data("pasteplus-cli is only available in debug-tools builds (swift build, or Scripts/build-app.sh --debug-tools).\n".utf8))
        exit(1)
    }
}
#endif
