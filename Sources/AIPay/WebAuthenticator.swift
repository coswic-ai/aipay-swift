#if canImport(AuthenticationServices) && (os(iOS) || os(macOS) || os(visionOS))
  import AuthenticationServices
  import Foundation

  #if canImport(UIKit)
    import UIKit
  #elseif canImport(AppKit)
    import AppKit
  #endif

  /// Signs in through the system's sign-in window (`ASWebAuthenticationSession`), as RFC 8252 requires
  /// of native apps (never an embedded web view).
  ///
  /// The callback is taken from the configured redirect URI:
  /// - an https callback (`https://yourapp.com/auth/aipay`) needs iOS 17.4 / macOS 14.4 or later and
  ///   the Associated Domains entitlement `webcredentials:yourapp.com` (the system checks that service
  ///   type in the domain's apple-app-site-association file);
  /// - a reverse-domain custom scheme (`com.yourapp.ios:/oauth/callback`) works on every supported
  ///   version.
  ///
  /// ```swift
  /// let session = AIPaySession(config: config)
  /// try await session.signIn(using: AIPayWebAuthenticator())
  /// ```
  ///
  /// Cancelling the calling task closes the window (`ConnectError` with kind `.cancelled`).
  public struct AIPayWebAuthenticator: AIPayWebAuthenticating {
    /// Share the browser's cookies with Safari (false, the default) so a user already signed in to AI
    /// Pay there does not type the password again; true for a private window that keeps nothing.
    public let prefersEphemeralWebBrowserSession: Bool
    private let anchorProvider: (@MainActor @Sendable () -> ASPresentationAnchor?)?

    /// - Parameters:
    ///   - prefersEphemeralWebBrowserSession: see the property.
    ///   - anchor: the window to show the sign-in sheet over; default: the app's key window.
    public init(
      prefersEphemeralWebBrowserSession: Bool = false,
      anchor: (@MainActor @Sendable () -> ASPresentationAnchor?)? = nil
    ) {
      self.prefersEphemeralWebBrowserSession = prefersEphemeralWebBrowserSession
      self.anchorProvider = anchor
    }

    public func authenticate(url: URL, redirectURI: String) async throws -> URL {
      let callback = try AppleCallback(redirectURI: redirectURI)
      let ephemeral = prefersEphemeralWebBrowserSession
      let anchorProvider = anchorProvider
      let call = await WebAuthenticationCall()
      let callbackURL: URL = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
          Task { @MainActor in
            call.start(
              url: url, callback: callback, ephemeral: ephemeral, anchor: anchorProvider?() ?? keyWindow(),
              continuation: continuation)
          }
        }
      } onCancel: {
        Task { @MainActor in call.cancel() }
      }
      guard callbackMatches(callbackURL, redirectURI: redirectURI) else {
        throw ConnectError(.redirectMismatch, "callback URL is not the configured redirect URI (restart the flow)", status: 400)
      }
      return callbackURL
    }
  }

  /// One sign-in window: keeps the session alive while it is shown.
  @MainActor
  final class WebAuthenticationCall {
    private var session: ASWebAuthenticationSession?
    private var provider: AnchorProvider?
    private var continuation: CheckedContinuation<URL, any Error>?
    private var cancelled = false

    func start(
      url: URL, callback: AppleCallback, ephemeral: Bool, anchor: ASPresentationAnchor?,
      continuation: CheckedContinuation<URL, any Error>
    ) {
      self.continuation = continuation
      if cancelled {
        finish(.failure(ConnectError(.cancelled, "sign-in cancelled")))
        return
      }
      guard let anchor else {
        finish(
          .failure(
            ConnectError(
              .configuration,
              "no window to show the sign-in sheet over: call signIn while the app is in the foreground, or pass AIPayWebAuthenticator(anchor:)"
            )))
        return
      }
      // @Sendable: the system may call it off the main thread, so it must not inherit main-actor isolation.
      let completion: @Sendable (URL?, (any Error)?) -> Void = { callbackURL, error in
        let result: Result<URL, any Error>
        if let callbackURL {
          result = .success(callbackURL)
        } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
          result = .failure(ConnectError(.cancelled, "the user closed the sign-in window"))
        } else if let error {
          result = .failure(ConnectError(.configuration, "the sign-in window could not run: \(error.localizedDescription)"))
        } else {
          result = .failure(ConnectError(.invalidResponse, "the sign-in window returned nothing"))
        }
        // Also drops the session and with it this closure's hold on `self`.
        Task { @MainActor in self.finish(result) }
      }
      let session: ASWebAuthenticationSession
      switch callback {
      case .customScheme(let scheme):
        session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme, completionHandler: completion)
      case .https(let host, let path):
        guard #available(iOS 17.4, macOS 14.4, visionOS 1.1, *) else {
          finish(
            .failure(
              ConnectError(
                .configuration,
                "an https redirect URI needs iOS 17.4 / macOS 14.4 or later for ASWebAuthenticationSession; on older systems register a reverse-domain custom scheme such as com.yourapp.ios:/oauth/callback"
              )))
          return
        }
        session = ASWebAuthenticationSession(
          url: url, callback: .https(host: host, path: path), completionHandler: completion)
      }
      let provider = AnchorProvider(anchor: anchor)
      session.prefersEphemeralWebBrowserSession = ephemeral
      session.presentationContextProvider = provider  // held weakly by the session: kept in `self.provider`
      self.provider = provider
      self.session = session
      if !session.start() {
        finish(.failure(ConnectError(.configuration, "the sign-in window could not start")))
      }
    }

    func cancel() {
      cancelled = true
      session?.cancel()
      // The completion handler is not documented to run after cancel(): finish here (finish runs once).
      finish(.failure(ConnectError(.cancelled, "the sign-in was cancelled")))
    }

    private func finish(_ result: Result<URL, any Error>) {
      session = nil
      provider = nil
      let continuation = self.continuation
      self.continuation = nil
      continuation?.resume(with: result)
    }
  }

  /// Gives the sign-in session the window to show over.
  final class AnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    let anchor: ASPresentationAnchor

    init(anchor: ASPresentationAnchor) {
      self.anchor = anchor
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
  }

  @MainActor
  private func keyWindow() -> ASPresentationAnchor? {
    #if canImport(UIKit)
      let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
      return windows.first(where: \.isKeyWindow) ?? windows.first
    #elseif canImport(AppKit)
      return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first
    #else
      return nil
    #endif
  }

  /// The callback ASWebAuthenticationSession watches for, from the redirect URI.
  enum AppleCallback: Equatable, Sendable {
    case customScheme(String)
    case https(host: String, path: String)

    init(redirectURI: String) throws {
      if let problem = redirectURIProblem(redirectURI) { throw ConnectError(.configuration, problem) }
      guard let components = URLComponents(string: redirectURI), let scheme = components.scheme?.lowercased() else {
        throw ConnectError(.configuration, "AI Pay: the redirect URI is not a URL (got \(redirectURI))")
      }
      switch scheme {
      case "https":
        guard let host = components.host, !host.isEmpty, components.port == nil || components.port == 443 else {
          throw ConnectError(
            .configuration, "AI Pay: an https redirect URI for ASWebAuthenticationSession needs a host on the default https port (got \(redirectURI))")
        }
        self = .https(host: host, path: components.path.isEmpty ? "/" : components.path)
      case "http":
        throw ConnectError(
          .configuration,
          "AI Pay: ASWebAuthenticationSession cannot return to a loopback http address; on iOS and macOS use a Universal Link or a reverse-domain custom scheme (got \(redirectURI))")
      default:
        self = .customScheme(scheme)
      }
    }
  }
#endif
