import AuthenticationServices
import Foundation
import Reach5
import Reach5Facebook
import Reach5Google
import LocalAuthentication
import UIKit
import UserNotifications

#if targetEnvironment(macCatalyst)
// we don't add WeChat by default in order to be able to launch the app on mac Catalyst in order to test on local (more easily than with a simulator)
// Facebook itself provided a fix on the latest version apparently
// WeChat appears to just not be able to run on Catalyst at all
#else
    // Peut-être qu'un jour je serai capable de modifier les dépendance cocoapods par plateforme
    // https://betterprogramming.pub/why-dont-my-pods-compile-with-mac-catalyst-and-how-can-i-solve-it-ffc3fbec824e
    // Ce lien suggère une solution mais je ne vois pas les même choses dans Build Phases, je ne vois pas les dépendances Facebook et WeChat
    // import Reach5WeChat
#endif

// TODO:
// cf. wireframe de JC pour d'autres idées : https://miro.com/app/board/uXjVOMB0pG4=/
//   - notamment : affichage des jetons quand on est connecté et demande d'introspection
// Pouvoir sélectionner entre plusieurs confs ReachFive
// - ensuite en choisir une avec Xcode Custom Environment Variables : https://derrickho328.medium.com/xcode-custom-environment-variables-681b5b8674ec
// Essayer d'améliorer la navigation pour qu'il n'y ait pas tous ces retours en arrière inutiles quand on navigue les onglets à la main
// Apparemment sur Mac Catalyst pour que le remplissage automatique des mots de passe fonctionne il faut mettre "l'appid" dans apple-app-site-association. cf. https://developer.apple.com/videos/play/wwdc2019/516?time=289
// register for revocation notification dans l'app (https://developer.apple.com/videos/play/wwdc2022/10122/?time=738)
// gérer l'upgrade d'un mot de passe vers SIWA ou mdp fort : https://developer.apple.com/videos/play/wwdc2020/10666
// synchroniser les règles de mdp de la console avec les password rules, à mettre dans la conf de l'app (https://developer.apple.com/videos/play/wwdc2020/10666?time=658)
// voir si les SMS 2FA sont auto-complétés

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    static let storage = SecureStorage()

    /// La reco pour la redirectURI de [https://datatracker.ietf.org/doc/html/rfc8252#section-7.1](RFC 8252) est:
    /// - apps MUST use a URI scheme based on a domain name under their control, expressed in reverse order, as recommended by Section 3.8 of [RFC7595] for private-use URI schemes
    /// - Following the requirements of Section 3.2 of [RFC3986], as there is no naming authority for private-use URI scheme redirects, only a single slash ("/") appears after the scheme component.
    ///
    /// A complete example of a redirect URI utilizing a private-use URI scheme is:
    ///
    ///     com.example.app:/oauth2redirect/example-provider
    static let sdkLocal = SdkConfig(
        domain: "local-sandbox.og4.me",
        clientId: "9DKRdQyDLpaJqQQQAR9K"
    )

    static let sdkRemote = SdkConfig(
        domain: "integ-qa-fonctionnelle.reach5.net",
        clientId: "9DKRdQyDLpaJqQQQAR9K"
    )

    static let providers: [ProviderCreator] = [
        GoogleProvider(variant: "one_tap"),
        FacebookProvider(),
        AppleProvider(variant: "natif"),
        WebProvider(name: .bconnect, variant: "natif", mode: .customScheme),
    ]
    static let internalConfig = SdkInternalConfig(loggingEnabled: true)
    #if targetEnvironment(macCatalyst)
        static let macLocal: ReachFive = .init(sdkConfig: sdkLocal, providersCreators: providers, storage: storage, sdkInternalConfig: internalConfig)
        static let macRemote: ReachFive = .init(sdkConfig: sdkRemote, providersCreators: providers, storage: storage, sdkInternalConfig: internalConfig)
        let reachfive = macLocal
    #else
        static let local: ReachFive = .init(sdkConfig: sdkLocal, providersCreators: providers, storage: storage, sdkInternalConfig: internalConfig)
        static let remote: ReachFive = .init(sdkConfig: sdkRemote, providersCreators: providers, storage: storage, sdkInternalConfig: internalConfig)
        #if targetEnvironment(simulator)
            let reachfive = local
        #else
            let reachfive = remote
        #endif
    #endif

    @MainActor
    static func reachfive() -> ReachFive {
        let app = UIApplication.shared.delegate as! AppDelegate
        return app.reachfive
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        print("application:didFinishLaunchingWithOptions:\(launchOptions ?? [:])")

        reachfive.addPasswordlessCallback { result in
            print("addPasswordlessCallback \(result)")
            NotificationCenter.default.post(name: .DidReceiveLoginCallback, object: nil, userInfo: ["result": result])
        }
        reachfive.addMfaCredentialRegistrationCallback { result in
            print("addMfaCredentialRegistrationCallback \(result)")
            NotificationCenter.default.post(name: .DidReceiveMfaVerifyEmail, object: nil, userInfo: ["result": result])
        }
        reachfive.addEmailVerificationCallback { result in
            print("addEmailVerificationCallback \(result)")
            NotificationCenter.default.post(name: .DidReceiveEmailVerificationCallback, object: nil, userInfo: ["result": result])
        }

        Task {
            let _ = try await self.reachfive.initialize()
            SettingsViewController.selectedScopes = UserDefaults.standard.stringArray(forKey: "selectedScopes") ?? self.reachfive.scope

            if let window = self.window, let rootViewController = window.rootViewController {
                let defaults = UserDefaults.standard
                let selectedStartupActions = defaults.string(forKey: "selectedStartupAction")
                print("selectedStartupActions \(selectedStartupActions)")

                switch selectedStartupActions {
                case "Use refreshAccessToken at startup":
                    Task {
                        guard let token = Self.storage.getToken() else { return }
                        await rootViewController.handleAuthToken {
                            try await self.reachfive.refreshAccessToken(authToken: token)
                        }
                    }
                case "Use login with request at startup":
                    if #available(iOS 16, *) {
                        Task {
                            await rootViewController.handleLoginFlow {
                                let loginRequest = NativeLoginRequest(presenting: Presentation(from: rootViewController), scopes: SettingsViewController.selectedScopes, origin: #function)
                                return try await self.reachfive.login(withRequest: loginRequest, usingModalAuthorizationFor: [.Passkey, .Password, .SignInWithApple], display: .IfImmediatelyAvailableCredentials, captcha: CaptchaStore.take())
                            }
                        }
                    }
                default: break
                }
            }
        }

        let appleIDProvider = ASAuthorizationAppleIDProvider()
        // Ceci est l'id tel que renvoyé par Apple dans idToken.sub ou AppleIDCredential.user
        appleIDProvider.getCredentialState(forUserID: "000707.3cc381460bce4bcc96e6fd5abdc1f121.1742") { credentialState, _ in
            switch credentialState {
            case .authorized: print("Apple Id state: authorized")
            case .revoked: print("Apple Id state: revoked")
            case .notFound: print("Apple Id state: not found")
            case .transferred: print("Apple Id state: transferred")
            default:
                break
            }
        }

        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.delegate = self
        notificationCenter.setNotificationCategories([ReachFive.cibaNotificationCategory])
        notificationCenter.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            print("Notification authorization granted=\(granted) error=\(String(describing: error))")
            Task { @MainActor in Self.notificationsAllowed = granted }
        }
        // The device token does not depend on the user's answer to the authorization prompt
        application.registerForRemoteNotifications()

        return reachfive.application(application, didFinishLaunchingWithOptions: launchOptions)
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        print("APNs device token: \(deviceToken.map { String(format: "%02x", $0) }.joined())")
        Self.apnsDeviceToken = deviceToken
        Task { await Self.registerPushDevice() }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("APNs registration failed: \(error)")
        Self.pushDeviceStatus = "APNs failed: \(error.localizedDescription)"
    }

    func application(_ application: UIApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
        reachfive.application(application, continue: userActivity, restorationHandler: restorationHandler)
    }

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        reachfive.application(app, open: url, options: options)
    }

    func applicationWillResignActive(_ application: UIApplication) {
        print("applicationWillResignActive")
        // Sent when the application is about to move from active to inactive state. This can occur for certain types of temporary interruptions (such as an incoming phone call or SMS message) or when the user quits the application and it begins the transition to the background state.
        // Use this method to pause ongoing tasks, disable timers, and invalidate graphics rendering callbacks. Games should use this method to pause the game.
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        print("applicationDidEnterBackground")
        // Use this method to release shared resources, save user data, invalidate timers, and store enough application state information to restore your application to its current state in case it is terminated later.
        // If your application supports background execution, this method is called instead of applicationWillTerminate: when the user quits.
    }

    func applicationWillEnterForeground(_ application: UIApplication) {
        // Called as part of the transition from the background to the active state; here you can undo many of the changes made on entering the background.
        print("applicationWillEnterForeground")
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        print("applicationDidBecomeActive")
        // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.
        reachfive.applicationDidBecomeActive(application)
    }

    func applicationWillTerminate(_ application: UIApplication) {
        print("applicationWillTerminate")
        // Called when the application is about to terminate. Save data if appropriate. See also applicationDidEnterBackground:.
    }

    func applicationDidFinishLaunching(_ application: UIApplication) {
        print("applicationDidFinishLaunching")
    }

    func applicationProtectedDataWillBecomeUnavailable(_ application: UIApplication) {
        print("applicationProtectedDataWillBecomeUnavailable")
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        print("applicationProtectedDataDidBecomeAvailable")
    }
}

