import Foundation

/// 在线书分区（`extras.online`），对齐安卓 `OnlineShelfBackupContributor`。
///
/// 在线书不进 `books[]`：安卓的 `books[]` 里没有在线书（它们在 extras.online），
/// 写两份会让恢复端双重恢复、计数虚高，还扩大 fallback 错配面。
///
/// 恢复只把书记回书架（source + bookId + 目标章节 + 进度 + 偏好），
/// **不现场拉章节** —— 章节第一次打开时才从接口源拉。
@MainActor
final class OnlineShelfBackupContributor: ShelfBackupContributor {
  let id = "online"

  private let library: LibraryStore
  private let extensions: ExtensionStore

  init(library: LibraryStore, extensions: ExtensionStore) {
    self.library = library
    self.extensions = extensions
  }

  // MARK: - 写

  func save() -> ShelfBackupContribution {
    let entries = library.books
      .filter { $0.kind == .jdr }
      .compactMap { onlineEntry(for: $0) }
    let payload = (try? BackupJSONValue(encodable: entries)) ?? .array([])
    return ShelfBackupContribution(count: entries.count, payload: payload, countsAsBook: true)
  }

  /// iOS 在线书 → 安卓 OnlineBackupBook 格式（时间字段一律毫秒）
  private func onlineEntry(for book: Book) -> OnlineBackupEntry? {
    guard let sourceId = book.sourceId, !sourceId.isEmpty,
      let remoteBookId = book.remoteBookId, !remoteBookId.isEmpty
    else { return nil }
    let index = book.chapters.isEmpty
      ? 0
      : min(max(0, book.position.chapterIndex), book.chapters.count - 1)
    let chapter = book.chapters.indices.contains(index) ? book.chapters[index] : nil
    // 章节没拉齐（恢复后还没打开过）时目标章节还在 pendingChapterId 里，
    // 直接写它，别丢——否则 iOS 备份再恢复一圈进度就对不上了
    let currentChapterId = book.pendingChapterId ?? chapter?.id ?? ""
    // 封面：本地文件 base64 进备份（≤512KB，与安卓同一上限）
    var coverImage: String?
    if let coverFile = book.coverFile,
      let data = try? Data(contentsOf: AppPaths.url(for: coverFile)),
      !data.isEmpty, data.count <= 512 * 1024
    {
      coverImage = data.base64EncodedString()
    }
    return OnlineBackupEntry(
      source: sourceId,
      bookId: remoteBookId,
      title: book.title,
      author: book.author,
      cover: "",
      coverUrl: nil,
      coverImage: coverImage,
      addedAt: Int64((book.addedAt.timeIntervalSince1970 * 1000).rounded()),
      currentChapterId: currentChapterId,
      positionInChapter: Int64((max(0, book.position.seconds) * 1000).rounded()),
      skipIntro: Int64(book.skipIntro) * 1000,
      skipOutro: Int64(book.skipOutro) * 1000,
      skipSilence: book.skipSilence,
      playbackSpeed: Float(book.speed),
      gain: Float(book.loudnessGain)
    )
  }

  // MARK: - 读

