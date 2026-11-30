import Foundation

/// 发现页数据层：负责「取一页推荐」与按槽位的 TTL 缓存。
///
/// 刻意与 SwiftUI 解耦：View 只负责选中态与分页状态，这里只管一次请求。
/// 缓存键包含**包安装时间**与**实际 limit**：重装扩展包、或 manifest 改了
/// `pageSize` 之后，不能命中旧页（对齐安卓 `browseCache` 的键设计）。
@MainActor
final class DiscoverService {
  static let shared = DiscoverService()

  private struct CachedPage {
    var items: [SourceSearchItem]
    var expiresAt: Date
  }

  private var cache: [String: CachedPage] = [:]
  /// 内存上限：200 页与安卓一致，超出直接清空（缓存只是加速，丢了不影响正确性）
  private let maxCachedPages = 200

  /// 取一页推荐。错误原样抛出，由界面决定「重试」还是「保留已加载内容」。
  func browse(request: DiscoverRequest, page: Int) async throws -> [SourceSearchItem] {
    let key = cacheKey(request, page: page)
    if request.cacheMinutes > 0, let hit = cache[key], hit.expiresAt > Date() {
      DLog("discover", "缓存命中 \(key)（\(hit.items.count) 条）")
      return hit.items
    }

    let items = try await ExtensionSourceService.shared.browse(
      script: request.script,
      companions: request.companions,
      allowInsecure: request.allowInsecure,
      entry: request.entry,
      groupId: request.groupId,
      page: page,
      limit: request.effectivePageSize
    )

    if request.cacheMinutes > 0, !items.isEmpty {
      pruneIfNeeded()
      cache[key] = CachedPage(
        items: items,
        expiresAt: Date().addingTimeInterval(Double(request.cacheMinutes) * 60)
      )
      DLog("discover", "缓存写入 \(key)（\(items.count) 条，\(request.cacheMinutes) 分钟）")
    }
    return items
  }

  private func cacheKey(_ request: DiscoverRequest, page: Int) -> String {
    "\(request.sourceId)/\(request.groupId)/\(page)/\(request.effectivePageSize)"
      + "@\(Int(request.installedAt.timeIntervalSince1970))"
  }

  private func pruneIfNeeded() {
    let now = Date()
    cache = cache.filter { $0.value.expiresAt > now }
    if cache.count >= maxCachedPages {
      DLog("discover", "缓存页数达到上限 \(maxCachedPages)，整体清空")
      cache.removeAll()
    }
  }
}
