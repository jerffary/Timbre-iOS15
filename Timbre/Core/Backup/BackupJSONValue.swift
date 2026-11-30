import Foundation

/// 备份文件里 `extras` 的开放容器。
///
/// 备份格式是跨端契约：安卓、iOS 都会往里写自己的分区，而任何一端都可能
/// 比另一端先升级。所以 `extras` **不能** 用某个具体分区的模型来解码 ——
/// 那样只要对面加了新分区（例如 `bookmarks`），本端的解码就会失败，
/// 或者在重写备份时把不认识的分区整个删掉。
///
/// 这里保留原始 JSON 结构：认识的键由各自的 contributor 解码，
/// 不认识的键原样带着写回去。数字区分整数与浮点，避免 25373 被写成
/// 25373.0 之后对面按 Long 解析失败。
enum BackupJSONValue: Codable, Equatable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([BackupJSONValue])
  case object([String: BackupJSONValue])

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
      return
    }
    if let value = try? container.decode(Bool.self) {
      self = .bool(value)
      return
    }
    if let value = try? container.decode(Int64.self) {
      self = .int(value)
      return
    }
    if let value = try? container.decode(Double.self) {
      self = .double(value)
      return
    }
    if let value = try? container.decode(String.self) {
      self = .string(value)
      return
    }
    if let value = try? container.decode([BackupJSONValue].self) {
      self = .array(value)
      return
    }
    if let value = try? container.decode([String: BackupJSONValue].self) {
      self = .object(value)
      return
    }
    throw DecodingError.dataCorruptedError(
      in: container,
      debugDescription: "备份里出现了无法识别的 JSON 值"
    )
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null:
      try container.encodeNil()
    case .bool(let value):
      try container.encode(value)
    case .int(let value):
      try container.encode(value)
    case .double(let value):
      try container.encode(value)
    case .string(let value):
      try container.encode(value)
    case .array(let value):
      try container.encode(value)
    case .object(let value):
      try container.encode(value)
    }
  }

  var arrayValue: [BackupJSONValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  var objectValue: [String: BackupJSONValue]? {
    if case .object(let value) = self { return value }
    return nil
  }
}

extension BackupJSONValue {
  /// 把一个 Encodable 结构转成备份里的 JSON 值（各 contributor 组装分区用）
  init(encodable value: some Encodable) throws {
    let data = try JSONEncoder().encode(value)
    self = try JSONDecoder().decode(BackupJSONValue.self, from: data)
  }

  /// 把分区还原成具体模型；结构不对时抛错，由调用方按「本段恢复 0 条」处理
  func decode<T: Decodable>(_ type: T.Type) throws -> T {
    let data = try JSONEncoder().encode(self)
    return try JSONDecoder().decode(type, from: data)
  }
}
