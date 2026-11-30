import Foundation

/// 书签分区（`extras.bookmarks`），对齐安卓 `BookmarkBackupContributor`。
///
/// 书签是用户手写的，**恢复只合并不删除**：备份之后新增的书签不会因为恢复而消失。
/// 同一位置（章 + 毫秒）已经存在时视为已恢复，保证多次恢复幂等。
///
/// 不写书签主键：两端的主键生成方式不同，恢复时由接收端生成新 id，避免冲突。
@MainActor
final class BookmarkBackupContributor: ShelfBackupContributor {
  let id = "bookmarks"

  private let library: LibraryStore

  init(library: LibraryStore) {
    self.library = library
  }

  // MARK: - 写

  func save() -> ShelfBackupContribution {
    var entries: [BackupBookmark] = []
    for book in library.books {
      let bookId = BackupRemoteIds.bookKey(book)
      for bookmark in book.bookmarks {
        guard book.chapters.indices.contains(bookmark.chapterIndex) else { continue }
        let chapter = book.chapters[bookmark.chapterIndex]
        entries.append(
          BackupBookmark(
            bookId: bookId,
            chapterId: BackupRemoteIds.chapterKey(chapter, in: book),
            title: bookmark.title,
            // 备份格式统一毫秒；iOS 内部是秒
            time: Int64((max(0, bookmark.seconds) * 1000).rounded()),
            addedAt: BackupDateFormat.string(bookmark.createdAt),
            setBySleepTimer: bookmark.setBySleepTimer
          )
        )
      }
    }
    let payload = (try? BackupJSONValue(encodable: entries)) ?? .array([])
    return ShelfBackupContribution(count: entries.count, payload: payload, countsAsBook: false)
  }

  // MARK: - 读

  func restore(_ payload: BackupJSONValue) -> ShelfBackupRestore {
    guard let entries = try? payload.decode([BackupBookmark].self) else {
      DLog("webdav", "书签段读不出来，跳过（不影响其它分区）")
      return ShelfBackupRestore(restored: 0, total: 0, countsAsBook: false)
    }
    guard !entries.isEmpty else {
      return ShelfBackupRestore(restored: 0, total: 0, countsAsBook: false)
    }

    // 用建表那一刻的书架做索引：恢复过程中会改书，索引不能跟着变
    let index = BackupLibraryIndex(books: library.books)
    var pending: [String: Book] = [:]
    var existingKeys: [String: Set<String>] = [:]
    var restored = 0

    for entry in entries {
      guard let hit = index.locate(bookId: entry.bookId, chapterId: entry.chapterId) else {
        // 书或章节不在本机：跳过这一条，不阻塞其它书签
        continue
      }
      // 优先用本轮已经改过的副本，避免同一本书的多个书签互相覆盖
      var book = pending[hit.book.id] ?? library.book(withId: hit.book.id) ?? hit.book

      let millis = max(0, entry.time)
      var keys = existingKeys[book.id] ?? Set(
        book.bookmarks.map { Self.key(chapterIndex: $0.chapterIndex, millis: Self.millis($0.seconds)) }
      )
      let key = Self.key(chapterIndex: hit.chapterIndex, millis: millis)
      if keys.contains(key) {
        // 本机已有同一个位置：幂等，也算恢复成功
        restored += 1
        continue
      }

      let title = (entry.title?.isEmpty == false ? entry.title : nil) ?? "书签"
      book.bookmarks.append(
        Bookmark(
          chapterIndex: hit.chapterIndex,
          seconds: Double(millis) / 1000,
          title: title,
          createdAt: BackupDateFormat.date(entry.addedAt) ?? Date(),
          setBySleepTimer: entry.setBySleepTimer
        )
      )
      keys.insert(key)
      existingKeys[book.id] = keys
      pending[book.id] = book
      restored += 1
    }

    // 排序放在循环外：一两千条书签时逐条 sort 是 O(n² log n)
    for var book in pending.values {
      book.bookmarks.sort {
        $0.chapterIndex == $1.chapterIndex
          ? $0.seconds < $1.seconds
          : $0.chapterIndex < $1.chapterIndex
      }
      library.update(book)
    }
    DLog("webdav", "书签恢复 \(restored)/\(entries.count) 条")
    return ShelfBackupRestore(restored: restored, total: entries.count, countsAsBook: false)
  }

  private static func millis(_ seconds: Double) -> Int64 {
    Int64((max(0, seconds) * 1000).rounded())
  }

  private static func key(chapterIndex: Int, millis: Int64) -> String {
    "\(chapterIndex)#\(millis)"
  }
}

/// 安卓 `BackupBookmark` 的镜像。字段名与单位（毫秒）都必须一致。
struct BackupBookmark: Codable {
  var bookId: String
  var chapterId: String
  var title: String?
  /// **章内**位置（ms），不是全书位置
  var time: Int64
  /// ISO-8601；解析失败时恢复为当前时间
  var addedAt: String
  /// 是否由睡眠定时器自动创建；iOS 目前不自动建，但从安卓恢复来的要原样带回去
  var setBySleepTimer: Bool = false
}

extension BackupBookmark {
  enum CodingKeys: String, CodingKey {
    case bookId, chapterId, title, time, addedAt, setBySleepTimer
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    bookId = try c.decode(String.self, forKey: .bookId)
    chapterId = try c.decode(String.self, forKey: .chapterId)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    // time 约定是 Long(ms)；万一对面写成了 25373.0 也认，不让一条坏数字毁掉整段
    if let value = try? c.decode(Int64.self, forKey: .time) {
      time = value
    } else {
      let raw = (try? c.decode(Double.self, forKey: .time)) ?? 0
      time = Int64(raw.rounded())
    }
    addedAt = try c.decodeIfPresent(String.self, forKey: .addedAt) ?? ""
    setBySleepTimer = try c.decodeIfPresent(Bool.self, forKey: .setBySleepTimer) ?? false
  }
}
