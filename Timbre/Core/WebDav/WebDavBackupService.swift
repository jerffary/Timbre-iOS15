import Foundation

/// 把书架写进 WebDAV 上的备份文件，或把它读回来合并到本机。
///
/// 对齐安卓 `WebDavBackupService`：
/// - 备份只写「书 + 听到哪 + 播放偏好」，音频文件永远不进备份；
/// - 在线书只进 extras.online、书签进 extras.bookmarks（books[] 与安卓对齐，不含在线书）；
/// - 恢复只合并**本机已有**的书，按 id 匹配，id 变了就用「书名|章节数|总时长」兜底；
/// - 备份里有、本机没有的 WebDAV 书单独计数，让界面说清楚「先把书源加回来」。
///
/// `extras` 的分区由 `ShelfBackupContributor` 各自负责（在线书、书签…）：
/// 服务层只做三件事 —— 收集分区、未知分区原样保留、恢复时分派。
/// 新增要备份的数据时加一个 contributor，不用再改本文件。
@MainActor
final class WebDavBackupService {
  private let library: LibraryStore
  private let servers: WebDavStore
  private let targets: WebDavBackupStore
  private let contributors: [ShelfBackupContributor]

  /// 是否还有导入任务在跑（章节没全部入库）。
  /// 备份前检查它，避免写出"书在、章节不在"的半成品；返回正在导入的本数。
  private let importInProgress: () -> Int

  init(
    library: LibraryStore, servers: WebDavStore, targets: WebDavBackupStore,
    extensions: ExtensionStore,
    importInProgress: @escaping () -> Int = { 0 }
  ) {
    self.library = library
    self.servers = servers
    self.targets = targets
    self.importInProgress = importInProgress
    self.contributors = [
      OnlineShelfBackupContributor(library: library, extensions: extensions),
      BookmarkBackupContributor(library: library),
    ]
  }

  // MARK: - 目标

  func location() -> WebDavBackupLocation? {
    let target = targets.target
    guard target.isConfigured,
      let serverId = target.serverId,
      let folderUrl = target.folderUrl,
      let server = servers.server(withId: serverId)
    else { return nil }
    return WebDavBackupLocation(
      serverId: server.id,
      serverName: server.name,
      serverBaseUrl: server.normalizedBase,
      folderUrl: folderUrl
    )
  }

  func targetStatus() -> WebDavBackupTargetStatus {
    let target = targets.target
    guard let serverId = target.serverId, !serverId.isEmpty,
      servers.server(withId: serverId) != nil
    else { return .noServer }
    guard let folderUrl = target.folderUrl, !folderUrl.isEmpty else { return .noFolder }
    return .ready
  }

  func setLocation(serverId: String, folderUrl: String) {
    var next = targets.target
    next.serverId = serverId
    next.folderUrl = folderUrl
    targets.save(next)
    DLog("webdav", "备份目录已设置 \(folderUrl)")
  }

  func rememberLabel(_ label: String?) {
    targets.rememberLabel(label)
  }

  var lastLabel: String? { targets.lastLabel }

  // MARK: - 备份

