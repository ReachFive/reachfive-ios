import FirebaseCore
import Foundation
import Reach5
import Reach5Firebase

extension Notification.Name {
    /// Posted on the main thread each time the state of ``PushRegistration`` changes
    static let PushRegistrationDidChange = Notification.Name("PushRegistrationDidChange")
}

/// Registers this device for the push notifications of the logged-in user: through FCM when the Firebase project of
/// `Firebase/GoogleService-Info.plist` (not committed) is in the app, through APNs otherwise.
@MainActor
final class PushRegistration {
    enum Provider: String {
        case apns = "APNs"
        case fcm = "FCM"
    }

    enum State {
        case waitingForToken
        case tokenFailed(Error)
        case notLoggedIn
        case registered(PushDevice)
        case failed(Error)
    }

    let provider: Provider

    private(set) var state = State.waitingForToken {
        didSet { NotificationCenter.default.post(name: .PushRegistrationDidChange, object: self) }
    }

    private(set) var apnsDeviceToken: Data?

    /// Configures Firebase when its project is in the app.
    init() {
        if let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist", inDirectory: "Firebase"),
           let options = FirebaseOptions(contentsOfFile: path)
        {
            FirebaseApp.configure(options: options)
            provider = .fcm
        } else {
            provider = .apns
        }
    }

    func didReceive(apnsDeviceToken: Data) {
        self.apnsDeviceToken = apnsDeviceToken
        Task { await register() }
    }

    func didFailToReceiveToken(_ error: Error) {
        state = .tokenFailed(error)
    }

    /// The last registration started, which runs after the previous one and is awaited by ``unregister(authToken:)``
    private var registration: Task<Void, Never>?

    /// Registers the device once both the APNs token and an access token are known: at each launch, and after each login.
    func register() async {
        let previous = registration
        let current = Task {
            await previous?.value
            await performRegistration()
        }
        registration = current
        await current.value
    }

    private func performRegistration() async {
        guard let apnsDeviceToken else { return }
        guard let authToken = AppDelegate.storage.getToken() else {
            state = .notLoggedIn
            return
        }
        #if DEBUG
            let environment = ApnsEnvironment.sandbox
        #else
            let environment = ApnsEnvironment.production
        #endif
        do {
            let pushToken: PushToken = switch provider {
            case .fcm: try await .fcm(apnsDeviceToken: apnsDeviceToken, environment: environment)
            case .apns: .apns(deviceToken: apnsDeviceToken, environment: environment)
            }
            let device = try await AppDelegate.withFreshToken(potentiallyStale: authToken) { token in
                try await AppDelegate.reachfive().registerPushDevice(pushToken, authToken: token)
            }
            print("Push device registered through \(provider.rawValue): \(device.id) \(device.maskedToken)")
            state = .registered(device)
        } catch {
            print("Push device registration failed: \(error)")
            state = .failed(error)
        }
    }

    /// Unregisters the device at logout, so that the user's pushes stop reaching it. Called before the access token is
    /// revoked, since the token is needed for the call. A pending registration is awaited first: otherwise it would
    /// complete after the logout and leave the device registered.
    func unregister(authToken: AuthToken) async {
        await registration?.value
        guard case let .registered(device) = state else { return }
        do {
            try await AppDelegate.withFreshToken(potentiallyStale: authToken) { token in
                try await AppDelegate.reachfive().unregisterPushDevice(id: device.id, authToken: token)
            }
            print("Push device unregistered: \(device.id) \(device.maskedToken)")
        } catch {
            print("Push device unregistration failed: \(error)")
        }
        state = .notLoggedIn
    }
}
