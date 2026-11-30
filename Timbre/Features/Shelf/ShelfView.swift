import SwiftUI
import UIKit

// MARK: - 书籍分类（对齐安卓 BookOverviewCategory）

enum BookOverviewCategory: Int, CaseIterable, Identifiable {
  case current = 0
  case notStarted = 1
  case completed = 2

  var id: Int { rawValue }

  var title: String {
    switch self {
    case .current: return "正在播放中"
    case .notStarted: return "尚未开始播放"
    case .completed: return "已结束播放"
    }
  }

  /// 分类内的排序规则 —— 与安卓 `BookOverviewCategory.comparator` 一致：
  /// 进行中 / 已完成按最后播放时间倒序，未开始按书名自然序。
  func sort(_ books: [Book]) -> [Book] {
    switch self {
    case .current, .completed:
      return books.sorted { left, right in
        let l = left.lastPlayedAt ?? left.position.updatedAt ?? left.addedAt
        let r = right.lastPlayedAt ?? right.position.updatedAt ?? right.addedAt
        if l == r { return NaturalSort.compare(left.title, right.title) == .orderedAscending }
        return l > r
      }
    case .notStarted:
      return books.sorted {
        NaturalSort.compare($0.title, $1.title) == .orderedAscending
      }
    }
  }
}

extension Book {
  var overviewCategory: BookOverviewCategory {
    let total = totalDuration
    let played = position.seconds
    if position.chapterIndex == 0 && played < 1 { return .notStarted }
    // 时长未知时 total 只是"已知部分之和"，5 秒容差会变成负数，
    // 任何一点进度都会被判成「已完成」—— 这种情况下不做完成判定
    if total > 0, !hasUnknownDuration {
      let overall = progress
      if overall >= 1 - (5 / max(total, 1)) { return .completed }
    }
    return .current
  }

  /// 剩余时长（秒）
  var remainingSeconds: Double {
    let total = totalDuration
    guard total > 0 else { return 0 }
    return max(0, total * (1 - progress))
  }

  /// 卡片上的剩余时长文案。
  /// 有章节时长未知时 `totalDuration` 只是"已知部分之和"，剩余时间算不出来，
  /// 显示 `--`（对齐安卓书库卡片）。
  var remainingText: String {
    hasUnknownDuration ? "--" : Format.humanDuration(remainingSeconds)
  }
}

// MARK: - 书架主界面

struct ShelfView: View {
  @EnvironmentObject private var app: AppState
  @EnvironmentObject private var library: LibraryStore
  @EnvironmentObject private var settings: SettingsStore
  /// 只观察「哪本在播 / 播没播」，不观察引擎本身 ——
  /// 引擎的 position 每 0.5 秒刷新一次，观察它会让整个书架网格跟着重建
  @EnvironmentObject private var nowPlaying: NowPlayingSummary
  @EnvironmentObject private var extensions: ExtensionStore

  @State private var searchActive = false
  @State private var query = ""
  @State private var sheetBook: Book?
  /// 长按弹抽屉的时间戳：松手那一刻 tap 手势还会触发一次，靠它把这次 tap 挡掉
  @State private var lastLongPressAt = Date.distantPast
  @State private var renameTarget: Book?
  @State private var renameText = ""
  @State private var deleteTarget: Book?
  /// 换封面全屏流程
  @State private var coverTarget: Book?
  /// 在线书「缓存书籍」抽屉
  @State private var cacheTarget: Book?
  @State private var history: [String] = SearchHistory.load()
  @State private var onlineSelection: OnlineBookSelection?
  /// 0 = 书架，1 = 发现页
  @State private var overviewPage = 0
  /// 第一次滑到发现页之后才真正创建它：否则 TabView 会在启动时就实例化
  /// 第二页，白白跑一次接口源脚本（和安卓 Pager 的懒组合一致）
  @State private var discoverVisited = false
  /// 左滑提示只显示一次（对齐安卓 DiscoverSwipeHint 的持久化开关）
  @AppStorage("timbre.discover.hintShown") private var discoverHintShown = false
  @State private var discoverHintVisible = false

  private var isGrid: Bool { settings.settings.useGridLayout }

  /// 卡片右上角的接口名。安卓是「整串接口名」而不是单个字母，
  /// 而且取的是这条源自己的名字（A / B / 企鹅FM），不是扩展包的名字。
  private func sourceLabel(for book: Book) -> String? {
    guard book.kind == .jdr else { return nil }
    return extensions.displayName(forSourceId: book.sourceId, fallback: book.sourceName)
  }