  func backup(label: String?) async -> WebDavBackupResult {
    guard let resolved = resolveTarget() else {
      return targetStatus() == .noFolder ? .noFolder : .noServer
    }
    let books = library.books
    guard !books.isEmpty else { return .emptyShelf }
    let loading = importInProgress()
    if loading > 0 { return .booksLoading(loading) }
    guard let url = backupURL(resolved.location, label: label) else {
      return .failure("备份目录地址不合法")
    }

    // 在线书不进 books[]：安卓的 books[] 里没有在线书（它们在 extras.online），
    // 写两份会让恢复端双重恢复、计数虚高，还扩大 fallback 错配面
    let localBooks = books.filter { $0.kind != .jdr }
    var payload = WebDavBackup(
      createdAt: BackupDateFormat.string(Date()),
      books: localBooks.map { entry(for: $0) }
    )

    // 先读出服务器上已有的那份。
    // 跨版本关键：本端不认识的 extras 分区要原样带回，否则 iOS 备份一次
    // 就会删掉安卓后来加的分区（反之亦然）。
    var existingExtras: [String: BackupJSONValue] = [:]
    if let existing = try? await WebDavClient.get(
      url: url, server: resolved.server, password: resolved.password
    ), !existing.isEmpty,
      let old = try? JSONCoding.decoder().decode(WebDavBackup.self, from: existing) {
      existingExtras = old.extras ?? [:]
    }

    var extras: [String: BackupJSONValue] = [:]
    var extraBookCount = 0
    var bookmarkCount = 0
    for contributor in contributors {
      let contribution = contributor.save()
      let previous = existingExtras[contributor.id]
      // 本端一条都没有、对面有：说明这类数据不在这台设备上（没导入 / 没恢复），
      // 保住对面的分区，别用空数组把它抹掉
      if contribution.count == 0 {
        // 本端没有这类数据：
        // - 服务器上已有非空分区 → 原样保留（可能是另一台设备写的）；
        // - 两边都空 → 干脆不写这个键。空分区对恢复没有意义，还会让
        //   老版本 iOS（extras 是强类型解码）多冒一次解码风险。
        if let previous, previous.arrayValue?.isEmpty == false {
          extras[contributor.id] = previous
          let kept = previous.arrayValue?.count ?? 0
          if contribution.countsAsBook { extraBookCount += kept } else { bookmarkCount += kept }
          DLog("webdav", "本端没有 \(contributor.id) 数据，保留服务器上的 \(kept) 条")
        }
      } else {
        extras[contributor.id] = contribution.payload
        if contribution.countsAsBook {
          extraBookCount += contribution.count
        } else {
          bookmarkCount += contribution.count
        }
      }
    }

    var preserved = 0
    for (key, value) in existingExtras where extras[key] == nil {
      extras[key] = value
      preserved += 1
    }
    if !extras.isEmpty { payload.extras = extras }

    let data: Data
    do {
      data = try JSONCoding.encoder().encode(payload)
    } catch {
      return .failure("组装备份失败：\(error.localizedDescription)")
    }

    do {
      try await WebDavClient.put(
        url: url,
        server: resolved.server,
        password: resolved.password,
        data: data,
        contentType: WebDavBackup.contentType
      )
      let cleanLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
      DLog(
        "webdav",
        "备份完成 书 \(localBooks.count) 本 + 在线 \(extraBookCount) 本 + 书签 \(bookmarkCount) 条，"
          + "保留未知分区 \(preserved) 个 → \(url.lastPathComponent)"
      )
      return .success(
        bookCount: localBooks.count + extraBookCount,
        serverName: resolved.location.serverName,
        label: (cleanLabel?.isEmpty ?? true) ? nil : cleanLabel
      )
    } catch {
      DLog("webdav", "备份失败：\(error.localizedDescription)")
      return .failure(error.localizedDescription)
    }
  }

  // MARK: - 恢复

