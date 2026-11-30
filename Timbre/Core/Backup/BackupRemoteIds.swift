import Foundation

/// 备份里的「跨端 id」规则。
///
/// 书的 id / 章节的 id 在两端不一样：安卓的 WebDAV 书 id 是**目录 URL**、
/// 章节 id 是**音频文件 URL**；iOS 的 id 是本地 UUID 拼出来的。
/// 同一台 NAS 还常有内网 / 外网两套地址（host:port 不同、路径相同）。
///
/// 所以跨端读写一律走这里：写备份时按安卓的语义写 URL，
/// 读备份时按「完整 URL → 解码路径」两级兜底。
enum BackupRemoteIds {
  /// 安卓 `normalizeRemoteUrl`：http(s) 目录 URL 去掉尾斜杠（"http://" 本身保留）。
  static func normalize(_ value: String) -> String? {
    guard let separator = value.range(of: "://") else { return value }
    let scheme = value[..<separator.lowerBound].lowercased()
    guard scheme == "http" || scheme == "https" else { return value }
    if value.contains("?") || value.contains("#") { return value }
    var trimmed = value
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    let minimum = value.distance(from: value.startIndex, to: separator.upperBound)
    return trimmed.count <= minimum ? value : trimmed
  }

  /// 书的 WebDAV 目录 URL：从章节 remoteURL 的上级目录推导。
  /// 与 book.id 的格式无关，老版本导入的书照样能参与跨端匹配。
  static func folderURL(of book: Book) -> String? {
    guard
      let remote = book.chapters.first(where: { $0.remoteURL != nil })?.remoteURL,
      let fileURL = URL(string: remote)
    else { return nil }
    return fileURL.deletingLastPathComponent().absoluteString
  }

  /// URL 的解码路径（去掉 scheme 与主机）。
  /// 同一 NAS 内网 / 外网地址不同、路径相同，路径才是跨地址稳定的部分。
  static func path(of value: String) -> String? {
    guard let url = URL(string: value) else { return nil }
    let raw = url.path
    guard !raw.isEmpty else { return nil }
    var path = raw.removingPercentEncoding ?? raw
    // 目录 URL 常带尾斜杠，章节 URL 不带：统一去掉，才能互相匹配
    // （对齐安卓 LibraryIndex 的 trimEnd('/')）
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// 书在备份里的 id。
  /// WebDAV 书写目录 URL（安卓语义）；其它书写本端 id，恢复时按 path 兜底。
  static func bookKey(_ book: Book) -> String {
    if book.kind == .webdav, let folder = folderURL(of: book),
      let normalized = normalize(folder) {
      return normalized
    }
    return book.id
  }

  /// 章节在备份里的 id。
  ///
  /// WebDAV 书写音频文件 URL —— 这是安卓那边 `chapterId` 的语义，也是跨端唯一对得上的东西。
  /// 其它书写本端章节 id：在线源解析出来的直链会过期，写进备份等于写了个死链接。
  static func chapterKey(_ chapter: Chapter, in book: Book) -> String {
    if book.kind == .webdav, let remote = chapter.remoteURL, !remote.isEmpty {
      return remote
    }
    return chapter.id
  }

  /// 是否是带 scheme 的远程地址（只有这种才参与「按路径匹配」的索引）
  static func isRemote(_ value: String) -> Bool {
    value.contains("://")
  }

  /// 跨端章节匹配：先比完整 URL，再比解码后的 URL，最后比路径。
  static func chapterMatches(_ chapter: Chapter, entryChapterId: String) -> Bool {
    guard let remote = chapter.remoteURL, !remote.isEmpty else { return false }
    let key = remote
    if key == entryChapterId { return true }
    if (key.removingPercentEncoding ?? key)
      == (entryChapterId.removingPercentEncoding ?? entryChapterId) {
      return true
    }
    guard let left = path(of: key), let right = path(of: entryChapterId) else { return false }
    return left == right
  }

  /// 备份里的一条 `bookId` 是否指向本机的这本书（id / 目录 URL / 路径任一相同）
  static func bookMatches(_ book: Book, entryBookId: String) -> Bool {
    if book.id == entryBookId { return true }
    let key = bookKey(book)
    if key == entryBookId { return true }
    guard let left = path(of: key), let right = path(of: entryBookId) else { return false }
    return left == right
  }
}
