import Combine
import Foundation

final class SettingsStore: ObservableObject {
  @Published var settings: AppSettings {
    didSet {
      TLSPolicy.trustAllCertificates = settings.trustAllCertificates
      persist()
    }
  }

  init() {
    if let data = try? Data(contentsOf: AppPaths.settingsFile),
      let decoded = try? JSONCoding.decoder().decode(AppSettings.self, from: data)
    {
      settings = decoded
    } else {
      settings = AppSettings()
    }
    // 启动即生效：网络层第一次发请求之前就得知道要不要接管证书挑战
    TLSPolicy.trustAllCertificates = settings.trustAllCertificates
  }

  private func persist() {
    guard let data = try? JSONCoding.encoder().encode(settings) else { return }
    try? data.write(to: AppPaths.settingsFile, options: .atomic)
  }
}
