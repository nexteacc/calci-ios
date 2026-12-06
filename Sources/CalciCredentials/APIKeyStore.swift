import Foundation
import Security

public enum APIKeyStore {
    private static func item(_ service: String) -> SharedKeychainItem {
        SharedKeychainItem(service: service, account: "personal")
    }

    public static func read(_ service: String = "Calci.OpenAI") -> String? { item(service).data().flatMap { String(data: $0, encoding: .utf8) } }
    public static func save(_ key: String, _ service: String = "Calci.OpenAI") -> Bool { item(service).save(Data(key.utf8)) }
    public static func remove(_ service: String = "Calci.OpenAI") -> Bool { item(service).remove() }
}

public enum KeyboardHand: String {
    case left
    case right
    case bottom

    private static let item = SharedKeychainItem(service: "Calci.KeyboardLayout", account: "hand")

    public static func read() -> Self {
        guard let data = item.data(), let value = String(data: data, encoding: .utf8), let hand = Self(rawValue: value) else { return .right }
        return hand
    }

    public func save() -> Bool { Self.item.save(Data(rawValue.utf8)) }
}

public struct InkSetupStatus: Codable {
    public var session: String
    public var chinese: String
    public var english: String
    public var chineseProgress: Double?
    public var englishProgress: Double?
    public var updated: Double

    public init(session: String, chinese: String, english: String, chineseProgress: Double? = nil,
                englishProgress: Double? = nil, updated: Double = Date().timeIntervalSince1970) {
        self.session = session
        self.chinese = chinese
        self.english = english
        self.chineseProgress = chineseProgress
        self.englishProgress = englishProgress
        self.updated = updated
    }
}

@MainActor
public enum InkSetupLink {
    private struct Request: Codable {
        let session: String
        let active: Bool
        let updated: Double
    }

    private static let request = SharedKeychainItem(service: "Calci.HandwritingSetup", account: "request")
    private static let status = SharedKeychainItem(service: "Calci.HandwritingSetup", account: "status")

    public static func postRequest(_ session: String, active: Bool) {
        if !active, let current = request.decode(Request.self), current.session != session { return }
        let value = Request(session: session, active: active, updated: Date().timeIntervalSince1970)
        if request.encode(value) {
            let name = CFNotificationName(rawValue: "com.sheng.calci.ink-setup" as CFString)
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, nil, nil, true)
        }
    }

    public static func activeRequest() -> String? {
        guard let current = request.decode(Request.self), current.active, !current.session.isEmpty,
              (0...6).contains(Date().timeIntervalSince1970 - current.updated) else { return nil }
        return current.session
    }

    public static func readStatus() -> InkSetupStatus? { status.decode(InkSetupStatus.self) }

    public static func postStatus(_ value: InkSetupStatus) { status.encode(value) }
}

private struct SharedKeychainItem {
    let service: String
    let account: String

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: Bundle.main.object(forInfoDictionaryKey: "CalciCredentialGroup") as? String ?? ""]
    }

    func data() -> Data? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    func decode<T: Decodable>(_ type: T.Type) -> T? {
        guard let bytes = data() else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }

    @discardableResult
    func encode<T: Encodable>(_ value: T) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return save(data)
    }

    func save(_ data: Data) -> Bool {
        let values: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status != errSecItemNotFound { return status == errSecSuccess }
        let added = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        if added == errSecDuplicateItem { return SecItemUpdate(query as CFDictionary, values as CFDictionary) == errSecSuccess }
        return added == errSecSuccess
    }

    func remove() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
