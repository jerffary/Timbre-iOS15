import Foundation

/// 决定「播放器报的时长」要不要写回章节。
///
/// 抽成纯函数是刻意的：这是唯一决定写 `chapter.duration` 的地方，
/// 规则能单测，播放器的监听器只负责调用。
///
/// 与安卓 `ChapterDurationHeal` 的关键差异：
/// - 安卓一个分段（mark）就是一个 media item，播放器报的是「分段时长」，
///   所以只有「单个整章分段」才有可比性；
/// - iOS 一个 AVPlayerItem 就是整章，分段只是章内的逻辑坐标，
///   `player.currentItem.duration` 永远是**整章时长**。因此这里对任意
///   mark 数量的章节都用它校正，否则老版本已经能纠正的错误时长会退回去。
///
/// 规则：
/// - 播放器时长无效（≤ 0）→ 不写；
/// - 原时长为 0（仅文件名导入 / 还没探测到）→ 直接写，这是「自愈」的来源；
/// - 原时长已知 → 偏差 ≥ 1 秒才写，避免每次起播都写盘。
enum ChapterDurationHeal {
  static let threshold: Double = 1

  static func healedDuration(chapter: Chapter, playerDuration: Double) -> Double? {
    guard playerDuration.isFinite, playerDuration > 0 else { return nil }
    if chapter.duration <= 0 { return playerDuration }
    if abs(chapter.duration - playerDuration) < 0.001 { return nil }
    return abs(chapter.duration - playerDuration) >= threshold ? playerDuration : nil
  }
}
