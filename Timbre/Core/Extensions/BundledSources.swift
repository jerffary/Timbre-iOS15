import Foundation

/// 内置书源缺失（随包 .jdr 没打进 .app）
enum BundledSourceError: LocalizedError {
  case missing

  var errorDescription: String? {
    switch self {
    case .missing: return "随包的内置书源缺失或损坏，请重新安装本应用"
    }
  }
}

/// 内置书源：把随 App 一起打包的 `.jdr` 在首次启动时自动装进接口源列表。
///
/// 不直接把源「写死」成已安装状态，而是走正常的 `ExtensionStore.install` ——
/// 这样脚本落盘、脚本缓存失效、每个源的开关状态都和其他导入入口完全一致，
/// 以后换包、卸载、升级也不会出现两套数据。
enum BundledSources {
  /// 随包分发的 .jdr（放在 `Resources/` 下，构建时会被拍平到 .app 根目录）。
  /// 换源包时改这两个常量即可。
  private static let resourceName = "Timbre-sources-1.8.0"
  private static let resourceExtension = "jdr"

  /// 解出来的包缓存住：接口源页会拿它读名字，不能每次 body 求值就重解一遍 zip。
  /// `static let` 本身是懒加载且线程安全，解析失败就一直是 nil。
  private static let cached: JdrPackage? = loadPackage()

  private static func data() -> Data? {
    guard
      let url = Bundle.main.url(forResource: resourceName, withExtension: resourceExtension),
      let data = try? Data(contentsOf: url),
      !data.isEmpty
    else {
      DLog("extensions", "内置书源缺失：\(resourceName).\(resourceExtension)")
      return nil
    }
    return data
  }

  private static func loadPackage() -> JdrPackage? {
    guard let data = data() else { return nil }
    do {
      return try JdrArchive.parse(data: data)
    } catch {
      DLog("extensions", "内置书源解析失败：\(error.localizedDescription)")
      return nil
    }
  }

  /// 随包源包是否可用（用于接口源页决定显不显示那一行）
  static var isAvailable: Bool { cached != nil }

  /// 接口源页展示用的名字（包不在时返回 nil）
  static var displayName: String? { cached?.manifest.name }

  static var version: String? { cached?.manifest.version }

  static var sourceCount: Int { cached?.manifest.sources.count ?? 0 }

  // MARK: - 安装

  /// 首次启动装一次；随包版本变新时自动升级。
  ///
  /// 用户自己卸载过、且随包版本没往前走的情况会被跳过 —— 那是他的选择，
  /// 不能每次启动都把源塞回去。
  static func installIfNeeded(extensions: ExtensionStore, settings: SettingsStore) {
    guard let package = cached else { return }

    let manifest = package.manifest
    let marker = settings.settings.bundledSourcesVersion

    if let installed = extensions.installedExtension(withId: manifest.id) {
      // 已经装着：只在随包版本更新时升级，不覆盖同 id 的手动安装结果
      guard isNewer(manifest.version, than: installed.version) else { return }
    } else if !marker.isEmpty, !isNewer(manifest.version, than: marker) {
      // 装过又被卸载，且随包版本没变：尊重用户的选择
      return
    }

    _ = extensions.install(package: package)
    settings.settings.bundledSourcesVersion = manifest.version
    DLog("extensions", "内置书源已就位：\(manifest.name) v\(manifest.version)")
  }

  /// 用户在接口源页手动点「内置书源」那一行时走这条：不看版本，直接覆盖安装。
  @discardableResult
  static func reinstall(extensions: ExtensionStore, settings: SettingsStore) throws
    -> InstalledExtension
  {
    guard let package = cached else { throw BundledSourceError.missing }
    let installed = extensions.install(package: package)
    settings.settings.bundledSourcesVersion = package.manifest.version
    DLog("extensions", "内置书源已重装：\(installed.name) v\(installed.version)")
    return installed
  }

  // MARK: - 版本比较

  /// `1.10.0 > 1.8.0`：逐段按数字比，缺的段按 0 补
  private static func isNewer(_ lhs: String, than rhs: String) -> Bool {
    let a = parts(lhs)
    let b = parts(rhs)
    for index in 0..<max(a.count, b.count) {
      let left = index < a.count ? a[index] : 0
      let right = index < b.count ? b[index] : 0
      if left != right { return left > right }
    }
    return false
  }

  private static func parts(_ text: String) -> [Int] {
    text
      .split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" || $0 == "+" })
      .map { segment in Int(segment.prefix(while: { $0.isNumber })) ?? 0 }
  }
}