  /// WebDAV 导入后的章节时长解析进度，解析中的书在卡片上显示这行小字
  private func analysisNote(for book: Book) -> String? {
    if app.chapterFetch?.bookId == book.id { return "正在拉取章节…" }
    guard let p = app.durationAnalyzer.progress[book.id] else { return nil }
    return "正在解析 \(p.done)/\(p.total) 章"
  }

  private var trimmedQuery: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var filteredBooks: [Book] {
    let trimmed = trimmedQuery
    guard !trimmed.isEmpty else { return library.books }
    return library.books.filter {
      $0.title.localizedCaseInsensitiveContains(trimmed)
        || $0.author.localizedCaseInsensitiveContains(trimmed)
    }
  }

  private var grouped: [(category: BookOverviewCategory, books: [Book])] {
    BookOverviewCategory.allCases.compactMap { category in
      let items = category.sort(filteredBooks.filter { $0.overviewCategory == category })
      return items.isEmpty ? nil : (category, items)
    }
  }

  /// 悬浮播放键：存在「正在播放中」的书才出现
  private var playTarget: Book? {
    if let id = nowPlaying.bookId, let book = library.book(withId: id) { return book }
    return library.books.first { $0.overviewCategory == .current }
  }

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      AppColor.background.ignoresSafeArea()

      VStack(spacing: 0) {
        searchBar
        if searchActive {
          searchContent
        } else if settings.settings.discoverPageEnabled {
          overviewPager
        } else {
          shelfContent
        }
      }

      // 发现页没有「继续播放」的语义，播放键只在书架页出现
      if let target = playTarget, !searchActive, overviewPage == 0 {
        M3PlayButton(
          playing: nowPlaying.isPlaying && nowPlaying.bookId == target.id,
          size: 56,
          iconSize: 24
        ) {
          if nowPlaying.bookId == target.id {
            app.player.togglePlayPause()
          } else {
            app.openBook(target)
          }
        }
        .padding(.trailing, 16)
        .padding(.bottom, 16)
      }

      // 在线书源的章节弹窗：安卓是 AlertDialog，这里按同一层级居中浮在整页之上
      if let selection = onlineSelection {
        OnlineChaptersDialog(selection: selection, onClose: { onlineSelection = nil })
          .transition(.opacity)
      }

      // 删除确认：自己画的遮罩对话框，不走系统 confirmationDialog ——
      // 抽屉刚 dismiss 时弹系统弹窗会被丢掉，状态却已经置上，于是整个会话都删不掉
      if let target = deleteTarget {
        M3ConfirmDialog(
          title: "删除有声书",
          message: "将从书架移除《\(target.title)》，音频文件会保留在设备上。",
          confirmTitle: "删除",
          onConfirm: {
            deleteTarget = nil
            app.delete(target)
          },
          onDismiss: { deleteTarget = nil }
        )
        .transition(.opacity)
      }

      // 改名：同样用自绘对话框（系统 alert 的 TextField 预填文字不显示）
      if let target = renameTarget {
        M3TextFieldDialog(
          title: "编辑书名",
          label: "名称",
          text: $renameText,
          onConfirm: {
            renameTarget = nil
            app.rename(target, title: renameText, author: target.author)
          },
          onDismiss: { renameTarget = nil }
        )
        .transition(.opacity)
      }

