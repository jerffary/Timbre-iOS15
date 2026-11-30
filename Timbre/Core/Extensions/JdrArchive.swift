import Foundation

/// manifest.json 里的一个推荐位（发现页的一个 slot）
///
/// 契约与安卓 `ExtensionRecommenderMeta` 一致：`id` 会作为 `groupId` 传给脚本，
/// `entry` 是脚本挂到 `globalThis` 上的函数名，`pageSize` / `cacheMinutes`
/// 决定宿主怎么翻页、怎么缓存。
struct ExtensionRecommenderMeta: Codable, Identifiable, Hashable {
  var id: String
  var name: String
  /// 脚本里挂到 globalThis 的函数名（字母/下划线开头）
  var entry: String
  /// 伴生脚本路径；外置配置里可由顶层 `script` 继承
  var script: String
  var description: String
  /// 缓存分钟数，0 = 不缓存
  var cacheMinutes: Int
  /// 每页条数：0 = 宿主默认 30，正数 = 精确页大小，-1 = 未知（翻到空页/整页重复为止）
  var pageSize: Int

  init(
    id: String,
    name: String,
    entry: String,
    script: String = "",
    description: String = "",
    cacheMinutes: Int = 0,
    pageSize: Int = 0
  ) {
    self.id = id
    self.name = name
    self.entry = entry
    self.script = script
    self.description = description
    self.cacheMinutes = cacheMinutes
    self.pageSize = pageSize
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, entry, script, description, cacheMinutes, pageSize
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    // 与源 meta 一样逐字段容错：单条坏数据不该让整个包解不出来
    id = (try? c.decode(String.self, forKey: .id)) ?? ""
    name = (try? c.decode(String.self, forKey: .name)) ?? id
    entry = (try? c.decode(String.self, forKey: .entry)) ?? ""
    script = (try? c.decode(String.self, forKey: .script)) ?? ""
    description = (try? c.decode(String.self, forKey: .description)) ?? ""
    cacheMinutes = (try? c.decode(Int.self, forKey: .cacheMinutes)) ?? 0
    pageSize = (try? c.decode(Int.self, forKey: .pageSize)) ?? 0
  }
}

/// 外置推荐位配置（例如 rank.json）
///
/// ```json
/// { "script": "rank.js", "recommenders": [{ "id": "hot", "name": "热门", "entry": "__rec_hot" }] }
/// ```
/// 槽位继承顶层 `script`，也可以单独覆盖（一个源打包多个推荐脚本时）。
struct RecommenderConfig: Codable {
  var script: String
  var recommenders: [ExtensionRecommenderMeta]

  init(script: String = "", recommenders: [ExtensionRecommenderMeta] = []) {
    self.script = script
    self.recommenders = recommenders
  }

  private enum CodingKeys: String, CodingKey { case script, recommenders }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    script = (try? c.decode(String.self, forKey: .script)) ?? ""
    recommenders = (try? c.decode([ExtensionRecommenderMeta].self, forKey: .recommenders)) ?? []
  }
}

/// manifest.json 里的单个源
struct ExtensionSourceMeta: Codable, Identifiable, Hashable {
  var id: String
  var name: String
  var script: String
  var capabilities: [String]
  /// 发现页上显示的源简介
  var description: String
  /// 推荐位（外置配置会在这里被展开合并）
  var recommenders: [ExtensionRecommenderMeta]
  /// 外置推荐位配置的包内路径（保留原值，方便重装/诊断）
  var recommenderConfig: String

  init(
    id: String,
    name: String,
    script: String,
    capabilities: [String],
    description: String = "",
    recommenders: [ExtensionRecommenderMeta] = [],
    recommenderConfig: String = ""
  ) {
    self.id = id
    self.name = name
    self.script = script
    self.capabilities = capabilities
    self.description = description
    self.recommenders = recommenders
    self.recommenderConfig = recommenderConfig
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, script, capabilities, description, recommenders, recommenderConfig
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    // 全部走容错路径：单条源字段缺失/类型不对时只让这条降级，
    // 不能因为一条脏数据把整个已安装列表解码失败（那会导致「装好了也看不到」）。
    id = (try? c.decode(String.self, forKey: .id)) ?? ""
    name = (try? c.decode(String.self, forKey: .name)) ?? id
    script = (try? c.decode(String.self, forKey: .script)) ?? ""
    capabilities =
      (try? c.decode([String].self, forKey: .capabilities))
      ?? ["search", "chapters", "audio"]
    description = (try? c.decode(String.self, forKey: .description)) ?? ""
    recommenders = (try? c.decode([ExtensionRecommenderMeta].self, forKey: .recommenders)) ?? []
    recommenderConfig = (try? c.decode(String.self, forKey: .recommenderConfig)) ?? ""
  }
}

