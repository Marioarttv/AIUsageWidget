import Foundation
import Security
import LocalAuthentication
import UsageCore

/// API keys for credit accounts, one generic-password item per account in the login Keychain, under the app's bundle
/// ID. Keys exist only there and in memory for a single request; they are never logged, cached or written elsewhere.
enum CreditKeychain {
    static let service = (Bundle.main.bundleIdentifier ?? "com.mariomanzocco.aiusagewidget") + ".credits"
    /// Serialises every read that switches the process-wide legacy Keychain prompt setting, Claude's included.
    static let interactionLock = NSLock()

    @discardableResult
    static func save(_ key: String, account: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        // Replaced rather than updated, so the new item's access list belongs to this build of the app.
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrLabel as String] = "AI Usage Widget credit account"
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    enum Read { case key(String), missing, busy }
    /// Reads a key without ever showing a Keychain prompt. `busy` when another read (such as a Claude prompt the user
    /// hasn't answered) holds the Keychain for more than a few seconds.
    static func read(account: String) -> Read {
        guard interactionLock.lock(before: Date().addingTimeInterval(5)) else { return .busy }
        defer { interactionLock.unlock() }
        var previous = DarwinBoolean(true)
        SecKeychainGetUserInteractionAllowed(&previous)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne, kSecUseAuthenticationContext as String: context]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else { return .missing }
        return .key(key)
    }

    /// Which accounts have a key, from item attributes only (the keys themselves aren't read).
    static func accountsWithKeys() -> Set<String> {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return [] }
        return Set(list.compactMap { $0[kSecAttrAccount as String] as? String })
    }

    static func delete(account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

/// The outcome of reading one credit account.
enum CreditFetch {
    case reading(CreditSnapshot)
    /// The service refused the key: shown on the card until it works again.
    case rejected(String)
    /// A network problem or a busy service: the last reading stays.
    case failed(String)
}

/// Keys go only to the service's own host: no request follows a redirect.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Reads balances and plans from each service's own API, and nothing else.
enum CreditFetcher {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func fetch(_ service: CreditService, key: String) async -> CreditFetch {
        do {
            switch service {
            case .elevenLabs:
                let subscription = try await get("https://api.elevenlabs.io/v1/user/subscription", header: ("xi-api-key", key))
                // The account's ID only serves to spot two keys of one account; a key without User read access skips it.
                let user = try? await get("https://api.elevenlabs.io/v1/user", header: ("xi-api-key", key))
                return .reading(try CreditParser.elevenLabs(subscription: subscription, user: user, now: Date()))
            case .venice:
                let data = try await get("https://api.venice.ai/api/v1/api_keys/rate_limits", header: ("Authorization", "Bearer " + key))
                return .reading(try CreditParser.venice(data, now: Date()))
            case .atlasCloud:
                let data = try await get("https://api.atlascloud.ai/public/v1/balance", header: ("Authorization", "Bearer " + key))
                return .reading(try CreditParser.atlasCloud(data, now: Date()))
            default:
                return .failed("Not read with a key")
            }
        } catch let error as HTTPFailure {
            switch error.status {
            case 401: return .rejected("Key rejected (401)")
            case 403: return .rejected(service == .atlasCloud ? "Key lacks balance read permission (403)" : "Key not allowed (403)")
            case 429: return .failed("Rate limited · retrying later")
            default: return .failed("\(service.title) answered \(error.status) · showing last reading")
            }
        } catch is CreditParser.Failure {
            return .failed("Unexpected answer from \(service.title)")
        } catch {
            return .failed("Couldn't reach \(service.title) · showing last reading")
        }
    }

    /// The service's own account identity for a key (ElevenLabs only), to recognise duplicates on import.
    static func identity(_ service: CreditService, key: String) async -> String? {
        guard service == .elevenLabs,
              let data = try? await get("https://api.elevenlabs.io/v1/user", header: ("xi-api-key", key)),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = root["user_id"] as? String, !id.isEmpty else { return nil }
        return CreditParser.identity(id)
    }

    struct HTTPFailure: Error { let status: Int }

    private static func get(_ url: String, header: (String, String)) async throws -> Data {
        var request = URLRequest(url: URL(string: url)!)
        request.setValue(header.1, forHTTPHeaderField: header.0)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AIUsageWidget", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HTTPFailure(status: 0) }
        guard http.statusCode == 200 else { throw HTTPFailure(status: http.statusCode) }
        guard data.count < 2_000_000 else { throw CreditParser.Failure.invalid }
        return data
    }
}
