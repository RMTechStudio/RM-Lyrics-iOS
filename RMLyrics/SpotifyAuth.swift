import Foundation
import AuthenticationServices
import CryptoKit
import Network
import UIKit

/// Spotify 登入：Authorization Code + PKCE。
/// Redirect 用 loopback http://127.0.0.1:3000/spotify/callback，
/// 本機 NWListener 接住後 302 到 rmlyrics://callback 完成 ASWebAuthenticationSession
/// （同類開源 app Lyricar 驗證過的做法；Spotify 不接受自訂 scheme 直接當 redirect）。
@MainActor
final class SpotifyAuth: NSObject, ObservableObject,
                         ASWebAuthenticationPresentationContextProviding {
    static let redirectURI = "http://127.0.0.1:3000/spotify/callback"
    static let scopes = [
        "user-read-currently-playing",
        "user-read-playback-state",
        "user-modify-playback-state",
        "user-top-read",
        "user-read-recently-played",
        "user-library-read",
        "user-library-modify",
        "playlist-modify-private",
        "playlist-modify-public",
    ].joined(separator: " ")

    @Published private(set) var isLoggedIn: Bool = TokenStore.load() != nil

    private var authSession: ASWebAuthenticationSession?
    private var loopback: LoopbackServer?
    private var pendingVerifier: String?
    private var pendingState: String?
    private var pendingClientID: String = ""

    func login(clientID: String) async -> String? {
        let trimmed = clientID.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return "尚未填 Spotify Client ID，請到設定頁填寫（步驟也在設定頁）。"
        }
        pendingClientID = trimmed
        TokenStore.clientID = trimmed

        let verifier = Self.randomString(length: 64)
        pendingVerifier = verifier
        let state = Self.randomString(length: 16)
        pendingState = state
        let challenge = Self.codeChallenge(for: verifier)

        // 先起 loopback listener，ready 後才開授權頁
        let server = LoopbackServer()
        loopback = server
        do {
            try await server.start()
        } catch {
            return "本機回呼伺服器啟動失敗：\(error.localizedDescription)"
        }

        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: trimmed),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: Self.scopes),
        ]
        guard let url = components.url else { return "授權網址組裝失敗" }

        return await withCheckedContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url, callbackURLScheme: "rmlyrics") { [weak self] callbackURL, error in
                Task { @MainActor in
                    guard let self else {
                        continuation.resume(returning: "登入已取消")
                        return
                    }
                    self.loopback?.stop()
                    self.loopback = nil
                    if let error {
                        let nsError = error as NSError
                        if nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                            continuation.resume(returning: "登入已取消")
                        } else {
                            continuation.resume(returning: "登入失敗：\(error.localizedDescription)")
                        }
                        return
                    }
                    guard let callbackURL,
                          let items = URLComponents(url: callbackURL,
                                                    resolvingAgainstBaseURL: false)?.queryItems,
                          let code = items.first(where: { $0.name == "code" })?.value else {
                        let spotifyError = callbackURL.flatMap {
                            URLComponents(url: $0, resolvingAgainstBaseURL: false)?
                                .queryItems?.first(where: { $0.name == "error" })?.value
                        }
                        continuation.resume(returning:
                            "Spotify 未回傳授權碼\(spotifyError.map { "（\($0)）" } ?? "")。請確認開發者後台已加 redirect URI：\(Self.redirectURI)")
                        return
                    }
                    let returnedState = items.first(where: { $0.name == "state" })?.value
                    guard returnedState == self.pendingState else {
                        continuation.resume(returning: "登入狀態驗證失敗，請重試。")
                        return
                    }
                    let result = await self.exchangeCode(code)
                    continuation.resume(returning: result)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            if !session.start() {
                loopback?.stop()
                loopback = nil
                continuation.resume(returning: "無法開啟 Spotify 授權頁")
            }
        }
    }

    private func exchangeCode(_ code: String) async -> String? {
        guard let verifier = pendingVerifier else { return "登入流程異常，請重試。" }
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded",
                     forHTTPHeaderField: "Content-Type")
        let body = "grant_type=authorization_code"
            + "&code=\(SpotifyCommandExecutor.formEncode(code))"
            + "&redirect_uri=\(SpotifyCommandExecutor.formEncode(Self.redirectURI))"
            + "&client_id=\(SpotifyCommandExecutor.formEncode(pendingClientID))"
            + "&code_verifier=\(SpotifyCommandExecutor.formEncode(verifier))"
        req.httpBody = body.data(using: .utf8)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let access = json["access_token"] as? String,
                  let refresh = json["refresh_token"] as? String else {
                let text = String(data: data, encoding: .utf8) ?? ""
                return "換取 token 失敗（HTTP \(status)）：\(text)"
            }
            let expiresIn = json["expires_in"] as? Double ?? 3600
            TokenStore.save(SpotifyTokens(
                accessToken: access, refreshToken: refresh,
                expiresAt: Date().addingTimeInterval(expiresIn)))
            isLoggedIn = true
            return nil
        } catch {
            return "換取 token 失敗：\(error.localizedDescription)"
        }
    }

    func logout() {
        TokenStore.clear()
        isLoggedIn = false
    }

    func refreshLoginState() {
        isLoggedIn = TokenStore.load() != nil
    }

    // MARK: ASWebAuthenticationPresentationContextProviding

    func presentationAnchor(for session: ASWebAuthenticationSession)
        -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.first?.windows.first
        return window ?? ASPresentationAnchor()
    }

    // MARK: PKCE helpers

    private static func randomString(length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var result = ""
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<length {
            result.append(chars[Int.random(in: 0..<chars.count, using: &generator)])
        }
        return result
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// 輕量本機 HTTP listener：只接 Spotify 的 loopback redirect，
/// 回 302 到 rmlyrics://callback?<原 query> 後即關閉。
final class LoopbackServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "rmlyrics.loopback")

    func start() async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: 3000)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !resumed { resumed = true; continuation.resume() }
                case .failed(let error):
                    if !resumed { resumed = true; continuation.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
            data, _, _, _ in
            var location = "rmlyrics://callback"
            if let data, let text = String(data: data, encoding: .utf8),
               let firstLine = text.split(separator: "\r\n").first {
                // GET /spotify/callback?code=...&state=... HTTP/1.1
                let parts = firstLine.split(separator: " ")
                if parts.count >= 2, let queryStart = parts[1].firstIndex(of: "?") {
                    location += String(parts[1][queryStart...])
                }
            }
            let response = "HTTP/1.1 302 Found\r\nLocation: \(location)\r\n"
                + "Content-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: response.data(using: .utf8),
                            completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
