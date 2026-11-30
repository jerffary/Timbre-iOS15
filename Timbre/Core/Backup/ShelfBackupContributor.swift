import Foundation

/// 备份里一个分区的内容。
///
/// `payload` 是原始 JSON：顶层通常是数组，但不做限制 —— 分区结构由
/// contributor 自己解释，服务层只负责「写进去」和「交回来」。
struct ShelfBackupContribution {
  /// 本分区有多少条（书签是书签数，在线书是书本数）
  var count: Int
  var payload: BackupJSONValue
  /// 是否计入「已备份 N 本」。书签为 false —— 否则 1650 条书签会让书本数虚高
  var countsAsBook: Bool
}

/// 一个分区的恢复结果。
///
/// `restored` / `total` 只统计本分区自己的条目。未知或结构损坏的分区
/// 必须返回 0/0，不能抛错中断其它分区。
struct ShelfBackupRestore {
  var restored: Int
  var total: Int
  var countsAsBook: Bool
}

/// 书架备份的一个扩展分区（`extras.<id>`）。
///
/// 新增一类要备份的数据时，只需要实现本协议并注册到 `WebDavBackupService`：
/// - `save()` 交出本端的当前状态；
/// - `restore(payload)` 把备份合并进本机（**合并**，不删除本机已有数据）；
/// - 不认识的 id 由服务层直接跳过并原样保留，跨版本才不会互相丢数据。
@MainActor
protocol ShelfBackupContributor {
  /// 写进 `extras` 的键名，必须与安卓端一致（例如 "online" / "bookmarks"）
  var id: String { get }
  func save() -> ShelfBackupContribution
  func restore(_ payload: BackupJSONValue) -> ShelfBackupRestore
}