extension AppDelegate {
    static func withFreshToken<T>(potentiallyStale token: AuthToken, _ body: (_ refreshableToken: AuthToken) async throws -> T) async throws -> T {
        do {
            return try await body(token)
        } catch let ReachFiveError.AuthFailure(_, apiError) where apiError?.errorMessageKey == "error.accessToken.freshness" {
            // Automatically refresh the token if it is stale
            let freshToken = try await reachfive().refreshAccessToken(authToken: token)
            AppDelegate.storage.setToken(freshToken)
            return try await body(freshToken)
        }
    }
}

extension NSNotification.Name {
    static let DidReceiveLoginCallback = Notification.Name("DidReceiveLoginCallback")
    static let DidReceiveMfaVerifyEmail = Notification.Name("DidReceiveMfaVerifyEmail")
    static let DidReceiveEmailVerificationCallback = Notification.Name("DidReceiveEmailVerificationCallback")
}

extension UITableView {
    func dequeueDefaultReusableCell(withIdentifier identifier: String, for indexPath: IndexPath, text: String, secondaryText: String? = nil) -> UITableViewCell {
        let cell = dequeueReusableCell(withIdentifier: identifier, for: indexPath)

        var content = cell.defaultContentConfiguration()

        content.text = text
        content.secondaryText = secondaryText
        content.prefersSideBySideTextAndSecondaryText = true

        content.textProperties.font = UIFont.preferredFont(forTextStyle: .body)
        content.textProperties.adjustsFontForContentSizeCategory = true
        content.textProperties.adjustsFontSizeToFitWidth = true

        content.secondaryTextProperties.font = UIFont.preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.adjustsFontForContentSizeCategory = true
        content.secondaryTextProperties.adjustsFontSizeToFitWidth = true
        cell.contentConfiguration = content

        return cell
    }
}

