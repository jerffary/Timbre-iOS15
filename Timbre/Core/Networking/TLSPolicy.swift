import Foundation
import Security

/// 全局 TLS 策略。
///
/// 有声源的直链常年挂在自签名 / 过期 / 域名不匹配的服务器上（NAS、私人图床、镜像站），
/// 系统会对这些服务器抛 `NSURLErrorServerCertificateUntrusted`（-1202），在播放器里
/// 就显示成「播放失败：此服务器的证书无效」。ATS 只能放行明文 HTTP，对证书链不合法
/// 无能为力，所以必须在 URLSession 层接管 serverTrust 挑战。
///
/// 默认信任所有证书，设置页可以关掉；关掉后恢复系统严格校验。
enum TLSPolicy {
  /// 默认信任所有证书。取值与 `AppSettings.trustAllCertificates` 同步。
  static var trustAllCertificates: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return storedTrustAll
    }
    set {
      lock.lock()
      storedTrustAll = newValue
      lock.unlock()
    }
  }

  private static let lock = NSLock()
  private static var storedTrustAll = true

  /// 命中则应接管挑战。
  static func shouldTrust(_ challenge: URLAuthenticationChallenge) -> Bool {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
      return false
    }
    guard trustAllCertificates else { return false }
    return challenge.protectionSpace.serverTrust != nil
  }

  /// 尝试按当前策略接管挑战。返回 true 表示已经调用过 completionHandler。
  static func trustCompletion(
    _ challenge: URLAuthenticationChallenge,
    _ completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) -> Bool {
    guard shouldTrust(challenge), let trust = challenge.protectionSpace.serverTrust else {
      return false
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
    return true
  }

  /// 共享会话：`URLSession.shared` 没法挂 delegate，凡是走它的请求都换到这里，
  /// 这样封面、`.jdr` 安装、WebDAV 预取也能过自签名证书。
  static let session: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 60
    configuration.timeoutIntervalForResource = 3600
    return URLSession(
      configuration: configuration,
      delegate: TrustAllChallengeDelegate(),
      delegateQueue: nil
    )
  }()
}

/// 会被挂到自建 URLSession 上的证书代理。
///
/// 同时满足 `URLSessionDelegate` 与 `URLSessionTaskDelegate`（后者继承前者），
/// 所以会话级和 task 级的 serverTrust 挑战都能接管 —— 流式 `dataTask` 的挑战默认
/// 走 task delegate，只实现会话级方法是不够的。
final class TrustAllChallengeDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    if TLSPolicy.trustCompletion(challenge, completionHandler) { return }
    completionHandler(.performDefaultHandling, nil)
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    if TLSPolicy.trustCompletion(challenge, completionHandler) { return }
    completionHandler(.performDefaultHandling, nil)
  }
}