      // 在线书章节拉取进度：恢复备份的书第一次打开时要跑一遍接口源脚本，
      // 之前只有一个 2.2 秒的 toast，拉二十秒就完全是「点了没反应」
      if let status = app.chapterFetch {
        ChapterFetchOverlay(status: status) { app.cancelChapterFetch() }
          .transition(.opacity)
      }
    }
    .overlay(alignment: .bottom) {
      if settings.settings.discoverPageEnabled && !searchActive {
        discoverIsland
          .padding(.bottom, 8)
      }
    }
    .overlay(alignment: .bottom) {
      if discoverHintVisible && overviewPage == 0 && !searchActive {
        discoverHint
          .padding(.bottom, 60)
          .transition(.opacity)
      }
    }
    .onAppear(perform: presentDiscoverHintIfNeeded)
    .onChange(of: settings.settings.discoverPageEnabled) { enabled in
      // 关掉发现页时回到书架，否则会停在一个已被移除的页上
      if !enabled { overviewPage = 0 }
    }
    .animation(.easeInOut(duration: 0.15), value: onlineSelection)
    .fullScreenCover(isPresented: $app.showPlayer) {
      PlayerView()
        .environmentObject(app)
        .environmentObject(library)
        .environmentObject(settings)
        .environmentObject(app.extensions)
        .environmentObject(app.player)
    }
    .fullScreenCover(isPresented: $app.showSettings) {
      // SettingsView 声明了 @EnvironmentObject extensions（接口源入口），
      // 少注入这一个运行时就会 fatalError，表现为「点设置直接闪退」。
      SettingsView()
        .environmentObject(app)
        .environmentObject(library)
        .environmentObject(settings)
        .environmentObject(app.extensions)
        .environmentObject(app.webdav)
        .environmentObject(app.player)
    }
    .sheet(isPresented: $app.showImporter) {
      DocumentPicker { urls in
        app.showImporter = false
        app.handleImport(urls: urls)
      }
      .ignoresSafeArea()
    }
    .sheet(item: $sheetBook) { book in
      BookActionsSheet(
        book: book,
        onRename: {
          sheetBook = nil
          // 抽屉收起和 alert 弹出抢同一个窗口：不隔一拍 alert 会被吞掉（删除/改名都一样）
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            renameText = book.title
            renameTarget = book
          }
        },
        onEditCover: {
          sheetBook = nil
          // 抽屉还在收起路上就弹全屏会被系统拒绝，隔一拍再上
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            coverTarget = book
          }
        },
        onRefreshChapters: {
          sheetBook = nil
          Task { @MainActor in
            let message = await app.refreshOnlineChapters(book)
            app.showToast(message)
          }
        },
        onCacheBook: {
          sheetBook = nil
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            cacheTarget = book
          }
        },
        onDelete: {
          sheetBook = nil
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            deleteTarget = book
          }
        },
        onCategory: { category in
          sheetBook = nil
          apply(category: category, to: book)
        }
      )
      .presentationDragIndicator(.visible)
      .presentationDetents([.height(BookActionsSheet.sheetHeight(for: book))])
    }
    .fullScreenCover(item: $coverTarget) { book in
      CoverFlowView(
        book: book,
        onCancel: { coverTarget = nil },
        onApply: { data in
          if app.applyCover(bookId: book.id, imageData: data) {
            app.showToast("封面已更新")
          } else {
            app.errorMessage = "封面保存失败，换张图片试试"
          }
          coverTarget = nil
        }
      )
    }
    .sheet(item: $cacheTarget) { book in
      OnlineCacheSheet(book: book, onClose: { cacheTarget = nil })
        .environmentObject(app.cache)
    }
    .overlay {
      if app.isImporting {
        HStack(spacing: 10) {
          ProgressView().tint(AppColor.primary)
          Text("导入中… 读取文件")
            .font(AppFont.labelMedium())
            .foregroundColor(AppColor.onSurface)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(AppColor.surfaceContainerLow, in: Capsule())
      }
    }
    .overlay(alignment: .bottom) {
      if let toast = app.toast {
        Text(toast)
          .font(AppFont.bodyMedium())
          .foregroundColor(AppColor.onSurface)
          .padding(.horizontal, 16)
          .padding(.vertical, 14)
          .background(AppColor.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 4))
          .padding(.bottom, 88)
          .transition(.opacity)
      }
    }
    .alert("出错了", isPresented: Binding(
      get: { app.errorMessage != nil },
      set: { if !$0 { app.errorMessage = nil } }
    )) {
      Button("知道了", role: .cancel) { app.errorMessage = nil }
    } message: {
      Text(app.errorMessage ?? "")
    }
  }

  private func apply(category: BookOverviewCategory, to book: Book) {
    switch category {
    case .notStarted:
      library.resetPosition(bookId: book.id)
    case .current:
      library.setPosition(bookId: book.id, chapterIndex: 0, seconds: 0.001)
    case .completed:
      let last = max(0, book.chapters.count - 1)
      library.setPosition(bookId: book.id, chapterIndex: last, seconds: 0.001)
      library.markFinished(bookId: book.id)
    }
  }

  // MARK: 书架 / 发现 双页

  private var overviewPager: some View {
    TabView(selection: $overviewPage) {
      shelfContent
        .tag(0)
      // 用一个壳保证 TabView 的第二页始终是同一个子视图：
      // 直接把 if/else 放进 TabView 会让页面 identity 随分支变化
      DiscoverPageHost(visited: discoverVisited) { selection in
        onlineSelection = selection
      }
      .tag(1)
    }
    .tabViewStyle(.page(indexDisplayMode: .never))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: overviewPage) { page in
      if page == 1 { discoverVisited = true }
    }
  }

  /// 底部居中的分页指示器 —— 安卓 `PagerIsland` 的 1:1 复刻：
  /// 两根 3pt 高的短横条，当前页 28pt、另一页 20pt，间距 10pt；
  /// 闲置 55% 透明度、按下 100%，点击切换页面，不显示任何文字。
  private var discoverIsland: some View {
    Button {
      withAnimation(.easeInOut(duration: 0.25)) {
        overviewPage = overviewPage == 0 ? 1 : 0
      }
    } label: {
      HStack(spacing: 10) {
        pagerBar(active: overviewPage == 0)
        pagerBar(active: overviewPage == 1)
      }
      .frame(height: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(PagerIslandButtonStyle())
    .accessibilityLabel(overviewPage == 0 ? "打开发现页" : "回到书架")
    .accessibilityAddTraits(.isButton)
  }

  private func pagerBar(active: Bool) -> some View {
    Capsule()
      .fill(
        active
          ? AppColor.primary.opacity(0.7)
          : AppColor.onSurfaceVariant.opacity(0.25)
      )
      .frame(width: active ? 28 : 20, height: 3)
      .animation(.easeInOut(duration: 0.2), value: active)
  }

  /// 一次性滑动提示：书架页左滑能看到发现页
  private var discoverHint: some View {
    HStack(spacing: 8) {
      Text("向左滑，发现更多")
        .font(AppFont.bodySmall())
        .foregroundColor(AppColor.onSurface)
      Image(systemName: "arrow.left")
        .font(.system(size: 12, weight: .semibold))
        .foregroundColor(AppColor.primary)
    }
    .padding(.horizontal, 16)
    .frame(height: 36)
    .background(AppColor.surfaceContainerHigh, in: Capsule())
    .overlay(Capsule().strokeBorder(AppColor.outlineVariant.opacity(0.6), lineWidth: 1))
  }

  private func presentDiscoverHintIfNeeded() {
    guard settings.settings.discoverPageEnabled, !discoverHintShown else { return }
    discoverHintShown = true
    withAnimation { discoverHintVisible = true }
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
      withAnimation { discoverHintVisible = false }
    }
  }

  // MARK: 顶部搜索栏（56dp 全圆角，surfaceContainerHigh）

  private var searchBar: some View {
    HStack(spacing: 0) {
      if searchActive {
        IconButton48(systemName: "chevron.left", label: "关闭") {
          searchActive = false
          query = ""
        }
      } else {
        Image(systemName: "magnifyingglass")
          .font(.system(size: 24))
          .foregroundColor(AppColor.onSurfaceVariant)
          .frame(width: 48, height: 48)
          .contentShape(Rectangle())
          .onTapGesture {
            searchActive = true
            searchFocused = true
          }
      }

      TextField("", text: $query)
        .font(AppFont.bodyLarge())
        .foregroundColor(AppColor.onSurface)
        .textFieldStyle(.plain)
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .submitLabel(.search)
        .onSubmit { commitSearch() }
        .onChange(of: query) { text in
          // 直接点输入框打字时也要进搜索态，否则界面停在书架，看起来像「没反应」
          if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchActive = true
          }
        }
        .focused($searchFocused)
        .frame(maxWidth: .infinity)

      if !searchActive {
        // 安卓的 folder_picker_in_settings 开关默认把「有声书文件夹」入口收进设置页，
        // 搜索栏只留设置齿轮 —— 这里对齐，导入走「设置 → 有声书文件夹」
        IconButton48(systemName: "gearshape", label: "偏好设置") {
          app.showSettings = true
        }
        .padding(.trailing, 4)
      }
    }
    .onChange(of: searchFocused) { focused in
      // 点一下输入框就切到搜索界面，不用先点放大镜
      if focused { searchActive = true }
    }
    .frame(height: 56)
    .background(AppColor.surfaceContainerHigh, in: Capsule())
    .padding(.horizontal, searchActive ? 0 : 16)
    .padding(.top, 8)
    .animation(.easeInOut(duration: 0.2), value: searchActive)
  }

  @FocusState private var searchFocused: Bool

  // MARK: 书架

  private var shelfContent: some View {
    Group {
      if grouped.isEmpty {
        emptyShelf
      } else {
        ScrollView {
          if isGrid {
            LazyVStack(spacing: 0) {
              ForEach(grouped, id: \.category) { group in
                SectionHeader(title: group.category.title)
                  .padding(.top, 8)
                  .padding(.bottom, 4)
                LazyVGrid(columns: gridColumns, spacing: 8) {
                  ForEach(group.books) { book in
                    GridBookCard(
                      book: book,
                      width: gridItemWidth,
                      sourceLabel: sourceLabel(for: book),
                      progressNote: analysisNote(for: book)
                    )
                      .contentShape(Rectangle())
                      .onTapGesture { handleTap(book) }
                      .onLongPressGesture(minimumDuration: 0.5) { handleLongPress(book) }
                  }
                }
                .padding(.horizontal, 8)
              }
            }
            .padding(.top, 16)
            .padding(.bottom, 96)
          } else {
            LazyVStack(spacing: 8, pinnedViews: [.sectionHeaders]) {
              ForEach(grouped, id: \.category) { group in
                Section {
                  ForEach(group.books) { book in
                    ListBookCard(
                      book: book,
                      sourceLabel: sourceLabel(for: book),
                      progressNote: analysisNote(for: book)
                    )
                      .padding(.horizontal, 8)
                      .contentShape(Rectangle())
                      .onTapGesture { handleTap(book) }
                      .onLongPressGesture(minimumDuration: 0.5) { handleLongPress(book) }
                  }
                } header: {
                  SectionHeader(title: group.category.title)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppColor.background)
                }
              }
            }
            .padding(.top, 16)
            .padding(.bottom, 96)
          }
        }
        .scrollIndicators(.hidden)
      }
    }
  }

  /// 轻点开书、长按弹操作抽屉。
  ///
  /// 踩过的两种坑：
  /// 1. `LongPressGesture.exclusively(before: TapGesture())` —— 理论上互斥，
  ///    实测 tap 永远不被触发（点卡片没反应，进不了播放器），弃用。
  /// 2. 裸叠 `.onTapGesture` + `.onLongPressGesture` —— 长按 0.5s 抽屉已经弹出，
  ///    松手那一刻 tap 仍会触发一次，播放器把抽屉盖掉，看起来就是「长按没反应」。
  ///    现在用 `lastLongPressAt` 时间戳把长按后的那一下 tap 挡掉。
  private func handleTap(_ book: Book) {
    guard Date().timeIntervalSince(lastLongPressAt) > 0.6 else {
      DLog("shelf", "忽略长按松手带出的 tap \(book.title)")
      return
    }
    DLog("shelf", "点开书 \(book.title)")
    app.openBook(book)
  }

  private func handleLongPress(_ book: Book) {
    lastLongPressAt = Date()
    DLog("shelf", "长按 \(book.title) 弹出操作抽屉")
    sheetBook = book
  }

  private var gridColumns: [GridItem] {
    Array(repeating: GridItem(.flexible(), spacing: 8), count: gridColumnCount)
  }

  private var gridColumnCount: Int {
    let width = UIScreen.main.bounds.width - 16
    // 安卓 `gridColumnCount()` 是 width / 180dp 四舍五入、至少 2 列；
    // 手机屏（>=360pt）上 2 列会让卡片明显比安卓大，这里至少给 3 列，
    // 更宽的屏（iPad）继续按 180pt 递推。
    let minimum = UIScreen.main.bounds.width >= 360 ? 3 : 2
    return max(minimum, Int((width / 180).rounded()))
  }

  private var gridItemWidth: CGFloat {
    let width = UIScreen.main.bounds.width - 16
    return (width - 8 * CGFloat(gridColumnCount - 1)) / CGFloat(gridColumnCount)
  }

  private var emptyShelf: some View {
    VStack(spacing: 0) {
      Spacer()
      Image(systemName: "books.vertical")
        .font(.system(size: 96))
        .foregroundColor(AppColor.primary.opacity(0.6))
      Text("首先添加有声书文件夹，然后就可以开始听书啦！")
        .font(AppFont.titleMedium())
        .foregroundColor(AppColor.onSurfaceVariant)
        .multilineTextAlignment(.center)
        .padding(.top, 24)
      Button {
        app.showImporter = true
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "plus").font(.system(size: 18))
          Text("添加").font(AppFont.labelLarge())
        }
        .foregroundColor(AppColor.onPrimary)
        .padding(.horizontal, 20)
        .frame(height: 40)
        .background(AppColor.primary, in: Capsule())
      }
      .buttonStyle(.plain)
      .padding(.top, 24)
      Spacer()
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: 搜索

  private var searchContent: some View {
    Group {
      if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        ScrollView {
          VStack(spacing: 0) {
            if !history.isEmpty {
              HStack {
                Spacer()
                Button("清除搜索历史") {
                  history = []
                  SearchHistory.save([])
                }
                .font(AppFont.labelLarge())
                .foregroundColor(AppColor.primary)
                .padding(.horizontal, 16)
                .frame(height: 48)
              }
            }
            ForEach(history, id: \.self) { item in
              Button {
                query = item
                searchFocused = true
              } label: {
                HStack(spacing: 0) {
                  Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 24))
                    .foregroundColor(AppColor.onSurfaceVariant)
                    .frame(width: 24, height: 24)
                    .padding(.trailing, 16)
                  Text(item)
                    .font(AppFont.bodyLarge())
                    .foregroundColor(AppColor.onSurface)
                  Spacer()
                }
                .padding(.horizontal, 16)
                .frame(height: 56)
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
            }
          }
          .padding(.top, 16)
        }
      } else {
        ScrollView {
          VStack(spacing: 0) {
            // 本地结果用 Lazy，书多时不卡
            LazyVStack(spacing: 8) {
              if filteredBooks.isEmpty {
                Text("没有找到匹配的有声书")
                  .font(AppFont.bodyMedium())
                  .foregroundColor(AppColor.onSurfaceVariant)
                  .frame(maxWidth: .infinity, alignment: .center)
                  .padding(.top, 32)
                  .padding(.bottom, 8)
              } else {
                ForEach(filteredBooks) { book in
                  ListBookCard(
                    book: book,
                    sourceLabel: sourceLabel(for: book),
                    progressNote: analysisNote(for: book)
                  )
                    .padding(.horizontal, 8)
                    .onTapGesture {
                      commitSearch()
                      app.openBook(book)
                    }
                }
              }
            }

            // 「在线」段落必须放在 Lazy 容器外：放进 LazyVStack 时，本地结果一多它就被
            // 滚出渲染范围，.task 不触发，表现为「搜索没反应」。
            OnlineSearchSection(query: trimmedQuery) { selection in
              onlineSelection = selection
            }

            Spacer().frame(height: 24)
          }
          .padding(.top, 16)
        }
      }
    }
  }

  private func commitSearch() {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    var list = history.filter { $0 != trimmed }
    list.insert(trimmed, at: 0)
    history = Array(list.prefix(12))
    SearchHistory.save(history)
  }
}