  func restore(label: String?) async -> WebDavRestoreResult {
    guard let resolved = resolveTarget() else {
      return targetStatus() == .noFolder ? .noFolder : .noServer
    }
    guard let url = backupURL(resolved.location, label: label) else {
      return .failure("备份目录地址不合法")
    }

    let data: Data?
    do {
      data = try await WebDavClient.get(
        url: url,
        server: resolved.server,
        password: resolved.password
      )
    } catch {
      return .failure(error.localizedDescription)
    }
    guard let data, !data.isEmpty else { return .noBackupFile }

    let payload: WebDavBackup
    do {
      payload = try JSONCoding.decoder().decode(WebDavBackup.self, from: data)
    } catch {
      DLog("webdav", "备份文件解析失败：\(error.localizedDescription)")
      return .failure("备份文件读不出来：\(error.localizedDescription)")
    }

    let local = library.books
    var byId: [String: Book] = [:]
    for book in local where byId[book.id] == nil { byId[book.id] = book }
    // 跨端匹配：安卓备份里 WebDAV 书的 id 是目录 URL（去尾斜杠、百分号编码）。
    // 本机 WebDAV 书的目录 URL 从章节 remoteURL 的上级目录推导，与 book.id 的格式无关。
    // 同一台 NAS 常有内网/外网两套地址（host:port 不同、路径相同），
    // 所以完整 URL 之外再按「解码后的路径」建一份索引。
    var byRemoteFolder: [String: Book] = [:]
    var byRemotePath: [String: Book] = [:]
    for book in local where book.kind == .webdav {
      guard let folder = BackupRemoteIds.folderURL(of: book) else { continue }
      if let normalized = BackupRemoteIds.normalize(folder) {
        if byRemoteFolder[normalized] == nil { byRemoteFolder[normalized] = book }
        let decoded = normalized.removingPercentEncoding ?? normalized
        if byRemoteFolder[decoded] == nil { byRemoteFolder[decoded] = book }
      }
      if let path = BackupRemoteIds.path(of: folder), byRemotePath[path] == nil {
        byRemotePath[path] = book
      }
    }
    var byFallback: [String: Book] = [:]
    for book in local where byFallback[Self.fallbackKey(book)] == nil {
      byFallback[Self.fallbackKey(book)] = book
    }

    var restored = 0
    var incomplete = 0
    var missingWebDav = 0
    for entry in payload.books {
      let entryFolder = BackupRemoteIds.path(of: entry.id) ?? entry.id
      // 解码后的目录 URL 是结构性精确匹配，必须排在启发式 fallback 之前，
      // 否则本可以精确对上的条目先被「书名|章节数|总时长」抢走
      var matched =
        byId[entry.id]
        ?? byRemoteFolder[entry.id]
        ?? byRemoteFolder[entry.id.removingPercentEncoding ?? entry.id]
        ?? byRemotePath[entryFolder]
      if matched == nil, let fallback = byFallback[Self.fallbackKey(entry)] {
        // 启发式命中的类型校验：备份里 id 是 http(s) 目录 URL 的一定是 WebDAV 书，
        // 撞到同名同章节数的在线书上会把它当成本机书改写进度（道诡事故的另一面）
        let isWebDavEntry = entry.id.hasPrefix("http://") || entry.id.hasPrefix("https://")
        if !(isWebDavEntry && fallback.kind != .webdav) {
          matched = fallback
        }
      }
      guard var book = matched else {
        // WebDAV 书没法在这儿凭空造出来：章节来自服务器，得先把书源加回来
        if entry.id.hasPrefix("http://") || entry.id.hasPrefix("https://") {
          missingWebDav += 1
        }
        continue
      }
      if apply(entry, to: &book) {
        library.update(book)
        restored += 1
      } else {
        // 本机有这本书但章节还没就绪（导入没完成）：不静默吞掉，
        // 对齐安卓——明说这本书的进度没有合上
        incomplete += 1
        DLog("webdav", "「\(entry.name)」章节还没就绪，进度未恢复（等导入完成后再恢复一次）")
      }
    }

    // extras 各分区：认得的交给 contributor，不认得的直接跳过（不能报错、不能计数）。
    // 必须按 contributors 的注册顺序跑（在线书在前、书签在后），不能遍历字典：
    // 字典顺序不固定，书签索引就会时有时无地漏掉刚恢复的书。
    var extraBookRestored = 0
    var extraBookTotal = 0
    var bookmarksRestored = 0
    var handledSections = Set<String>()
    for contributor in contributors {
      guard let value = payload.extras?[contributor.id] else { continue }
      handledSections.insert(contributor.id)
      let result = contributor.restore(value)
      if result.countsAsBook {
        extraBookRestored += result.restored
        extraBookTotal += result.total
      } else {
        bookmarksRestored += result.restored
      }
    }
    for key in (payload.extras ?? [:]).keys where !handledSections.contains(key) {
      DLog("webdav", "忽略未知 extras 分区 \(key)")
    }

    let cleanLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
    DLog(
      "webdav",
      "恢复完成 书 \(restored + extraBookRestored)/\(payload.books.count + extraBookTotal) 本，"
        + "书签 \(bookmarksRestored) 条，缺 WebDAV \(missingWebDav) 本，章节未就绪 \(incomplete) 本"
    )
    return .success(
      restored: restored + extraBookRestored,
      total: payload.books.count + extraBookTotal,
      serverName: resolved.location.serverName,
      label: (cleanLabel?.isEmpty ?? true) ? nil : cleanLabel,
      missingWebDav: missingWebDav,
      incomplete: incomplete,
      bookmarksRestored: bookmarksRestored
    )
  }

  // MARK: - 列表

  func backups() async -> WebDavBackupListResult {
    guard let resolved = resolveTarget() else {
      return targetStatus() == .noFolder ? .noFolder : .noServer
    }
    guard let folderURL = URL(string: resolved.location.folderUrl) else {
      return .failure("备份目录地址不合法")
    }
    do {
      let items = try await WebDavClient.list(
        url: folderURL,
        server: resolved.server,
        password: resolved.password
      )
      let backups = items.compactMap { resource -> WebDavBackupItem? in
        // URL 才是权威：DAV:displayname 是服务器想叫什么叫什么，不一定是文件名
        let fileName =
          URL(string: resource.url)?.lastPathComponent
          ?? resource.name
        guard WebDavBackup.isBackupFile(fileName) else { return nil }
        return WebDavBackupItem(
          label: WebDavBackup.label(of: fileName),
          fileName: fileName,
          lastModified: resource.lastModified,
          size: resource.contentLength
        )
      }
      .sorted { $0.lastModified > $1.lastModified }
      return .success(items: backups, serverName: resolved.location.serverName)
    } catch {
      DLog("webdav", "读取备份列表失败：\(error.localizedDescription)")
      return .failure(error.localizedDescription)
    }
  }

