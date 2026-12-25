//
//  PhotoIndexCache.swift
//  TrollCleaner
//
//  系统相册持久化增量特征索引库 + 全局防自动息屏助手：
//  - 按 assetID + modificationDate 持久化缓存每张图的 fileSize、dHash、表情包识别与废片质量结论
//  - 二次扫描相册时仅增量计算新拍摄/修改的照片，将数万张相册的扫描耗时从几十秒缩短至 1~2 秒
//

import Foundation
import UIKit

struct CachedPhotoFeature: Codable {
    let modTimestamp: TimeInterval
    let fileSize: Int64
    let dHash: UInt64?
    let memeReason: String?
    let qualityIssueReason: String?
}

final class PhotoIndexCache {
    static let shared = PhotoIndexCache()

    private let lock = NSLock()
    private var table: [String: CachedPhotoFeature] = [:]
    private var isDirty: Bool = false

    private let storageURL: URL = {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/Application Support/TrollCleaner", isDirectory: true)
        let fm = FileManager.default
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred.appendingPathComponent("photo_index_v1.json")
        }
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = fallback.appendingPathComponent("TrollCleaner", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("photo_index_v1.json")
    }()

    private init() {
        loadFromDisk()
    }

    func lookup(id: String, modTimestamp: TimeInterval) -> CachedPhotoFeature? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = table[id], abs(entry.modTimestamp - modTimestamp) < 1.0 else {
            return nil
        }
        return entry
    }

    func store(id: String, feature: CachedPhotoFeature) {
        lock.lock()
        table[id] = feature
        isDirty = true
        lock.unlock()
    }

    /// 清理已不在当前相册中的失效缓存条目并落盘保存
    func pruneAndPersist(validIds: Set<String>) {
        lock.lock()
        let before = table.count
        table = table.filter { validIds.contains($0.key) }
        let changed = isDirty || (table.count != before)
        let snapshot = table
        isDirty = false
        lock.unlock()

        guard changed else { return }
        let url = storageURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func clearAll() {
        lock.lock()
        table.removeAll()
        isDirty = false
        lock.unlock()
        try? FileManager.default.removeItem(at: storageURL)
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let loaded = try? JSONDecoder().decode([String: CachedPhotoFeature].self, from: data) else {
            return
        }
        lock.lock()
        table = loaded
        lock.unlock()
    }
}

/// 耗时任务期间防自动锁屏计数保护器（支持嵌套任务引用计数，全部结束后自动恢复息屏）
@MainActor
final class IdleTimerGuard {
    static let shared = IdleTimerGuard()
    private var activeCount: Int = 0
    private init() {}

    func beginKeepAwake() {
        activeCount += 1
        if activeCount == 1 {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    func endKeepAwake() {
        activeCount = max(0, activeCount - 1)
        if activeCount == 0 {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
