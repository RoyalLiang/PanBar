import Foundation
import CoreFoundation
#if os(Linux)
import Glibc
#endif

/// GBK (GB18030) 解码助手。腾讯财经、新浪财经接口返回 GBK 编码。
enum GBKDecoder {
    /// CFStringEncoding 的 GB_18030_2000 raw value。
    private static let gb18030: UInt32 = 0x0632

    static var encoding: String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(gb18030))
    }

    static func decode(_ data: Data) -> String? {
        #if os(Linux)
        if data.isEmpty { return "" }
        guard let cd = iconv_open("UTF-8", "GB18030"), cd != UnsafeMutableRawPointer(bitPattern: -1) else { return nil }
        defer { iconv_close(cd) }
        var input = data.map { CChar(bitPattern: $0) }
        var output = [CChar](repeating: 0, count: input.count * 4 + 1)
        var n = input.count, m = output.count
        let count = input.withUnsafeMutableBufferPointer { buf in
            output.withUnsafeMutableBufferPointer { dst in
                var a = buf.baseAddress, b = dst.baseAddress
                return iconv(cd, &a, &n, &b, &m)
            }
        }
        guard count != -1, n == 0 else { return nil }
        return String(decoding: output.prefix(output.count - m).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #else
        return String(data: data, encoding: encoding)
        #endif
    }
}