/// manifest.json
struct ExtensionManifest: Codable, Identifiable, Hashable {
  var id: String
  var name: String
  var version: String
  var author: String
  var description: String
  var homepage: String
  var allowInsecure: Bool
  var sources: [ExtensionSourceMeta]

  private enum CodingKeys: String, CodingKey {
    case id, name, version, author, description, homepage, allowInsecure, sources
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
    version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
    author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
    description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
    homepage = try c.decodeIfPresent(String.self, forKey: .homepage) ?? ""
    allowInsecure = try c.decodeIfPresent(Bool.self, forKey: .allowInsecure) ?? false
    sources = try c.decodeIfPresent([ExtensionSourceMeta].self, forKey: .sources) ?? []
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(name, forKey: .name)
    try c.encode(version, forKey: .version)
    try c.encode(author, forKey: .author)
    try c.encode(description, forKey: .description)
    try c.encode(homepage, forKey: .homepage)
    try c.encode(allowInsecure, forKey: .allowInsecure)
    try c.encode(sources, forKey: .sources)
  }
}

struct JdrPackage {
  var manifest: ExtensionManifest
  /// key 是包内路径（与 manifest 里 source.script / recommender.script 一致）
  var scripts: [String: String]

  func script(for source: ExtensionSourceMeta) -> String? {
    scripts[source.script]
  }
}

enum JdrError: LocalizedError {
  case missingManifest
  case badManifest(String)
  case badSource(String)
  case missingScript(String)
  case emptyScript(String)

  var errorDescription: String? {
    switch self {
    case .missingManifest: return "包内缺少 manifest.json"
    case .badManifest(let reason): return "manifest.json 无效：\(reason)"
    case .badSource(let reason): return "源声明无效：\(reason)"
    case .missingScript(let name): return "manifest 引用的脚本不存在：\(name)"
    case .emptyScript(let name): return "脚本文件为空：\(name)"
    }
  }
}

enum JdrArchive {
  static let maxScriptBytes = 5 * 1024 * 1024
  private static let knownCapabilities: Set<String> = ["search", "chapters", "audio"]

  // 与安卓版 JdrArchive 的正则/上限保持一致
  private static let manifestIdPattern = "^[a-z0-9][a-z0-9._-]{1,63}$"
  private static let sourceIdPattern = "^[a-z0-9][a-z0-9_-]{0,63}$"
  private static let entryPattern = "^[A-Za-z_][A-Za-z0-9_]*$"
  private static let maxDescriptionLength = 200
  private static let maxRecommenderPageSize = 100
  private static let maxCacheMinutes = 7 * 24 * 60

  static func parse(data: Data) throws -> JdrPackage {
    let entries = try ZipArchive.entries(in: data)
    guard
      let manifestEntry = entries.first(where: {
        $0.name == "manifest.json" || $0.name.hasSuffix("/manifest.json")
      })
    else {
      throw JdrError.missingManifest
    }
    let manifestData = try ZipArchive.extract(manifestEntry, from: data)
    var manifest: ExtensionManifest
    do {
      manifest = try JSONDecoder().decode(ExtensionManifest.self, from: manifestData)
    } catch {
      throw JdrError.badManifest(error.localizedDescription)
    }

    let prefix = manifestEntry.name.hasSuffix("/manifest.json")
      ? String(manifestEntry.name.dropLast("manifest.json".count))
      : ""

    // 外置推荐位配置先展开：校验与脚本收集都按展开后的 manifest 走
    manifest = try expandRecommenderConfigs(
      manifest,
      prefix: prefix,
      entries: entries,
      archive: data
    )
    try validate(manifest)

    // 主脚本与伴生脚本一起抽出来（同一路径只读一次）
    var scripts: [String: String] = [:]
    for source in manifest.sources {
      var paths: [String] = [source.script]
      paths.append(contentsOf: source.recommenders.map(\.script))
      for path in paths where !path.isEmpty && scripts[path] == nil {
        scripts[path] = try readScript(path, prefix: prefix, entries: entries, archive: data)
      }
    }
    return JdrPackage(manifest: manifest, scripts: scripts)
  }

