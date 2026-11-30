import Foundation

/// 发现页每页默认条数（对齐安卓 `DEFAULT_DISCOVER_PAGE_SIZE`）。
/// 推荐位没声明 `pageSize` 时，宿主按这个数请求、也按它判断「短页 = 到底」。
let discoverDefaultPageSize = 30

/// 每页最多允许声明的条数（对齐安卓 `MAX_RECOMMENDER_PAGE_SIZE`）
let discoverMaxPageSize = 100

/// 探测模式（pageSize <= 0）的硬上限：防止「永远返回新条目」的流无限请求。
let discoverMaxPages = 200

/// 发现页上的一个推荐位 = 一个源 + 它声明的某个 slot。
struct DiscoverGroup: Identifiable, Hashable {
  var source: InstalledSource
  var meta: ExtensionRecommenderMeta

  /// 全局唯一键：源路由 id + 槽位 id（缓存、选中态、Lazy 列表都用它）
  var id: String { "\(source.id)/\(meta.id)" }

  var groupId: String { meta.id }
  var name: String { meta.name }
  var description: String { meta.description }
  var pageSize: Int { meta.pageSize }
}

/// 发现页顶部的「接口源」分组
struct DiscoverSourceSection: Identifiable {
  var source: InstalledSource
  var groups: [ExtensionRecommenderMeta]

  var id: String { source.id }
}

enum DiscoverCatalog {
  /// 把扁平的推荐位按源分组；顺序保持安装顺序 / manifest 声明顺序
  static func sections(from groups: [DiscoverGroup]) -> [DiscoverSourceSection] {
    var order: [String] = []
    var grouped: [String: DiscoverSourceSection] = [:]
    for group in groups {
      if var existing = grouped[group.source.id] {
        existing.groups.append(group.meta)
        grouped[group.source.id] = existing
        continue
      }
      order.append(group.source.id)
      grouped[group.source.id] = DiscoverSourceSection(
        source: group.source,
        groups: [group.meta]
      )
    }
    return order.compactMap { grouped[$0] }
  }
}

/// 一次 `browse` 调用需要的全部参数（由 View 从 ExtensionStore 装配）。
///
/// 单独成型是为了让服务层不依赖 SwiftUI / ExtensionStore，也便于把缓存键
/// 算清楚：包安装时间与 limit 都必须进键，否则重装包或改了 pageSize 会命中旧页。
struct DiscoverRequest {
  var sourceId: String
  var groupId: String
  var entry: String
  var script: String
  var companions: [String]
  var allowInsecure: Bool
  var installedAt: Date
  var pageSize: Int
  var cacheMinutes: Int

  /// 实际请求条数（`params.limit`）：未声明用 30；声明值夹在 1...100。
  /// 注意 `-1` 只表示"页大小未知"，请求仍按默认 30 条发。
  var effectivePageSize: Int {
    if pageSize > 0 { return min(max(pageSize, 1), discoverMaxPageSize) }
    return discoverDefaultPageSize
  }

  /// 交给 `DiscoverPageState` 判断终止用的页大小。
  /// 与请求条数不同：`-1` 必须原样传下去，否则"短页 = 到底"会立刻终止探测。
  var pagingPageSize: Int {
    if pageSize == 0 { return discoverDefaultPageSize }
    return min(pageSize, discoverMaxPageSize)
  }
}

/// 追加式分页状态 —— 安卓 `PagedList` 的等价实现。
///
/// 只做「把新一页并进来」和「判断是否到底」，不发请求。
/// 去重必须发生在写进状态之前：同一本书出现两次会让 SwiftUI 的 ForEach
/// 拿到重复 id，列表会错位。
struct DiscoverPageState {
  var items: [SourceSearchItem] = []
  /// 已并入的页数；0 = 还没加载过
  var page: Int = 0
  var endReached: Bool = false

  var isStarted: Bool { page > 0 }

  /// 并入一页。
  /// - `pageSize > 0`：源声明了精确页大小，返回条数少于它即到底；
  /// - `pageSize <= 0`：页大小未知，只由空页 / 整页重复 / 页数上限兜底。
  func appending(_ pageItems: [SourceSearchItem], pageSize: Int) -> DiscoverPageState {
    var known = Set(items.map(Self.key))
    var fresh: [SourceSearchItem] = []
    fresh.reserveCapacity(pageItems.count)
    for item in pageItems {
      if known.insert(Self.key(item)).inserted {
        fresh.append(item)
      }
    }
    let nextPage = page + 1
    let ended =
      pageItems.isEmpty
      || fresh.isEmpty
      || (pageSize > 0 && pageItems.count < pageSize)
      || nextPage >= discoverMaxPages
    return DiscoverPageState(items: items + fresh, page: nextPage, endReached: ended)
  }

  /// 列表去重键：源内 bookId 理论上唯一，带上标题兜住「同 id 不同书」的脏数据
  static func key(_ item: SourceSearchItem) -> String {
    "\(item.id)|\(item.title)"
  }
}

enum DiscoverError: LocalizedError {
  case sourceScriptMissing(String)

  var errorDescription: String? {
    switch self {
    case .sourceScriptMissing(let name):
      return "读不到源脚本「\(name)」，请在接口源里重新导入扩展包"
    }
  }
}
