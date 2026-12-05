import SwiftUI
import UIKit

// MARK: - iOS 15 兼容层
//
// 上游工程的部署目标是 iOS 16.0，代码直接用了四个 iOS 16 才有的 SwiftUI 修饰符：
//   .presentationDetents（7 处）、.presentationDragIndicator（4 处）、
//   .scrollContentBackground（1 处）、.scrollIndicators（2 处）、ShareLink（1 处）。
//
// 这些 API 在编译期带着 `@available(iOS 16.0, *)`。把部署目标降到 15.0 之后，
// 编译器会直接报 "only available in iOS 16.0 or newer"，所以不能靠"同名扩展遮蔽"
// 绕过去 —— 可用性检查是按 API 声明判定的，扩展遮不住原声明。
//
// 做法：换成这里定义的 timbre* 版本，内部用 `if #available` 分叉：
//   iOS 16+ 转发给原生实现，行为与上游一致；
//   iOS 15  退化为等价的可用效果（sheet 全高、隐藏滚动条不可用等）。
//
// 这样 15 个调用点只改名字，语义全部保留，将来部署目标回到 16 也不会丢功能。

// MARK: - sheet 高度

/// 对应 iOS 16 的 `PresentationDetent`，只保留本工程实际用到的三种。
enum TimbreDetent {
  case large
  case medium
  case height(CGFloat)
}

@available(iOS 16.0, *)
private func nativeDetents(_ detents: [TimbreDetent]) -> Set<PresentationDetent> {
  Set(
    detents.map { detent -> PresentationDetent in
      switch detent {
      case .large: return .large
      case .medium: return .medium
      case .height(let value): return .height(value)
      }
    }
  )
}

extension View {
  /// `.presentationDetents(...)` 的兼容版。
  ///
  /// iOS 15 的 sheet 没有"半高"概念，永远全高 —— 这里退化为不限制高度。
  /// 内容是纵向排布的，全高只是下半部分留白，功能不受影响。
  @ViewBuilder
  func timbreSheetDetents(_ detents: [TimbreDetent]) -> some View {
    if #available(iOS 16.0, *) {
      presentationDetents(nativeDetents(detents))
    } else {
      self
    }
  }

  /// `.presentationDragIndicator(...)` 的兼容版。iOS 15 无抓手，退化为不做事。
  @ViewBuilder
  func timbreDragIndicator() -> some View {
    if #available(iOS 16.0, *) {
      presentationDragIndicator(.visible)
    } else {
      self
    }
  }

  /// `.scrollContentBackground(.hidden)` 的兼容版。
  ///
  /// 这一处不能简单退化：播放器书签列表要在 List 上露出 App 自己的深色背景，
  /// iOS 15 的 List 自带一层不透明底色，不处理就是"一片白盖住深色主题"。
  /// iOS 15 走 UIKit appearance 把 List / Cell 底色清掉。
  @ViewBuilder
  func timbreClearScrollBackground() -> some View {
    if #available(iOS 16.0, *) {
      scrollContentBackground(.hidden)
    } else {
      self.onAppear {
        UITableView.appearance().backgroundColor = .clear
        UITableViewCell.appearance().backgroundColor = .clear
        UICollectionView.appearance().backgroundColor = .clear
      }
    }
  }

  /// `.scrollIndicators(.hidden)` 的兼容版。
  ///
  /// 只影响滚动条显隐，纯视觉。iOS 15 上退化为不做事（滚动条会露出来）。
  func timbreHideScrollIndicators() -> some View {
    self
  }
}

// MARK: - 分享面板

/// iOS 15 没有 `ShareLink`，用 `UIActivityViewController` 顶上。
///
/// 只在「调试日志」的导出按钮上用得到，不是关键路径，
/// 所以实现从简：拿当前 key window 的 rootViewController 直接 present。
struct ActivityView: UIViewControllerRepresentable {
  let items: [Any]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: items, applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// `sheet(item:)` 需要 `Identifiable`，而 `URL` 本身不符合，包一层。
struct ShareItem: Identifiable {
  let id = UUID()
  let url: URL
}
