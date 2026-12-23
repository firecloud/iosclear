//
//  MagicBytesDetector.swift
//  TrollCleaner
//
//  通过读取文件头部魔数（Magic Bytes）实时识别真实文件格式。
//  专为解决 QQ / TIM / 微信等 App 缓存图片、短视频无后缀名或使用 .dat/.0 混淆后缀的问题。
//

import Foundation

/// 魔数探测结果
struct MagicDetectionResult {
    let kind: DetectedMediaKind
    /// 推断的标准扩展名（如 "jpg"、"png"、"mp4"），用于生成预览软链和导出
    let inferredExtension: String?
    /// 面向用户的友好描述（如 "JPEG 图片"、"MP4 视频"、"SQLite 数据库"）
    let formatDescription: String
    /// 是否是通过魔数穿透无后缀/混淆后缀识别出来的
    let detectedByMagic: Bool
}

enum MagicBytesDetector {
    /// 需要跳过头探测的极小文件阈值（避免无意义 I/O）
    private static let minBytesForMagic: Int64 = 12

    /// 常见已知扩展名快速映射
    private static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "webp", "heic", "heif", "bmp", "tiff", "tif", "ico", "avif"
    ]
    private static let gifExtensions: Set<String> = ["gif"]
    private static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "avi", "mkv", "flv", "webm", "3gp", "ts", "mts", "wmv"
    ]
    private static let audioExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "amr", "silk", "slk", "aud", "ogg", "opus", "flac", "caf", "silk_v3"
    ]
    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "md", "csv", "pages", "numbers", "key", "epub"
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "ipa", "tipa", "apk", "dmg"
    ]
    private static let databaseExtensions: Set<String> = [
        "db", "sqlite", "sqlite3", "db-wal", "db-shm", "sqlite-wal", "sqlite-shm", "realm", "ldb", "sst"
    ]
    private static let logExtensions: Set<String> = [
        "log", "xlog", "mmap", "crash", "ips", "trace"
    ]
    private static let configExtensions: Set<String> = [
        "plist", "json", "xml", "yaml", "yml", "ini", "conf", "cfg"
    ]
    /// 社交 App 常见用于伪装或混淆图片/视频的扩展名，强制读取魔数穿透识别
    private static let obfuscatedExtensions: Set<String> = [
        "", "dat", "pic", "img", "tmp", "cache", "bin", "0", "1", "2", "thumb", "hd", "ori", "raw", "media", "qq", "wx", "file"
    ]

    /// 综合探测文件真实类型
    static func detect(path: String, fileName: String, fileSize: Int64) -> MagicDetectionResult {
        let ext = (fileName as NSString).pathExtension.lowercased()

        // 1. 优先对明确的数据库后缀进行保护识别，避免漏判
        if databaseExtensions.contains(ext) || fileName.lowercased().hasSuffix(".sqlite-wal") || fileName.lowercased().hasSuffix(".sqlite-shm") {
            return MagicDetectionResult(kind: .database, inferredExtension: ext.isEmpty ? "sqlite" : ext, formatDescription: "数据库文件", detectedByMagic: false)
        }

        // 2. 如果是标准已知非混淆后缀，先快速匹配（大幅提升扫描速度）
        if !obfuscatedExtensions.contains(ext) {
            if gifExtensions.contains(ext) {
                return MagicDetectionResult(kind: .gif, inferredExtension: "gif", formatDescription: "GIF 动图", detectedByMagic: false)
            }
            if imageExtensions.contains(ext) {
                return MagicDetectionResult(kind: .image, inferredExtension: ext, formatDescription: "\(ext.uppercased()) 图片", detectedByMagic: false)
            }
            if videoExtensions.contains(ext) {
                return MagicDetectionResult(kind: .video, inferredExtension: ext, formatDescription: "\(ext.uppercased()) 视频", detectedByMagic: false)
            }
            if audioExtensions.contains(ext) {
                return MagicDetectionResult(kind: .audio, inferredExtension: ext, formatDescription: "\(ext.uppercased()) 音频", detectedByMagic: false)
            }
            if documentExtensions.contains(ext) {
                return MagicDetectionResult(kind: .document, inferredExtension: ext, formatDescription: "\(ext.uppercased()) 文档", detectedByMagic: false)
            }
            if archiveExtensions.contains(ext) {
                return MagicDetectionResult(kind: .archive, inferredExtension: ext, formatDescription: "\(ext.uppercased()) 压缩包", detectedByMagic: false)
            }
            if logExtensions.contains(ext) {
                return MagicDetectionResult(kind: .log, inferredExtension: ext, formatDescription: "日志文件", detectedByMagic: false)
            }
            if configExtensions.contains(ext) {
                return MagicDetectionResult(kind: .other, inferredExtension: ext, formatDescription: "配置文件", detectedByMagic: false)
            }
        }

        // 3. 对于无后缀 / 混淆后缀 / 未知后缀，直接读取前 32 字节魔数进行穿透探测！
        if fileSize >= minBytesForMagic, let header = readHeaderBytes(path: path, maxBytes: 32) {
            if let magic = matchMagicBytes(header) {
                return magic
            }
        }

        // 4. 兜底根据特殊路径/后缀特征判断
        if ext == "html" || ext == "htm" || ext == "js" || ext == "css" || ext == "woff2" {
            return MagicDetectionResult(kind: .webCache, inferredExtension: ext, formatDescription: "网页资源", detectedByMagic: false)
        }

        return MagicDetectionResult(kind: .other, inferredExtension: ext.isEmpty ? nil : ext, formatDescription: ext.isEmpty ? "无后缀文件" : "\(ext.uppercased()) 文件", detectedByMagic: false)
    }

    /// 高效读取文件前 N 字节（底层 POSIX open/read，极低开销）
    private static func readHeaderBytes(path: String, maxBytes: Int) -> [UInt8]? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var buffer = [UInt8](repeating: 0, count: maxBytes)
        let bytesRead = read(fd, &buffer, maxBytes)
        guard bytesRead >= 4 else { return nil }
        return Array(buffer.prefix(bytesRead))
    }

    /// 匹配核心文件头魔数
    private static func matchMagicBytes(_ b: [UInt8]) -> MagicDetectionResult? {
        let count = b.count

        // JPEG: FF D8 FF
        if count >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF {
            return MagicDetectionResult(kind: .image, inferredExtension: "jpg", formatDescription: "JPEG 图片", detectedByMagic: true)
        }

        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if count >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 &&
            b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A {
            return MagicDetectionResult(kind: .image, inferredExtension: "png", formatDescription: "PNG 图片", detectedByMagic: true)
        }

        // GIF: GIF87a / GIF89a
        if count >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38 &&
            (b[4] == 0x37 || b[4] == 0x39) && b[5] == 0x61 {
            return MagicDetectionResult(kind: .gif, inferredExtension: "gif", formatDescription: "GIF 动图", detectedByMagic: true)
        }

        // WebP: RIFF .... WEBP
        if count >= 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
            b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
            return MagicDetectionResult(kind: .image, inferredExtension: "webp", formatDescription: "WebP 图片", detectedByMagic: true)
        }

        // BMP: BM
        if count >= 6 && b[0] == 0x42 && b[1] == 0x4D {
            // 验证保留字节为 0，降低误判
            if count >= 10 && b[6] == 0 && b[7] == 0 && b[8] == 0 && b[9] == 0 {
                return MagicDetectionResult(kind: .image, inferredExtension: "bmp", formatDescription: "BMP 图片", detectedByMagic: true)
            }
        }

        // ISO Base Media File Format (offset 4..7 == "ftyp"): 区分 HEIC/HEIF 图片、M4A 音频、MP4/MOV 视频
        if count >= 12 && b[4] == 0x66 && b[5] == 0x74 && b[6] == 0x79 && b[7] == 0x70 {
            let brand = String(bytes: b[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if ["heic", "heix", "hevc", "hevx", "mif1", "msf1", "avif"].contains(brand) {
                return MagicDetectionResult(kind: .image, inferredExtension: "heic", formatDescription: "HEIC 图片", detectedByMagic: true)
            }
            if brand == "m4a " || brand == "m4b " {
                return MagicDetectionResult(kind: .audio, inferredExtension: "m4a", formatDescription: "M4A 音频", detectedByMagic: true)
            }
            if brand == "qt  " {
                return MagicDetectionResult(kind: .video, inferredExtension: "mov", formatDescription: "MOV 视频", detectedByMagic: true)
            }
            return MagicDetectionResult(kind: .video, inferredExtension: "mp4", formatDescription: "MP4 视频", detectedByMagic: true)
        }

        // Matroska / WebM: 1A 45 DF A3
        if count >= 4 && b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3 {
            return MagicDetectionResult(kind: .video, inferredExtension: "mkv", formatDescription: "MKV/WebM 视频", detectedByMagic: true)
        }

        // FLV: 46 4C 56 01
        if count >= 4 && b[0] == 0x46 && b[1] == 0x4C && b[2] == 0x56 && b[3] == 0x01 {
            return MagicDetectionResult(kind: .video, inferredExtension: "flv", formatDescription: "FLV 视频", detectedByMagic: true)
        }

        // AVI: RIFF .... AVI
        if count >= 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
            b[8] == 0x41 && b[9] == 0x56 && b[10] == 0x49 {
            return MagicDetectionResult(kind: .video, inferredExtension: "avi", formatDescription: "AVI 视频", detectedByMagic: true)
        }

        // WAV: RIFF .... WAVE
        if count >= 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46 &&
            b[8] == 0x57 && b[9] == 0x41 && b[10] == 0x56 && b[11] == 0x45 {
            return MagicDetectionResult(kind: .audio, inferredExtension: "wav", formatDescription: "WAV 音频", detectedByMagic: true)
        }

        // QQ/微信语音 SILK v3: 02 23 21 53 49 4C 4B ("#!SILK" 带或不带 0x02 前缀)
        if count >= 10 {
            if (b[0] == 0x02 && b[1] == 0x23 && b[2] == 0x21 && b[3] == 0x53 && b[4] == 0x49 && b[5] == 0x4C && b[6] == 0x4B) ||
                (b[0] == 0x23 && b[1] == 0x21 && b[2] == 0x53 && b[3] == 0x49 && b[4] == 0x4C && b[5] == 0x4B) {
                return MagicDetectionResult(kind: .audio, inferredExtension: "silk", formatDescription: "QQ/微信语音(SILK)", detectedByMagic: true)
            }
        }

        // AMR 语音: #!AMR
        if count >= 6 && b[0] == 0x23 && b[1] == 0x21 && b[2] == 0x41 && b[3] == 0x4D && b[4] == 0x52 {
            return MagicDetectionResult(kind: .audio, inferredExtension: "amr", formatDescription: "AMR 语音", detectedByMagic: true)
        }

        // MP3 (ID3 tag)
        if count >= 3 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 {
            return MagicDetectionResult(kind: .audio, inferredExtension: "mp3", formatDescription: "MP3 音频", detectedByMagic: true)
        }

        // OGG: OggS
        if count >= 4 && b[0] == 0x4F && b[1] == 0x67 && b[2] == 0x67 && b[3] == 0x53 {
            return MagicDetectionResult(kind: .audio, inferredExtension: "ogg", formatDescription: "OGG 音频", detectedByMagic: true)
        }

        // SQLite 3 数据库: "SQLite format 3\0" — 严格保护防误删
        if count >= 16 &&
            b[0] == 0x53 && b[1] == 0x51 && b[2] == 0x4C && b[3] == 0x69 &&
            b[4] == 0x74 && b[5] == 0x65 && b[6] == 0x20 && b[7] == 0x66 {
            return MagicDetectionResult(kind: .database, inferredExtension: "sqlite", formatDescription: "SQLite 核心数据库", detectedByMagic: true)
        }

        // PDF: %PDF-
        if count >= 5 && b[0] == 0x25 && b[1] == 0x50 && b[2] == 0x44 && b[3] == 0x46 && b[4] == 0x2D {
            return MagicDetectionResult(kind: .document, inferredExtension: "pdf", formatDescription: "PDF 文档", detectedByMagic: true)
        }

        // ZIP / DOCX / XLSX / IPA: PK\x03\x04
        if count >= 4 && b[0] == 0x50 && b[1] == 0x4B && b[2] == 0x03 && b[3] == 0x04 {
            return MagicDetectionResult(kind: .archive, inferredExtension: "zip", formatDescription: "ZIP 压缩包", detectedByMagic: true)
        }

        return nil
    }
}
