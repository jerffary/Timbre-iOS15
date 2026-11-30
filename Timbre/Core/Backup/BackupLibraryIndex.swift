import Foundation

/// 恢复时把备份里的 id 对到本机的书 / 章节上。
///
/// 匹配顺序与安卓 `BookmarkBackupContributor.LibraryIndex` 一致：
/// 1. 章节 URL 的解码路径命中（最稳，跨 host 也能对上）；
/// 2. 书的 id 命中；
/// 3. 书的目录 URL 的路径命中；
/// 4. 最后退回「路径命中的那本书」。
///
/// 索引只读、不可变：恢复过程中书签会写回 `LibraryStore`，
/// 但索引保持建表那一刻的书架快照，避免边改边查。
struct BackupLibraryIndex {
  private struct ChapterHit {
    var bookId: String
    var chapterIndex: Int
  }

  private var byBookId: [String: Book] = [:]
  private var byFolderPath: [String: Book] = [:]
  private var byChapterPath: [String: ChapterHit] = [:]

  init(books: [Book]) {
    for book in books {
      // book.id 与「跨端 bookKey」都登记，写备份的那一端用哪种都能对上
      if byBookId[book.id] == nil { byBookId[book.id] = book }
      let key = BackupRemoteIds.bookKey(book)
      if byBookId[key] == nil { byBookId[key] = book }
      if let path = BackupRemoteIds.path(of: key), byFolderPath[path] == nil {
        byFolderPath[path] = book
      }
      for (index, chapter) in book.chapters.enumerated() {
        // 只有真正的远程 URL 才进「按路径」索引：在线源的章节 id 常是 "1"、"2"
        // 这类短串，按路径索引会跨书互撞
        let key = BackupRemoteIds.chapterKey(chapter, in: book)
        guard BackupRemoteIds.isRemote(key),
          let path = BackupRemoteIds.path(of: key),
          byChapterPath[path] == nil
        else { continue }
        byChapterPath[path] = ChapterHit(bookId: book.id, chapterIndex: index)
      }
    }
  }

  /// 备份里的 (bookId, chapterId) → 本机的 (书, 章节下标)
  func locate(bookId: String, chapterId: String) -> (book: Book, chapterIndex: Int)? {
    let chapterPath = BackupRemoteIds.path(of: chapterId)
    let exact = chapterPath.flatMap { byChapterPath[$0] }
    if let exact, let book = byBookId[exact.bookId],
      bookId.isEmpty || BackupRemoteIds.bookMatches(book, entryBookId: bookId) {
      return (book, exact.chapterIndex)
    }

    var book = byBookId[bookId]
    if book == nil, let path = BackupRemoteIds.path(of: bookId), let matched = byFolderPath[path] {
      book = matched
    }
    if book == nil, let exact, let matched = byBookId[exact.bookId] {
      book = matched
    }
    guard let book else { return nil }

    if let index = book.chapters.firstIndex(where: {
      BackupRemoteIds.chapterKey($0, in: book) == chapterId
    }) {
      return (book, index)
    }
    if let chapterPath,
      let index = book.chapters.firstIndex(where: {
        let key = BackupRemoteIds.chapterKey($0, in: book)
        return BackupRemoteIds.isRemote(key) && BackupRemoteIds.path(of: key) == chapterPath
      }) {
      return (book, index)
    }
    return nil
  }
}
