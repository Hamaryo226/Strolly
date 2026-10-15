import AuthenticationServices
import Foundation
import UIKit

enum SpotifyAuthError: Error, LocalizedError {
    case missingClientID
    case cancelled
    case stateMismatch
    case missingCode(String?)

    var errorDescription: String? {
        switch self {
        case .missingClientID: return "Client IDが入力されていません"
        case .cancelled: return "ログインがキャンセルされました"
        case .stateMismatch: return "ログイン応答の検証に失敗しました"
        case .missingCode(let error): return "ログインに失敗しました（\(error ?? "unknown")）"
        }
    }
}

/// ASWebAuthenticationSession で認可コードを取得し、トークンに交換する
@MainActor
final class SpotifyAuthService: NSObject {
    private var authSession: ASWebAuthenticationSession?

    func authorize() async throws -> SpotifyTokens {
        guard SpotifyConfig.hasClientID else { throw SpotifyAuthError.missingClientID }
        let pkce = PKCE()

        var components = URLComponents(url: SpotifyConfig.authorizeURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: SpotifyConfig.clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: SpotifyConfig.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "scope", value: SpotifyConfig.scopes.joined(separator: " ")),
        ]

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: components.url!,
                callbackURLScheme: SpotifyConfig.callbackScheme
            ) { url, error in
                if let url {
                    continuation.resume(returning: url)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: SpotifyAuthError.cancelled)
                } else {
                    continuation.resume(throwing: error ?? SpotifyAuthError.cancelled)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            session.start()
        }
        authSession = nil

        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard items.first(where: { $0.name == "state" })?.value == pkce.state else {
            throw SpotifyAuthError.stateMismatch
        }
        guard let code = items.first(where: { $0.name == "code" })?.value else {
            throw SpotifyAuthError.missingCode(items.first(where: { $0.name == "error" })?.value)
        }
        return try await SpotifyTokenRequest.exchange(code: code, verifier: pkce.verifier)
    }
}

extension SpotifyAuthService: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }
}