// MARK: - 搜索历史存储

enum SearchHistory {
  private static let key = "timbre.searchHistory"

  static func load() -> [String] {
    UserDefaults.standard.stringArray(forKey: key) ?? []
  }

  static func save(_ items: [String]) {
    UserDefaults.standard.set(items, forKey: key)
  }
}

/// 分页指示器的按压反馈：闲置 55%，按下 100%（对齐安卓 PagerIsland）
private struct PagerIslandButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 1 : 0.55)
      .animation(.easeInOut(duration: 0.15), value: configuration.isPressed)
  }
}

/// 发现页的懒加载壳。
///
/// TabView 的每个页需要稳定的子视图 identity：把 if/else 直接写在 TabView
/// 的 ViewBuilder 里，分支切换会让页面被当成新页，滑动/选中态可能重置。
/// 这里让壳始终存在，只在首次访问后才创建真正的 DiscoverView。
private struct DiscoverPageHost: View {
  var visited: Bool
  var onSelect: (OnlineBookSelection) -> Void

  var body: some View {
    Group {
      if visited {
        DiscoverView(onSelect: onSelect)
      } else {
        ProgressView()
      }
    }
  }
}

// MARK: - 列表卡片

/// 接口名角标（对齐安卓 `OnlineSourceBadge`）：
/// Capsule 底、secondaryContainer、labelMedium 加粗、左右 10 上下 5，外留 8。
/// 安卓显示的是整串接口名（A / B / 企鹅FM），所以这里不做首字母缩写。
struct SourceNameBadge: View {
  var text: String

