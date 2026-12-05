import SwiftUI

/// 发现页 —— 安卓 `DiscoverContent` 的移植。
///
/// 两级选择：接口源 → 推荐位；点书走主源的 `chapters/audio`（与搜索完全同一条链）。
/// 分页终止条件全部交给 `DiscoverPageState`，这里只判断「该不该发请求」。
struct DiscoverView: View {
  var onSelect: (OnlineBookSelection) -> Void

  @EnvironmentObject private var extensions: ExtensionStore

  @State private var selectedSourceId = ""
  @State private var selectedGroupId = ""
  @State private var paging = DiscoverPageState()
  @State private var loading = false
  @State private var loadingMore = false
  @State private var errorText: String?
  @State private var moreError: String?
  @State private var reloadToken = 0
  /// 换分类后把列表滚回顶部：否则会停在上一分类的滚动位置，直接触发下一页
  @State private var scrollToken = 0
  /// 每个槽位上一次成功的那一页，失败时回退显示，不让页面白屏
  @State private var cachedLists: [String: DiscoverPageState] = [:]
  /// 首屏加载的代号：重试/换槽位时 +1，让在途的「加载更多」结果作废
  @State private var loadGeneration = 0

  private var groups: [DiscoverGroup] { extensions.discoverGroups }
  private var sections: [DiscoverSourceSection] { DiscoverCatalog.sections(from: groups) }

  private var currentSection: DiscoverSourceSection? {
    sections.first { $0.source.id == selectedSourceId }
  }

  private var visibleSlots: [ExtensionRecommenderMeta] { currentSection?.groups ?? [] }

  private var selectedGroup: DiscoverGroup? {
    guard let section = currentSection,
      let meta = section.groups.first(where: { $0.id == selectedGroupId })
    else { return nil }
    return DiscoverGroup(source: section.source, meta: meta)
  }

  var body: some View {
    VStack(spacing: 0) {
      if sections.isEmpty {
        emptyState
      } else {
        sourceChips
        if let text = currentSection?.source.meta.description, !text.isEmpty {
          Text(text)
            .font(AppFont.bodySmall())
            .foregroundColor(AppColor.onSurfaceVariant)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
            .fixedSize(horizontal: false, vertical: true)
        }
        slotChips
        if let text = selectedGroup?.description, !text.isEmpty {
          Text(text)
            .font(AppFont.bodySmall())
            .foregroundColor(AppColor.onSurfaceVariant)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .fixedSize(horizontal: false, vertical: true)
        }
        content
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppColor.background)
    .onAppear(perform: syncSelection)
    .onChange(of: groups.map(\.id)) { _ in syncSelection() }
    .task(id: "\(selectedGroup?.id ?? "")|\(reloadToken)") { await loadFirstPage() }
  }

  // MARK: - 选择

  private func syncSelection() {
    // 用局部快照而不是 currentSection / visibleSlots：@State 赋值后
    // 同一次调用里读计算属性仍可能是旧值，会出现「有源但没有选中槽位」
    let all = sections
    guard let section = all.first(where: { $0.source.id == selectedSourceId }) ?? all.first else {
      selectedSourceId = ""
      selectedGroupId = ""
      return
    }
    selectedSourceId = section.source.id
    if !section.groups.contains(where: { $0.id == selectedGroupId }) {
      selectedGroupId = section.groups.first?.id ?? ""
    }
  }

  // MARK: - 选择器

  private var sourceChips: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("接口源")
        .font(AppFont.labelMedium())
        .foregroundColor(AppColor.onSurfaceVariant)
        .padding(.horizontal, 16)
        .padding(.top, 12)
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(sections) { section in
            DiscoverChip(
              title: section.source.displayName,
              selected: section.source.id == selectedSourceId
            ) {
              selectedSourceId = section.source.id
              selectedGroupId = section.groups.first?.id ?? ""
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
      }
    }
  }