  // MARK: - 内部

  private struct ResolvedTarget {
    var server: WebDavServer
    var password: String
    var location: WebDavBackupLocation
  }

  private func resolveTarget() -> ResolvedTarget? {
    guard let location = location(), let server = servers.server(withId: location.serverId) else {
      return nil
    }
    return ResolvedTarget(
      server: server,
      password: servers.password(for: server.id),
      location: location
    )
  }

  private func backupURL(_ location: WebDavBackupLocation, label: String?) -> URL? {
    var folder = location.folderUrl
    guard !folder.isEmpty else { return nil }
    if !folder.hasSuffix("/") { folder += "/" }
    let name = WebDavBackup.fileName(label: label)
    let encoded =
      name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
    return URL(string: folder + encoded)
  }

  private func entry(for book: Book) -> WebDavBackupBook {
    let index = book.chapters.isEmpty
      ? 0
      : min(max(0, book.position.chapterIndex), book.chapters.count - 1)
    let chapter = book.chapters.indices.contains(index) ? book.chapters[index] : nil
    var id = book.id
    var currentChapter = chapter?.id ?? ""
    // 跨端一致的键：WebDAV 书在安卓那边 id 就是目录 URL（去尾斜杠），
    // currentChapter 就是音频文件 URL。按这个格式写，备份才能两端互相恢复。
    if book.kind == .webdav, let chapter {
      id = BackupRemoteIds.bookKey(book)
      currentChapter = BackupRemoteIds.chapterKey(chapter, in: book)
    }
    let lastPlayed = book.lastPlayedAt ?? book.position.updatedAt ?? book.addedAt
    return WebDavBackupBook(
      id: id,
      name: book.title,
      author: book.author.isEmpty ? nil : book.author,
      isActive: true,
      currentChapter: currentChapter,
      positionInChapter: Int64((max(0, book.position.seconds) * 1000).rounded()),
      lastPlayedAt: BackupDateFormat.string(lastPlayed),
      playbackSpeed: Float(book.speed),
      skipSilence: book.skipSilence,
      // iOS 存秒，备份格式（安卓）要毫秒
      skipIntro: Int64(book.skipIntro) * 1000,
      skipOutro: Int64(book.skipOutro) * 1000,
      gain: Float(book.loudnessGain),
      chapterCount: book.chapters.count,
      // 时长未知的书这里只是"已知部分之和"，恢复端靠 chapterCount 一起兜底匹配
      totalDurationMs: Int64((book.totalDuration * 1000).rounded())
    )
  }

  /// 存着的那一集可能已经没了（文件被换掉），那时只有第一章的位置是安全的。
  /// 返回 false = 这本书章节还没就绪，进度没法合上。
  @discardableResult
  private func apply(_ entry: WebDavBackupBook, to book: inout Book) -> Bool {
    guard !book.chapters.isEmpty else { return false }
    // 优先按本端章节 id 对（iOS↔iOS）；跨端时安卓的 currentChapter 是音频文件 URL，
    // 对本端 remoteURL（完整 URL 或解码路径，主机地址内网外网不同也能对上）
    let index =
      book.chapters.firstIndex { $0.id == entry.currentChapter }
      ?? book.chapters.firstIndex {
        BackupRemoteIds.chapterMatches($0, entryChapterId: entry.currentChapter)
      }
      ?? 0
    let seconds = max(0, Double(entry.positionInChapter) / 1000)
    let playedAt = BackupDateFormat.date(entry.lastPlayedAt)
    book.position = PlaybackPosition(
      chapterIndex: index,
      seconds: seconds,
      updatedAt: playedAt
    )
    book.speed = Double(entry.playbackSpeed) > 0 ? Double(entry.playbackSpeed) : 1.0
    book.skipSilence = entry.skipSilence
    // 安卓侧单位是毫秒，iOS 的 skipIntro/skipOutro 是秒，必须换算
    book.skipIntro = max(0, Int(entry.skipIntro) / 1000)
    book.skipOutro = max(0, Int(entry.skipOutro) / 1000)
    book.loudnessGain = Double(entry.gain)
    // 写完位置会被盖成「现在」，把备份里的时间写回去才能保住最近播放的排序
    book.lastPlayedAt = playedAt ?? book.lastPlayedAt
    return true
  }

  private static func fallbackKey(_ book: Book) -> String {
    "\(book.title)|\(book.chapters.count)|\(Int64((book.totalDuration * 1000).rounded()))"
  }

  private static func fallbackKey(_ entry: WebDavBackupBook) -> String {
    "\(entry.name)|\(entry.chapterCount)|\(entry.totalDurationMs)"
  }
}