  var body: some View {
    Text(text)
      .font(AppFont.labelMedium())
      .fontWeight(.bold)
      .foregroundColor(AppColor.onSecondaryContainer)
      .lineLimit(1)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(AppColor.secondaryContainer, in: Capsule())
      .padding(8)
  }
}

struct ListBookCard: View {
  var book: Book
  var sourceLabel: String?
  /// WebDAV 导入后章节时长解析中的提示（非 nil 时替代剩余时长显示）
  var progressNote: String? = nil

  private var showProgress: Bool { book.progress > 0.05 }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        BookCoverView(book: book, size: 76)
          .frame(width: 76, height: 76)
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          .padding(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 0))

        VStack(alignment: .leading, spacing: 0) {
          Text(book.author.isEmpty ? "未知作者" : book.author.uppercased())
            .font(AppFont.labelSmall())
            .foregroundColor(AppColor.onSurfaceVariant)
            .lineLimit(1)
          Text(book.title)
            .font(AppFont.titleSmall())
            .foregroundColor(AppColor.onSurface)
            .lineLimit(2)
            .padding(.top, 1)
          HStack(spacing: 0) {
            Text(progressNote ?? book.remainingText)
              .font(AppFont.labelMedium())
              .foregroundColor(AppColor.onSurfaceVariant)
            Spacer(minLength: 8)
            if book.progress > 0 {
              Text(Format.percent(book.progress))
                .font(AppFont.labelMedium())
                .foregroundColor(AppColor.onSurfaceVariant)
            }
          }
          .padding(.top, 4)
          .padding(.trailing, 12)
        }
        .padding(.leading, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(height: 92)

      if showProgress {
        M3ProgressBar(fraction: book.progress)
          .padding(.leading, 12)
          .padding(.trailing, 12)
          .padding(.bottom, 10)
      }
    }
    .background(
      RoundedRectangle(cornerRadius: AppRadius.extraLarge, style: .continuous)
        .fill(AppColor.surfaceContainerLow)
    )
    .overlay(alignment: .topTrailing) {
      if let badge = sourceLabel {
        SourceNameBadge(text: badge)
      }
    }
    .contentShape(RoundedRectangle(cornerRadius: AppRadius.extraLarge, style: .continuous))
  }
}