  // MARK: - 推荐位配置

  /// 把 `sources[].recommenderConfig` 指向的 JSON 合并进内存里的 manifest。
  /// 槽位继承文件顶层 `script`，所以单个源打包多个推荐脚本时不用重复写。
  private static func expandRecommenderConfigs(
    _ manifest: ExtensionManifest,
    prefix: String,
    entries: [ZipArchive.Entry],
    archive: Data
  ) throws -> ExtensionManifest {
    guard manifest.sources.contains(where: { !$0.recommenderConfig.isEmpty }) else {
      return manifest
    }
    var sources: [ExtensionSourceMeta] = []
    for source in manifest.sources {
      guard !source.recommenderConfig.isEmpty else {
        sources.append(source)
        continue
      }
      guard
        let entry = findEntry(source.recommenderConfig, prefix: prefix, entries: entries),
        let raw = try? ZipArchive.extract(entry, from: archive)
      else {
        throw JdrError.badSource(
          "源 \(source.id) 引用的推荐配置文件不存在：\(source.recommenderConfig)"
        )
      }
      // 源作者常用 Windows 记事本存盘（BOM / GB18030），配置 JSON 也要
      // 走与脚本相同的文本解码，否则这类包会「以前能装、升级后装不上」
      guard let text = decodeText(raw), let utf8 = text.data(using: .utf8) else {
        throw JdrError.badSource("推荐配置无法解码：\(source.recommenderConfig)")
      }
      let config: RecommenderConfig
      do {
        config = try JSONDecoder().decode(RecommenderConfig.self, from: utf8)
      } catch {
        throw JdrError.badSource(
          "推荐配置解析失败(\(source.recommenderConfig))：\(error.localizedDescription)"
        )
      }
      guard !config.recommenders.isEmpty else {
        throw JdrError.badSource("推荐配置文件为空：\(source.recommenderConfig)")
      }
      var slots: [ExtensionRecommenderMeta] = []
      for slot in config.recommenders {
        var next = slot
        if next.script.isEmpty { next.script = config.script }
        guard !next.script.isEmpty else {
          throw JdrError.badSource(
            "推荐位 \(slot.id) 缺少 script，且 \(source.recommenderConfig) 未提供默认 script"
          )
        }
        slots.append(next)
      }
      var merged = source
      merged.recommenders = slots
      sources.append(merged)
    }
    var result = manifest
    result.sources = sources
    return result
  }

  // MARK: - 校验

