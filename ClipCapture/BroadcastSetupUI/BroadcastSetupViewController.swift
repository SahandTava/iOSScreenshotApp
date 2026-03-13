import ReplayKit

/// Required by ReplayKit for the Broadcast Setup UI Extension.
///
/// This is a minimal implementation — the actual broadcast configuration
/// happens in the main app's Session Screen. This controller simply
/// confirms the broadcast and dismisses immediately.
class BroadcastSetupViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()

        // Immediately signal that setup is complete (no additional UI needed)
        // The user has already configured everything in the main app
        let broadcastURL = URL(string: "clipcapture://broadcast")!

        extensionContext?.completeRequest(
            withBroadcast: broadcastURL,
            setupInfo: nil
        )
    }
}
