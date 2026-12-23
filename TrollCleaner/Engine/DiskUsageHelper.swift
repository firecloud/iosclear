//
//  DiskUsageHelper.swift
//  TrollCleaner
//
//  APFS 真实物理磁盘占用统计工具（彻底修复 Telegram 等 App 稀疏文件与硬链接导致体积虚高 300GB+ 的问题）：
//  1. 使用底层 POSIX lstat 读取真实物理块占用 (st_blocks * 512) 与逻辑大小 (st_size)
//  2. 针对 APFS 稀疏文件（如 Telegram 流媒体预分配空洞文件）：仅计入真实物理占用，绝不把未下载的 2GB 逻辑空洞算进容量
//  3. 针对 APFS 极小文件与块对齐膨胀：当 st_blocks > 0 时取 min(st_size, st_blocks * 512)，精准反映真实文件大小
//  4. 使用 (st_dev, st_ino) 对硬链接（Hard Links）去重，同一份物理数据绝不重复累加
//

import Foundation
import Darwin

/// 唯一物理文件标识（设备号 + Inode 号）
struct FileInodeKey: Hashable {
    let dev: Int32
    let ino: UInt64
}

/// 单个文件的物理元数据快照
struct PhysicalFileStat {
    let isRegularFile: Bool
    let isSymbolicLink: Bool
    let isDirectory: Bool
    /// 真实占用的磁盘字节数（已消除稀疏文件空洞虚高与块对齐膨胀）
    let physicalSize: Int64
    /// 逻辑文件大小（仅作参考）
    let logicalSize: Int64
    let modificationDate: Date
    let inodeKey: FileInodeKey
    let linkCount: UInt16
}

enum DiskUsageHelper {
    /// 通过 POSIX lstat 极速读取文件真实物理大小与 inode 信息（不跟随符号链接）
    static func statFile(atPath path: String) -> PhysicalFileStat? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }

        let mode = st.st_mode & S_IFMT
        let isReg = (mode == S_IFREG)
        let isLink = (mode == S_IFLNK)
        let isDir = (mode == S_IFDIR)

        let logical = Int64(max(0, st.st_size))
        let allocated = Int64(max(0, st.st_blocks)) * 512

        let physical: Int64
        if !isReg {
            physical = 0
        } else if allocated == 0 {
            // APFS 中 <= 4KB 的极小文件可能内联存储在元数据结构中 (st_blocks == 0)，
            // 而 > 4KB 且 st_blocks == 0 的文件是纯空洞稀疏文件，实际不占硬盘空间！
            physical = (logical <= 4096) ? logical : 0
        } else {
            // 既防止稀疏文件虚高（allocated << logical），又防止 4KB 块对齐把大量小文件虚算大（取 min）
            physical = min(logical, allocated)
        }

        let modSec = TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
        let modDate = modSec > 0 ? Date(timeIntervalSince1970: modSec) : Date.distantPast

        return PhysicalFileStat(
            isRegularFile: isReg,
            isSymbolicLink: isLink,
            isDirectory: isDir,
            physicalSize: physical,
            logicalSize: logical,
            modificationDate: modDate,
            inodeKey: FileInodeKey(dev: st.st_dev, ino: st.st_ino),
            linkCount: UInt16(st.st_nlink)
        )
    }

    /// 对 App 的多个容器路径进行标准化去重（避免主容器与共享容器路径重合导致重复扫描）
    static func deduplicateRootContainers(_ containers: [(label: String, path: String)]) -> [(label: String, path: String)] {
        var seenRealPaths = Set<String>()
        var result: [(label: String, path: String)] = []
        for entry in containers {
            let standardized = URL(fileURLWithPath: entry.path).resolvingSymlinksInPath().standardizedFileURL.path
            if seenRealPaths.insert(standardized).inserted {
                result.append((entry.label, standardized))
            }
        }
        return result
    }
}