  private var slotChips: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(visibleSlots) { slot in
          DiscoverChip(title: slot.name, selected: slot.id == selectedGroupId) {
            selectedGroupId = slot.id
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 6)
    }
  }

  // MARK: - 列表

  /// 空状态要区分三种原因：没装包 / 装了但源被停用 / 包本身没有推荐位
  private var emptyTitle: String {
    if extensions.extensions.isEmpty { return "未安装带推荐位的接口源" }
    if hasInstalledRecommenders { return "推荐位所在的接口源已停用" }
    return "已安装的接口源没有推荐位"
  }

  private var emptyDetail: String {
    if extensions.extensions.isEmpty {
      return "在「偏好设置 › 接口源」里导入带 recommenders 的 .jdr 扩展包后，这里会出现推荐榜单。"
    }
    if hasInstalledRecommenders {
      return "到「偏好设置 › 接口源」里把带推荐位的源重新打开，发现页就会恢复。"
    }
    return "这些源没有声明 recommenders。如果确认包里带推荐位，请在接口源里重新导入一次 .jdr，让新版本读取配置。"
  }

  private var hasInstalledRecommenders: Bool {
    extensions.extensions.contains { ext in
      ext.sources.contains { !$0.recommenders.isEmpty }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      Spacer()
      Image(systemName: "sparkles")
        .font(.system(size: 44))
        .foregroundColor(AppColor.onSurfaceVariant)
      Text(emptyTitle)
        .font(AppFont.bodyMedium())
        .foregroundColor(AppColor.onSurfaceVariant)
      Text(emptyDetail)
        .font(AppFont.bodySmall())
        .foregroundColor(AppColor.onSurfaceVariant)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 32)
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private var content: some View {
    if loading && paging.items.isEmpty {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if paging.items.isEmpty, let errorText {
      VStack(spacing: 8) {
        Text(errorText)
          .font(AppFont.bodyMedium())
          .foregroundColor(AppColor.onSurfaceVariant)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
        Button("重试") { reloadToken += 1 }
          .font(AppFont.labelLarge())
          .foregroundColor(AppColor.primary)
          .padding(.horizontal, 12)
          .frame(height: 36)
          .overlay(Capsule().strokeBorder(AppColor.outlineVariant, lineWidth: 1))
      }
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if paging.items.isEmpty {
      Text("暂无推荐书籍")
        .font(AppFont.bodyMedium())
        .foregroundColor(AppColor.onSurfaceVariant)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
    } else {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            // 换槽位后回到顶部：锚点必须在列表最前面
            Color.clear.frame(height: 0).id(Self.topAnchor)

            if let errorText {
              refreshErrorBanner(errorText)
            }

            ForEach(paging.items, id: \.discoverKey) { item in
              Button {
                guard let group = selectedGroup else { return }
                onSelect(OnlineBookSelection(item: item, source: group.source))
              } label: {
                OnlineResultRow(item: item)
              }
              .buttonStyle(.plain)
            }

            footer
          }
          .padding(.bottom, 96)
        }
        .timbreHideScrollIndicators()
        .onChange(of: scrollToken) { _ in
          proxy.scrollTo(Self.topAnchor, anchor: .top)
        }
      }
    }
  }

  private static let topAnchor = "discover-top"

  private func refreshErrorBanner(_ text: String) -> some View {
    HStack(spacing: 8) {
      Text(text)
        .font(AppFont.bodySmall())
        .foregroundColor(AppColor.error)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
      Button("重试") { reloadToken += 1 }
        .font(AppFont.labelLarge())
        .foregroundColor(AppColor.primary)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 6)
  }

  @ViewBuilder
  private var footer: some View {
    if loadingMore {
      HStack(spacing: 8) {
        ProgressView().scaleEffect(0.85)
        Text("加载更多…")
          .font(AppFont.bodySmall())
          .foregroundColor(AppColor.onSurfaceVariant)
      }
      .padding(16)
    } else if let moreError {
      HStack(spacing: 8) {
        Text(moreError)
          .font(AppFont.bodySmall())
          .foregroundColor(AppColor.error)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("重试") {
          self.moreError = nil
          loadMore()
        }
        .font(AppFont.labelLarge())
        .foregroundColor(AppColor.primary)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
    } else if paging.endReached {
      Text("已经到底了")
        .font(AppFont.bodySmall())
        .foregroundColor(AppColor.onSurfaceVariant)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    } else {
      // 触底哨兵：Footer 一出现就请求下一页；终止条件由 DiscoverPageState 负责
      Color.clear
        .frame(height: 1)
        .onAppear { loadMore() }
    }
  }

  // MARK: - 加载

  @MainActor
  private func loadFirstPage() async {
    guard let group = selectedGroup else {
      paging = DiscoverPageState()
      loading = false
      errorText = nil
      return
    }
    guard let request = extensions.discoverRequest(for: group) else {
      paging = DiscoverPageState()
      loading = false
      errorText = DiscoverError.sourceScriptMissing(group.source.meta.script).localizedDescription
      return
    }

    // 快速连点槽位时本次 effect 会被取消，只有最后停下来的那个才真的发请求
    // （对齐安卓 250ms delay 去抖）
    do {
      try await Task.sleep(nanoseconds: 250_000_000)
    } catch {
      return
    }
    if Task.isCancelled { return }

    loadGeneration += 1
    loading = true
    loadingMore = false
    errorText = nil
    moreError = nil
    paging = DiscoverPageState()

    do {
      let items = try await DiscoverService.shared.browse(request: request, page: 1)
      if Task.isCancelled { return }
      warnIfUndeclaredShortPage(group: group, itemCount: items.count)
      let fresh = paging.appending(items, pageSize: request.pagingPageSize)
      paging = fresh
      cachedLists[group.id] = fresh
      loading = false
      if !fresh.items.isEmpty { scrollToken += 1 }
    } catch {
      if Task.isCancelled { return }
      // 网络抖一下不该把页面清空：回退到上一次成功的那一页
      paging = cachedLists[group.id] ?? DiscoverPageState()
      errorText = Self.errorText(error)
      loading = false
      if !paging.items.isEmpty { scrollToken += 1 }
    }
  }

  private func loadMore() {
    guard let group = selectedGroup,
      !loading, !loadingMore,
      moreError == nil,
      paging.isStarted, !paging.endReached
    else { return }
    guard let request = extensions.discoverRequest(for: group) else { return }
    let nextPage = paging.page + 1
    let generation = loadGeneration

    loadingMore = true
    Task { @MainActor in
      defer { loadingMore = false }
      do {
        let items = try await DiscoverService.shared.browse(request: request, page: nextPage)
        // 切了推荐位/源、或者首屏已经重载过：这批旧页必须丢掉，
        // 否则会拼进新列表（只比 group.id 挡不住「同槽位重试」这种竞态）
        guard generation == loadGeneration, selectedGroup?.id == group.id else { return }
        let appended = paging.appending(items, pageSize: request.pagingPageSize)
        paging = appended
        cachedLists[group.id] = appended
      } catch {
        guard generation == loadGeneration, selectedGroup?.id == group.id else { return }
        // 保留已加载内容，只在底部显示重试
        moreError = Self.errorText(error)
      }
    }
  }

  /// 源没声明 pageSize 却返回短页 —— 只会表现为「永远只有一页」，
  /// 这里留一条日志，便于在用户反馈前定位（对齐安卓 warnIfUndeclaredShortPage）
  private func warnIfUndeclaredShortPage(group: DiscoverGroup, itemCount: Int) {
    guard group.pageSize == 0, itemCount > 0, itemCount < discoverDefaultPageSize else { return }
    DLog(
      "discover",
      "\(group.source.id)/\(group.groupId) 返回 \(itemCount) 条（<\(discoverDefaultPageSize)）"
        + "但未声明 pageSize，建议在 manifest 里补上"
    )
  }

  /// 把引擎错误翻成用户能照做的提示
  static func errorText(_ error: Error) -> String {
    let raw = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    if raw.lowercased().contains("timeout") || raw.contains("超时") {
      return "连接接口源超时：站点或网络暂时没响应，可点「重试」再试一次。"
    }
    if raw.isEmpty { return "加载失败，可点「重试」再试一次。" }
    return "加载失败：\(raw)"
  }
}

// MARK: - Chip

private struct DiscoverChip: View {
  var title: String
  var selected: Bool
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if selected {
          Image(systemName: "checkmark")
            .font(.system(size: 13, weight: .semibold))
        }
        Text(title)
          .font(AppFont.labelLarge())
          .lineLimit(1)
      }
      .foregroundColor(selected ? AppColor.onSecondaryContainer : AppColor.onSurfaceVariant)
      .padding(.horizontal, 14)
      .frame(height: 32)
      .background(Capsule().fill(selected ? AppColor.secondaryContainer : Color.clear))
      .overlay(
        Capsule().strokeBorder(
          selected ? Color.clear : AppColor.outlineVariant,
          lineWidth: 1
        )
      )
    }
    .buttonStyle(.plain)
  }
}

extension SourceSearchItem {
  /// 列表去重 / ForEach 用的稳定键（与 DiscoverPageState.key 一致）
  var discoverKey: String { DiscoverPageState.key(self) }
}