// MARK: - Push notifications and CIBA

extension AppDelegate {
    @MainActor static var apnsDeviceToken: Data?
    /// What the profile shows of the push registration, which otherwise only reaches the console
    @MainActor static var pushDeviceStatus = "Waiting for APNs token"
    @MainActor static var notificationsAllowed: Bool?

    /// Registers the device for the logged-in user, once both the APNs token and an access token are known:
    /// at each launch, and after each login.
    @MainActor
    static func registerPushDevice() async {
        guard let deviceToken = apnsDeviceToken else { return }
        guard let authToken = storage.getToken() else {
            pushDeviceStatus = "Not logged in"
            return
        }
        #if DEBUG
            let environment = ApnsEnvironment.sandbox
        #else
            let environment = ApnsEnvironment.production
        #endif
        do {
            let device = try await withFreshToken(potentiallyStale: authToken) { token in
                try await reachfive().registerPushDevice(deviceToken: deviceToken, environment: environment, authToken: token)
            }
            UserDefaults.standard.set(device.id, forKey: "pushDeviceId")
            print("Push device registered: \(device.id) \(device.maskedToken)")
            pushDeviceStatus = "Registered \(device.maskedToken)"
        } catch {
            print("Push device registration failed: \(error)")
            pushDeviceStatus = "Failed: \(error.localizedDescription)"
        }
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    @MainActor
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let ciba = CibaNotification(userInfo: response.notification.request.content.userInfo) else { return }
        print("CIBA notification response: \(response.actionIdentifier) auth_req_id=\(ciba.authReqId)")
        if response.actionIdentifier == CibaNotification.denyActionIdentifier {
            // Denying needs no authentication: it is handled in the background, without opening the app
            guard let authToken = Self.storage.getToken() else { return }
            do {
                try await Self.withFreshToken(potentiallyStale: authToken) { token in
                    try await reachfive.decideCibaRequest(authReqId: ciba.authReqId, decision: .deny, authToken: token)
                }
                print("CIBA request denied")
            } catch {
                print("CIBA deny failed: \(error)")
            }
            return
        }
        // A tap or Approve: show the request, which the user approves only after authenticating again
        guard let rootViewController = window?.rootViewController else { return }
        let approval = UINavigationController(rootViewController: CibaApprovalViewController())
        (rootViewController.presentedViewController ?? rootViewController).present(approval, animated: true)
    }
}