// MARK: - 网格卡片

struct GridBookCard: View {
  var book: Book
  var width: CGFloat
  var sourceLabel: String?
  /// WebDAV 导入后章节时长解析中的提示（非 nil 时替代剩余时长显示）
  var progressNote: String? = nil

  private var contentWidth: CGFloat { max(0, width - 24) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // 封面宽度要扣掉卡片左右各 12pt 的内边距，否则会比网格单元格宽出 24pt，
      // 卡片溢出、一屏只能看到很小一部分（安卓是单元格内 padding 后再画封面）。
      BookCoverView(
        book: book,
        size: contentWidth,
        cornerRadius: AppRadius.large,
        aspect: 4.0 / 3.0
      )

      Text(book.title)
        .font(AppFont.titleMedium())
        .foregroundColor(AppColor.onSurface)
        .lineLimit(3)
        .multilineTextAlignment(.leading)
        .padding(.top, 4)

      HStack(spacing: 0) {
        Text(progressNote ?? book.remainingText)
          .font(AppFont.labelMedium())
          .foregroundColor(AppColor.onSurfaceVariant)
        Spacer(minLength: 4)
        if book.progress > 0 {
          Text(Format.percent(book.progress))
            .font(AppFont.labelMedium())
            .foregroundColor(AppColor.onSurfaceVariant)
        }
      }
      .padding(.top, 2)

      if book.progress > 0.05 {
        M3ProgressBar(fraction: book.progress, track: AppColor.secondaryContainer, rounded: false)
          .padding(.top, 8)
      }
    }
    .padding(.horizontal, 12)
    .padding(.top, 12)
    .frame(width: width, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: AppRadius.extraLarge, style: .continuous)
        .fill(AppColor.surfaceContainerLow)
    )
    .overlay(alignment: .topTrailing) {
      if let badge = sourceLabel {
        SourceNameBadge(text: badge)
      }
    }
    .contentShape(RoundedRectangle(cornerRadius: AppRadius.extraLarge, style: .continuous))
  }
}

