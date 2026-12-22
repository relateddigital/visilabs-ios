//
//  PushDebug.swift
//  VisilabsExample
//
//  Pusha tıklandığında (uygulama kapalı / arkaplan / açık) payload'ı, sendCampaignParameters'a
//  verilen parametreleri ve bu sırada çıkan HTTP isteklerini bir modal içinde gösterir.
//

import UIKit
import VisilabsIOS

// MARK: - Model

struct PushDebugEntry: Codable {
    var date: Date
    var source: String
    var payload: String
    var campaignParameters: [String: String]
    var sent: Bool
    var note: String?
    var requests: [String]
}

// MARK: - Store

final class PushDebugStore {
    static let shared = PushDebugStore()
    static let didChange = Notification.Name("PushDebugStoreDidChange")

    private let key = "PushDebugStore.entries"
    private let lock = NSLock()
    private var entries: [PushDebugEntry]

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([PushDebugEntry].self, from: data) {
            entries = decoded
        } else {
            entries = []
        }
    }

    var all: [PushDebugEntry] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    func add(_ entry: PushDebugEntry) {
        lock.lock()
        entries.append(entry)
        if entries.count > 20 { entries.removeFirst(entries.count - 20) }
        persistLocked()
        lock.unlock()
        notify()
    }

    /// Son push tıklamasından itibaren 30 sn içinde çıkan istekleri son kayda ekler.
    func appendRequest(_ text: String) {
        lock.lock()
        guard var last = entries.last, Date().timeIntervalSince(last.date) < 30 else {
            lock.unlock()
            return
        }
        last.requests.append(text)
        entries[entries.count - 1] = last
        persistLocked()
        lock.unlock()
        notify()
    }

    func clear() {
        lock.lock()
        entries.removeAll()
        persistLocked()
        lock.unlock()
        notify()
    }

    private func persistLocked() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func notify() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: PushDebugStore.didChange, object: nil)
        }
    }
}

// MARK: - HTTP isteklerini yakalayan URLProtocol (SDK URLSession.shared kullandığı için çalışır)

final class PushDebugURLProtocol: URLProtocol {
    private static let handledKey = "PushDebugURLProtocolHandled"
    private var dataTask: URLSessionDataTask?

    static func install() {
        URLProtocol.registerClass(PushDebugURLProtocol.self)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard URLProtocol.property(forKey: handledKey, in: request) == nil else { return false }
        guard let url = request.url, let scheme = url.scheme, scheme.hasPrefix("http") else { return false }
        // Sadece son push tıklamasından sonraki 30 sn içindeki istekler loglanır
        guard let last = PushDebugStore.shared.all.last, Date().timeIntervalSince(last.date) < 30 else { return false }
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else { return }
        URLProtocol.setProperty(true, forKey: PushDebugURLProtocol.handledKey, in: mutable)
        let original = request
        let session = URLSession(configuration: .default)
        dataTask = session.dataTask(with: mutable as URLRequest) { [weak self] data, response, error in
            guard let self = self else { return }
            var text = "\(original.httpMethod ?? "GET") \(original.url?.absoluteString ?? "-")"
            if let headers = original.allHTTPHeaderFields, !headers.isEmpty {
                text += "\nHeaders: \(headers)"
            }
            if let body = PushDebugURLProtocol.bodyString(of: original) {
                text += "\nBody: \(body)"
            }
            if let http = response as? HTTPURLResponse {
                text += "\n→ HTTP \(http.statusCode)"
                if let data = data, !data.isEmpty, let s = String(data: data.prefix(500), encoding: .utf8) {
                    text += "\n→ \(s)"
                }
            } else if let error = error {
                text += "\n→ HATA: \(error.localizedDescription)"
            }
            PushDebugStore.shared.appendRequest(text)

            if let response = response {
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            if let data = data { self.client?.urlProtocol(self, didLoad: data) }
            if let error = error {
                self.client?.urlProtocol(self, didFailWithError: error)
            } else {
                self.client?.urlProtocolDidFinishLoading(self)
            }
        }
        dataTask?.resume()
    }

    override func stopLoading() { dataTask?.cancel() }

    private static func bodyString(of request: URLRequest) -> String? {
        if let body = request.httpBody {
            return String(data: body, encoding: .utf8)
        }
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return String(data: data, encoding: .utf8)
        }
        return nil
    }
}

// MARK: - Push tıklama işleyici

enum PushDebug {

    /// Push'a tıklandığında çağrılır: parametreleri çıkarır, gönderir ve debug modalını açar.
    static func handleTap(userInfo: [AnyHashable: Any], source: String) {
        var properties = [String: String]()
        collectCampaignParameters(from: userInfo, into: &properties)

        // Uygulama tamamen kapalıyken açıldığında createAPI henüz çağrılmamıştır (Home ekranındaki butonla
        // çağrılıyor). Visilabs.callAPI() bu durumda assert ile crash eder, bu yüzden önce kayıtlı profille başlatılır.
        var skipReason: String?
        if !properties.isEmpty {
            skipReason = ensureVisilabsReady()
        }
        let willSend = !properties.isEmpty && skipReason == nil

        PushDebugStore.shared.add(PushDebugEntry(date: Date(),
                                                 source: source,
                                                 payload: prettyJSON(userInfo),
                                                 campaignParameters: properties,
                                                 sent: willSend,
                                                 note: skipReason,
                                                 requests: []))
        if willSend {
            Visilabs.callAPI().sendCampaignParameters(properties: properties)
        }
        presentWhenReady()
    }