  private static func validate(_ manifest: ExtensionManifest) throws {
    guard matches(manifest.id, manifestIdPattern) else {
      throw JdrError.badManifest("id 非法（需小写字母/数字/._-，2-64 位）：\(manifest.id)")
    }
    guard !manifest.name.trimmingCharacters(in: .whitespaces).isEmpty else {
      throw JdrError.badManifest("name 不能为空")
    }
    guard !manifest.version.trimmingCharacters(in: .whitespaces).isEmpty else {
      throw JdrError.badManifest("version 不能为空")
    }
    guard !manifest.sources.isEmpty else {
      throw JdrError.badManifest("sources 不能为空")
    }

    var seenIds = Set<String>()
    for source in manifest.sources {
      guard matches(source.id, sourceIdPattern) else {
        throw JdrError.badSource("id 非法：\(source.id)")
      }
      guard seenIds.insert(source.id).inserted else {
        throw JdrError.badSource("源 id 重复：\(source.id)")
      }
      guard !source.name.trimmingCharacters(in: .whitespaces).isEmpty else {
        throw JdrError.badSource("源 \(source.id) 的 name 不能为空")
      }
      guard !source.script.trimmingCharacters(in: .whitespaces).isEmpty else {
        throw JdrError.badSource("源 \(source.id) 的 script 不能为空")
      }
      guard isSafeRelativePath(source.script) else {
        throw JdrError.badSource("源 \(source.id) 的 script 路径非法：\(source.script)")
      }
      guard source.recommenderConfig.isEmpty || isSafeRelativePath(source.recommenderConfig) else {
        throw JdrError.badSource(
          "源 \(source.id) 的 recommenderConfig 路径非法：\(source.recommenderConfig)"
        )
      }
      let unknown = Set(source.capabilities).subtracting(knownCapabilities)
      guard unknown.isEmpty else {
        throw JdrError.badSource("源 \(source.id) 含未知能力：\(unknown.sorted().joined(separator: ","))")
      }
      guard source.description.count <= maxDescriptionLength else {
        throw JdrError.badSource("源 \(source.id) 的说明超过 \(maxDescriptionLength) 字")
      }

      var seenRecommenders = Set<String>()
      for slot in source.recommenders {
        guard matches(slot.id, sourceIdPattern) else {
          throw JdrError.badSource("推荐位 id 非法：\(slot.id)")
        }
        guard seenRecommenders.insert(slot.id).inserted else {
          throw JdrError.badSource("源 \(source.id) 的推荐位 id 重复：\(slot.id)")
        }
        guard !slot.name.trimmingCharacters(in: .whitespaces).isEmpty else {
          throw JdrError.badSource("推荐位 \(slot.id) 的 name 不能为空")
        }
        guard !slot.script.trimmingCharacters(in: .whitespaces).isEmpty,
          !slot.entry.trimmingCharacters(in: .whitespaces).isEmpty
        else {
          throw JdrError.badSource("推荐位 \(slot.id) 缺少 script 或 entry")
        }
        guard isSafeRelativePath(slot.script) else {
          throw JdrError.badSource("推荐位 \(slot.id) 的 script 路径非法：\(slot.script)")
        }
        guard slot.pageSize >= -1, slot.pageSize <= maxRecommenderPageSize else {
          throw JdrError.badSource(
            "推荐位 \(slot.id) 的 pageSize 非法：\(slot.pageSize)"
              + "（应为 -1 或 1-\(maxRecommenderPageSize)，0 为默认）"
          )
        }
        guard matches(slot.entry, entryPattern) else {
          throw JdrError.badSource("推荐位 \(slot.id) 的 entry 非法：\(slot.entry)")
        }
        guard slot.description.count <= maxDescriptionLength else {
          throw JdrError.badSource("推荐位 \(slot.id) 的说明超过 \(maxDescriptionLength) 字")
        }
        guard (0...maxCacheMinutes).contains(slot.cacheMinutes) else {
          throw JdrError.badSource(
            "推荐位 \(slot.id) 的 cacheMinutes 需在 0-\(maxCacheMinutes) 之间（0 表示不缓存）"
          )
        }
      }
    }
  }

  // MARK: - 工具

  private static func readScript(
    _ path: String,
    prefix: String,
    entries: [ZipArchive.Entry],
    archive: Data
  ) throws -> String {
    guard let entry = findEntry(path, prefix: prefix, entries: entries) else {
      throw JdrError.missingScript(path)
    }
    guard entry.uncompressedSize <= maxScriptBytes else {
      throw JdrError.badSource("脚本 \(path) 超过 5MB 上限")
    }
    let raw = try ZipArchive.extract(entry, from: archive)
    guard let text = decodeText(raw) else {
      throw JdrError.missingScript(path)
    }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw JdrError.emptyScript(path)
    }
    return text
  }

  /// 包内文件可能被放在一层顶层目录里（zip 打包时的常见形态）
  private static func findEntry(
    _ path: String,
    prefix: String,
    entries: [ZipArchive.Entry]
  ) -> ZipArchive.Entry? {
    let candidates = [prefix + path, path]
    for candidate in candidates {
      if let match = entries.first(where: { $0.name == candidate }) { return match }
    }
    return nil
  }

  /// 包内相对路径：不能是绝对路径、不能有 ".." 段。
  /// 安装时会把 scripts 的键直接拼到扩展目录下写盘，不校验就能写到目录外。
  private static func isSafeRelativePath(_ path: String) -> Bool {
    guard !path.hasPrefix("/"), !path.hasPrefix("\\") else { return false }
    let parts = path.split(separator: "/", omittingEmptySubsequences: true)
    guard !parts.isEmpty else { return false }
    return parts.allSatisfy { $0 != ".." && $0 != "." && !$0.contains("\\") }
  }

  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: .regularExpression) != nil
  }

  /// 优先 UTF-8，其次带 BOM 的 UTF-8 / GB18030（部分源作者在 Windows 记事本里存盘）
  private static func decodeText(_ data: Data) -> String? {
    if let text = String(data: data, encoding: .utf8) {
      return text.replacingOccurrences(of: "\u{FEFF}", with: "")
    }
    // 0x8000_0632 = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000)
    // 直接写常量，省掉 CoreFoundation 的桥接调用
    let gb18030 = String.Encoding(rawValue: 0x8000_0632)
    if let text = String(data: data, encoding: gb18030) { return text }
    return nil
  }
}