// MARK: - 长按底部抽屉

struct BookActionsSheet: View {
  var book: Book
  var onRename: () -> Void
  var onEditCover: () -> Void
  var onRefreshChapters: () -> Void
  var onCacheBook: () -> Void
  var onDelete: () -> Void
  var onCategory: (BookOverviewCategory) -> Void

  /// 在线书源的书（`jdr:`）改封面 / 改名都没意义：
  /// 封面是源给的 URL，改名后端下次刷新会覆盖回去（对齐安卓两处 `return emptyList()`）
  private var isOnline: Bool { book.kind == .jdr }

  var body: some View {
    VStack(spacing: 0) {
      if !isOnline {
        // 安卓 EditBookTitleViewModel：仓库里所有书都能改名，包括 WebDAV 导入的
        M3ListItem(systemName: "textformat", title: "名称", action: onRename)
        M3ListItem(systemName: "photo", title: "更换封面", action: onEditCover)
      } else {
        M3ListItem(
          systemName: "arrow.triangle.2.circlepath",
          title: "更新章节",
          action: onRefreshChapters
        )
        M3ListItem(
          systemName: "arrow.down.circle",
          title: "缓存书籍",
          action: onCacheBook
        )
      }
      M3ListItem(systemName: "trash", title: "删除有声书", action: onDelete)
      if book.overviewCategory != .notStarted {
        M3ListItem(systemName: "hourglass", title: "标记为尚未开始播放", action: {
          onCategory(.notStarted)
        })
      }
      if book.overviewCategory != .current {
        M3ListItem(systemName: "play.circle", title: "标记为正在播放", action: {
          onCategory(.current)
        })
      }
      if book.overviewCategory != .completed {
        M3ListItem(systemName: "checkmark", title: "标记为已结束播放", action: {
          onCategory(.completed)
        })
      }
      Spacer().frame(height: 24)
    }
    .padding(.top, 12)
    .frame(maxWidth: .infinity)
  }