/// Shows the pending CIBA request as the server describes it, not as the notification did, and records the
/// user's decision. Approving requires the device owner's authentication (Face ID, Touch ID or passcode).
final class CibaApprovalViewController: UIViewController {
    private var request: CibaRequest?
    private let label = UILabel()
    private let approveButton = UIButton(type: .system)
    private let denyButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Demande de connexion"
        view.backgroundColor = .systemBackground
        // Presented from a notification, the screen needs its own way out; pushed from the profile, it has the back button
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        }

        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.text = "Chargement…"
        approveButton.setTitle("Approuver", for: .normal)
        denyButton.setTitle("Refuser", for: .normal)
        denyButton.tintColor = .systemRed
        approveButton.accessibilityIdentifier = "ciba.approve"
        denyButton.accessibilityIdentifier = "ciba.deny"
        approveButton.isEnabled = false
        denyButton.isEnabled = false
        approveButton.addAction(UIAction { [weak self] _ in self?.approve() }, for: .touchUpInside)
        denyButton.addAction(UIAction { [weak self] _ in self?.decide(.deny) }, for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [label, approveButton, denyButton])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
        ])

        Task { await load() }
    }

    private func load() async {
        guard let authToken = AppDelegate.storage.getToken() else {
            label.text = "Aucun utilisateur connecté"
            return
        }
        do {
            let request = try await AppDelegate.withFreshToken(potentiallyStale: authToken) { token in
                try await AppDelegate.reachfive().getOngoingCibaRequest(authToken: token)
            }
            self.request = request
            label.text = """
            \(request.clientName ?? request.clientId) demande à vous connecter.

            \(request.bindingMessage ?? "")

            Expire : \(request.expiresAt)
            """
            approveButton.isEnabled = true
            denyButton.isEnabled = true
        } catch {
            label.text = "Aucune demande en attente\n\n\(error.localizedDescription)"
        }
    }

    private func approve() {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Approuver la connexion") { success, error in
            Task { @MainActor in
                if success {
                    self.decide(.approve)
                } else {
                    self.label.text = "Authentification refusée : \(error?.localizedDescription ?? "")"
                }
            }
        }
    }

    private func decide(_ decision: CibaDecision) {
        guard let request, let authToken = AppDelegate.storage.getToken() else { return }
        approveButton.isEnabled = false
        denyButton.isEnabled = false
        Task {
            do {
                try await AppDelegate.withFreshToken(potentiallyStale: authToken) { token in
                    try await AppDelegate.reachfive().decideCibaRequest(authReqId: request.authReqId, decision: decision, authToken: token)
                }
                label.text = decision == .approve ? "Connexion approuvée" : "Connexion refusée"
            } catch {
                label.text = "Échec : \(error.localizedDescription)"
            }
        }
    }
}