    /// createAPI çağrılmadıysa kayıtlı profille çağırır. Başlatılamazsa nedenini döner, başarılıysa nil.
    private static func ensureVisilabsReady() -> String? {
        if Visilabs.initializeCalled() { return nil }
        let profile = DataManager.readVisilabsProfile() ?? visilabsProfile
        guard !profile.organizationId.isEmpty, !profile.profileId.isEmpty, !profile.dataSource.isEmpty else {
            return "Visilabs başlatılmamış ve kayıtlı profil (organizationId/profileId/dataSource) yok. "
                + "Home ekranından bir kez createAPI yapın."
        }
        Visilabs.createAPI(organizationId: profile.organizationId, profileId: profile.profileId,
                           dataSource: profile.dataSource,
                           inAppNotificationsEnabled: profile.inAppNotificationsEnabled,
                           channel: profile.channel,
                           requestTimeoutInSeconds: profile.requestTimeoutInSeconds,
                           geofenceEnabled: profile.geofenceEnabled,
                           askLocationPermmissionAtStart: profile.askLocationPermmissionAtStart,
                           maxGeofenceCount: profile.maxGeofenceCount,
                           isIDFAEnabled: profile.isIDFAEnabled,
                           loggingEnabled: true,
                           isTest: profile.IsTest,
                           captureApiKey: profile.captureApiKey)
        return nil
    }

    private static func collectCampaignParameters(from dictionary: [AnyHashable: Any],
                                                  into properties: inout [String: String]) {
        for (anyKey, value) in dictionary {
            guard let key = anyKey as? String else { continue }
            if let nested = value as? [AnyHashable: Any] {
                collectCampaignParameters(from: nested, into: &properties)
                continue
            }
            let isCampaignKey = key.lowercased().hasPrefix("utm_") || key == "OM.zn" || key == "OM.zpc"
            guard isCampaignKey else { continue }
            let stringValue = "\(value)".trimmingCharacters(in: .whitespacesAndNewlines)
            if !stringValue.isEmpty, properties[key] == nil {
                properties[key] = stringValue
            }
        }
    }

    private static func prettyJSON(_ object: [AnyHashable: Any]) -> String {
        let stringKeyed = Dictionary(uniqueKeysWithValues: object.map { ("\($0.key)", $0.value) })
        if JSONSerialization.isValidJSONObject(stringKeyed),
           let data = try? JSONSerialization.data(withJSONObject: stringKeyed,
                                                  options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "\(object)"
    }

    // MARK: Modal sunumu

    /// Uygulama tamamen kapalıyken açıldıysa pencere hazır olana kadar (en fazla ~15 sn) bekler.
    static func presentWhenReady(attempt: Int = 0) {
        DispatchQueue.main.async {
            if let top = topViewController() {
                if top is PushDebugViewController { return }
                let vc = PushDebugViewController()
                vc.modalPresentationStyle = .pageSheet
                top.present(vc, animated: true)
            } else if attempt < 30 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    presentWhenReady(attempt: attempt + 1)
                }
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let windows: [UIWindow]
        if #available(iOS 13.0, *) {
            windows = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
        } else {
            windows = UIApplication.shared.windows
        }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first,
              var top = window.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

// MARK: - Modal

final class PushDebugViewController: UIViewController {

    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .white

        let titleLabel = UILabel()
        titleLabel.text = "Push Debug"
        titleLabel.font = .boldSystemFont(ofSize: 17)

        let closeButton = UIButton(type: .system)
        closeButton.setTitle("Kapat", for: .normal)
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)

        let copyButton = UIButton(type: .system)
        copyButton.setTitle("Kopyala", for: .normal)
        copyButton.addTarget(self, action: #selector(copyText), for: .touchUpInside)

        let clearButton = UIButton(type: .system)
        clearButton.setTitle("Temizle", for: .normal)
        clearButton.addTarget(self, action: #selector(clearAll), for: .touchUpInside)

        let bar = UIStackView(arrangedSubviews: [closeButton, titleLabel, clearButton, copyButton])
        bar.axis = .horizontal
        bar.distribution = .equalSpacing
        bar.translatesAutoresizingMaskIntoConstraints = false

        textView.isEditable = false
        textView.font = UIFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        textView.textColor = .black
        textView.backgroundColor = .white
        textView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(bar)
        view.addSubview(textView)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            textView.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8)
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                               name: PushDebugStore.didChange, object: nil)
        reload()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func close() { dismiss(animated: true) }

    @objc private func copyText() { UIPasteboard.general.string = textView.text }

    @objc private func clearAll() { PushDebugStore.shared.clear() }

    @objc private func reload() {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy HH:mm:ss"
        let entries = PushDebugStore.shared.all
        guard !entries.isEmpty else {
            textView.text = "Henüz push tıklaması yok."
            return
        }
        var out = ""
        for entry in entries.reversed() {
            out += "════════════════════════\n"
            out += "[\(formatter.string(from: entry.date))] Kaynak: \(entry.source)\n\n"
            out += "PAYLOAD:\n\(entry.payload)\n\n"
            if entry.sent {
                out += "sendCampaignParameters GÖNDERİLDİ:\n"
                for (k, v) in entry.campaignParameters.sorted(by: { $0.key < $1.key }) {
                    out += "  \(k) = \(v)\n"
                }
            } else if let note = entry.note {
                out += "sendCampaignParameters GÖNDERİLMEDİ: \(note)\n"
            } else {
                out += "sendCampaignParameters GÖNDERİLMEDİ (payload'da utm_* / OM.zn / OM.zpc yok)\n"
            }
            out += "\nHTTP İSTEKLERİ (\(entry.requests.count)):\n"
            if entry.requests.isEmpty {
                out += entry.sent ? "  (bekleniyor / henüz istek yok)\n" : "  -\n"
            }
            for (i, r) in entry.requests.enumerated() {
                out += "\n#\(i + 1) \(r)\n"
            }
            out += "\n"
        }
        textView.text = out
    }
}
