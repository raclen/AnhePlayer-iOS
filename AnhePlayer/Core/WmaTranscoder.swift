import Foundation

/// 共用 C 组件（native/wma）返回的失败原因。
enum WmaConversionError: Error, Equatable {
    case invalid
    case unsupported
    case protected
    case io
    case tooLarge
    case cancelled
    case unavailable

    var message: String {
        switch self {
        case .invalid: return "WMA 文件损坏或不是有效的 WMA。"
        case .unsupported: return "不支持这个 WMA 编码。"
        case .protected: return "受 DRM 保护的 WMA 无法导入。"
        case .io: return "读取 WMA 或写入转换结果失败。"
        case .tooLarge: return "转换后的音频超过 512 MiB。"
        case .cancelled: return "WMA 转换已取消。"
        case .unavailable: return "此构建未包含 WMA 解码组件。"
        }
    }
}

/// WMA 转码的注入点：App 用共用 C，macOS 的 ProtocolSmoke 用可控假实现。
///
/// `destination` 必须是尚不存在的 app 私有临时路径：共用 C 会独占创建，失败时清理。
protocol WmaConverting: Sendable {
    func convertToFLAC(_ source: URL, to destination: URL, maxOutputBytes: Int64, shouldCancel: @escaping () -> Bool) throws
}

#if canImport(AnheWMA)
import AnheWMA

/// 取消回调需要跨 C 边界保活一个 Swift 闭包。
private final class WmaCancelBox {
    let shouldCancel: () -> Bool

    init(_ shouldCancel: @escaping () -> Bool) {
        self.shouldCancel = shouldCancel
    }
}

/// 非捕获函数，可直接作为 C 函数指针传入。
private func wmaCancelCallback(_ opaque: UnsafeMutableRawPointer?) -> Int32 {
    guard let opaque else { return 0 }
    let box = Unmanaged<WmaCancelBox>.fromOpaque(opaque).takeUnretainedValue()
    return box.shouldCancel() ? 1 : 0
}

struct NativeWmaConverter: WmaConverting {
    func convertToFLAC(_ source: URL, to destination: URL, maxOutputBytes: Int64, shouldCancel: @escaping () -> Bool) throws {
        let box = WmaCancelBox(shouldCancel)
        defer { withExtendedLifetime(box) {} }
        let opaque = Unmanaged.passUnretained(box).toOpaque()
        var info = AnheWmaInfo()
        let code = withExtendedLifetime(box) {
            source.withUnsafeFileSystemRepresentation { input -> Int32 in
                destination.withUnsafeFileSystemRepresentation { output -> Int32 in
                    guard let input, let output else { return Int32(ANHE_WMA_INVALID) }
                    return anhe_wma_prepare(input, output, Int32(ANHE_WMA_FLAC), maxOutputBytes,
                                            wmaCancelCallback, opaque, &info)
                }
            }
        }
        guard let failure = Self.failure(for: code) else { return }
        // 共用 C 失败时会自行删除输出；这里再兜底一次，避免半成品被提交。
        try? FileManager.default.removeItem(at: destination)
        throw failure
    }

    private static func failure(for code: Int32) -> WmaConversionError? {
        switch code {
        case Int32(ANHE_WMA_OK): return nil
        case Int32(ANHE_WMA_INVALID): return .invalid
        case Int32(ANHE_WMA_UNSUPPORTED): return .unsupported
        case Int32(ANHE_WMA_PROTECTED): return .protected
        case Int32(ANHE_WMA_IO): return .io
        case Int32(ANHE_WMA_TOO_LARGE): return .tooLarge
        case Int32(ANHE_WMA_CANCELLED): return .cancelled
        default: return .invalid
        }
    }
}
#else
/// 没有链接共用 C 的构建（例如 macOS ProtocolSmoke）明确失败，而不是静默跳过。
struct NativeWmaConverter: WmaConverting {
    func convertToFLAC(_ source: URL, to destination: URL, maxOutputBytes: Int64, shouldCancel: @escaping () -> Bool) throws {
        throw WmaConversionError.unavailable
    }
}
#endif
