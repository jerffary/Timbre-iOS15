import Foundation

/// 备份里的时间字段：ISO-8601，容忍小数秒。
///
/// 安卓写的是 `Instant.toString()`（例如 `2026-11-30T04:08:00.123Z`），
/// 老版本 iOS 写的是不带小数秒的 `2026-11-30T04:08:00Z`。
/// 写的时候带小数秒（与安卓一致），读的时候两种都认，解析失败由调用方兜底。
enum BackupDateFormat {
  static func string(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  static func date(_ text: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: text) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: text)
  }
}