  /// 抽屉高度（行数算出来），让 sheet 贴着内容而不是撑满半屏。
  /// 结构固定：2 个主操作 + 删除 + 2 个「标记为…」（当前分类那个不显示）。
  static func sheetHeight(for book: Book) -> CGFloat {
    12.0 + 5.0 * 56.0 + 24.0
  }
}

// MARK: - 在线书章节拉取进度

/// 恢复备份的在线书第一次打开时要跑一遍接口源脚本（拉章节列表 → 写入章节），
/// 大书要十几秒。之前只发一个 2.2 秒的 toast，界面上看起来就是「点了没反应」，
/// 用户也不知道卡在哪一步 —— 这里把当前步骤、已等待秒数摆出来，并允许取消。
struct ChapterFetchOverlay: View {
  var status: AppState.ChapterFetchStatus
  var onCancel: () -> Void

  private func elapsedText(_ now: Date) -> String {
    let seconds = max(0, Int(now.timeIntervalSince(status.startedAt)))
    if seconds >= 12 { return "已等待 \(seconds) 秒 · 接口源脚本较慢，可以继续等或取消" }
    return "已等待 \(seconds) 秒"
  }

  var body: some View {
    ZStack {
      AppColor.scrim
        .ignoresSafeArea()

      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 12) {
          ProgressView()
            .progressViewStyle(.circular)
            .tint(AppColor.primary)
          Text("正在拉取章节")
            .font(AppFont.titleMedium())
            .foregroundColor(AppColor.onSurface)
        }
        Color.clear.frame(height: 14)

        Text(status.title)
          .font(AppFont.bodyMedium())
          .foregroundColor(AppColor.onSurface)
          .lineLimit(2)
        Color.clear.frame(height: 6)

        Text(status.step)
          .font(AppFont.bodySmall())
          .foregroundColor(AppColor.onSurfaceVariant)
          .fixedSize(horizontal: false, vertical: true)
        Color.clear.frame(height: 6)

        TimelineView(.periodic(from: status.startedAt, by: 1)) { context in
          Text(elapsedText(context.date))
            .font(AppFont.labelSmall())
            .foregroundColor(AppColor.onSurfaceVariant)
        }
        Color.clear.frame(height: 16)

        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Button(action: onCancel) {
            Text("取消")
              .font(AppFont.labelLarge())
              .foregroundColor(AppColor.primary)
              .padding(.horizontal, 12)
              .frame(minWidth: 64, minHeight: 40)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(24)
      .frame(maxWidth: 320, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 28, style: .continuous)
          .fill(AppColor.surfaceContainerHigh)
      )
      .padding(.horizontal, 24)
    }
  }
}
