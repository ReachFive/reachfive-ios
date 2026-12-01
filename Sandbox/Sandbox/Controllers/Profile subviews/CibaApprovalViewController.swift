import LocalAuthentication
import Reach5
import UIKit

/// Shows the pending CIBA request as the server describes it, not as the notification did, and records the
/// user's decision. Approving requires the device owner's authentication (Face ID, Touch ID or passcode).
class CibaApprovalViewController: UIViewController {
    @IBOutlet weak var requestLabel: UILabel!
    @IBOutlet weak var approveButton: UIButton!
    @IBOutlet weak var denyButton: UIButton!

    private var request: CibaRequest?

    override func viewDidLoad() {
        super.viewDidLoad()
        // Presented from a notification, the screen needs its own way out; pushed from the profile, it has the back button
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        }
        Task { await load() }
    }

    private func load() async {
        guard let authToken = AppDelegate.storage.getToken() else {
            requestLabel.text = "No user logged in"
            return
        }
        do {
            let request = try await AppDelegate.withFreshToken(potentiallyStale: authToken) { token in
                try await AppDelegate.reachfive().getOngoingCibaRequest(authToken: token)
            }
            self.request = request
            requestLabel.text = """
            \(request.clientName ?? request.clientId) asks to sign you in.

            \(request.bindingMessage ?? "")

            Expires: \(request.expiresAt)
            """
            approveButton.isEnabled = true
            denyButton.isEnabled = true
        } catch {
            requestLabel.text = "No pending request\n\n\(error.localizedDescription)"
        }
    }

    @IBAction func approve(_ sender: Any) {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Approve the sign-in") { success, error in
            Task { @MainActor in
                if success {
                    self.decide(.approve)
                } else {
                    self.requestLabel.text = "Authentication failed: \(error?.localizedDescription ?? "")"
                }
            }
        }
    }

    @IBAction func deny(_ sender: Any) {
        decide(.deny)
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
                requestLabel.text = decision == .approve ? "Sign-in approved" : "Sign-in denied"
            } catch {
                requestLabel.text = "Failed: \(error.localizedDescription)"
            }
        }
    }
}