  func restore(_ payload: BackupJSONValue) -> ShelfBackupRestore {
    guard let entries = try? payload.decode([OnlineBackupEntry].self), !entries.isEmpty else {
      return ShelfBackupRestore(restored: 0, total: 0, countsAsBook: true)
    }
    var restored = 0
    for entry in entries {
      guard let sourceId = entry.source, !sourceId.isEmpty,
        let remoteBookId = entry.bookId, !remoteBookId.isEmpty
      else {
        DLog("webdav", "在线书「\(entry.title ?? "-")」跳过：source / bookId 缺失")
        continue
      }
      // 已在书架上（同源 + 同书 id）合并进度；不在才新建
      if var existing = library.books.first(where: {
        $0.kind == .jdr && $0.sourceId == sourceId && $0.remoteBookId == remoteBookId
      }) {
        apply(entry, to: &existing)
        library.update(existing)
      } else {
        let title = (entry.title?.isEmpty == false ? entry.title : nil) ?? remoteBookId
        var book = Book(
          title: title,
          author: entry.author ?? "",
          kind: .jdr,
          chapters: [],
          addedAt: Self.millisToDate(entry.addedAt) ?? Date(),
          position: PlaybackPosition(
            chapterIndex: 0,
            seconds: max(0, Double(entry.positionInChapter ?? 0) / 1000),
            updatedAt: Self.millisToDate(entry.addedAt)
          ),
          skipIntro: max(0, Int(entry.skipIntro ?? 0) / 1000),
          skipOutro: max(0, Int(entry.skipOutro ?? 0) / 1000),
          speed: Double(entry.playbackSpeed ?? 0) > 0 ? Double(entry.playbackSpeed ?? 1) : 1.0,
          loudnessGain: Double(entry.gain ?? 0),
          skipSilence: entry.skipSilence ?? false,
          sourceId: sourceId,
          // 源已卸载也照常上架（对齐安卓），打开时再报「找不到接口源」
          sourceName: extensions.source(withId: sourceId)?.displayName,
          remoteBookId: remoteBookId,
          pendingChapterId: entry.currentChapterId?.isEmpty == false ? entry.currentChapterId : nil
        )
        restoreCover(entry, into: &book)
        library.add(book)
      }
      restored += 1
    }
    DLog("webdav", "在线书恢复 \(restored)/\(entries.count) 本")
    return ShelfBackupRestore(restored: restored, total: entries.count, countsAsBook: true)
  }

  /// 在线书进度合并。章节列表在手且能对上备份的目标章节就直接定位；
  /// 对不上（列表为空或过时）先记账 pendingChapterId，打开时拉齐章节再换算。
  private func apply(_ entry: OnlineBackupEntry, to book: inout Book) {
    let seconds = max(0, Double(entry.positionInChapter ?? 0) / 1000)
    // 备份里只有 addedAt（加书时间）没有 lastPlayed；合并已有书时
    // 别把本机较新的「最近播放」时间拉回到加书时间，书架排序会乱
    let backupDate = Self.millisToDate(entry.addedAt)
    let playedAt: Date?
    if let backupDate, let existing = book.position.updatedAt, existing >= backupDate {
      playedAt = existing
    } else {
      playedAt = backupDate
    }
    if let pending = entry.currentChapterId, !pending.isEmpty,
      let index = book.chapters.firstIndex(where: { $0.id == pending })
    {
      book.position = PlaybackPosition(chapterIndex: index, seconds: seconds, updatedAt: playedAt)
      book.pendingChapterId = nil
    } else {
      book.pendingChapterId =
        entry.currentChapterId?.isEmpty == false ? entry.currentChapterId : nil
      book.position = PlaybackPosition(
        chapterIndex: book.position.chapterIndex,
        seconds: seconds,
        updatedAt: playedAt
      )
    }
    let speed = Double(entry.playbackSpeed ?? 0)
    if speed > 0 { book.speed = speed }
    // 安卓侧单位是毫秒，iOS 的 skipIntro/skipOutro 是秒，必须换算
    book.skipIntro = max(0, Int(entry.skipIntro ?? 0) / 1000)
    book.skipOutro = max(0, Int(entry.skipOutro ?? 0) / 1000)
    book.skipSilence = entry.skipSilence ?? book.skipSilence
    book.loudnessGain = Double(entry.gain ?? 0)
  }

  /// 封面：base64 写进 Covers/ 并挂到书上
  private func restoreCover(_ entry: OnlineBackupEntry, into book: inout Book) {
    guard let base64 = entry.coverImage,
      let data = Data(base64Encoded: base64), !data.isEmpty
    else { return }
    let name = "\(book.id).jpg"
    do {
      try data.write(to: AppPaths.coversDir.appendingPathComponent(name))
    } catch {
      DLog("webdav", "在线书封面写入失败：\(error.localizedDescription)")
      return
    }
    book.coverFile = "Covers/\(name)"
    CoverStore.clear()
  }

  private static func millisToDate(_ millis: Int64?) -> Date? {
    guard let millis, millis > 0 else { return nil }
    return Date(timeIntervalSince1970: Double(millis) / 1000)
  }
}
