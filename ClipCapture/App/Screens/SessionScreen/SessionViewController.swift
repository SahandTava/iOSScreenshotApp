import UIKit
import ReplayKit

/// The primary capture control screen.
///
/// Shows broadcast session status, arm/disarm controls, mode switching,
/// and a live preview of captured frames. Also displays debug diagnostics
/// (frame rate, memory usage, extraction count).
final class SessionViewController: UIViewController {

    private let clipStore: ClipStore
    private let sharedDefaults = UserDefaults(suiteName: AppConstants.appGroupID)

    // MARK: - UI Elements

    private let statusCard = UIView()
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let sessionTimerLabel = UILabel()

    private let broadcastButton = UIButton(type: .system)
    private let broadcastPicker = RPSystemBroadcastPickerView()

    private let modeSegment = UISegmentedControl(items: ["Snap", "Monitor"])
    private let modeDescriptionLabel = UILabel()

    private let statsCard = UIView()
    private let clipsCountLabel = UILabel()
    private let lastCaptureLabel = UILabel()
    private let memoryLabel = UILabel()
    private let framerateLabel = UILabel()

    private let pipToggle = UISwitch()

    private var heartbeatTimer: Timer?
    private var sessionStartTime: Date?

    // MARK: - Init

    init(clipStore: ClipStore) {
        self.clipStore = clipStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Capture"
        view.backgroundColor = .systemBackground
        setupUI()
        setupBroadcastPicker()
        updateStatus()

        // Listen for session state changes
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.sessionEnded
        ) { [weak self] in
            DispatchQueue.main.async { self?.updateStatus() }
        }

        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.storeUpdated
        ) { [weak self] in
            DispatchQueue.main.async { self?.updateStats() }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startHeartbeat()
        updateStatus()
        updateStats()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopHeartbeat()
    }

    // MARK: - UI Setup

    private func setupUI() {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        let contentStack = UIStackView()
        contentStack.axis = .vertical
        contentStack.spacing = 20
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 16),
            contentStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -16),
        ])

        // Status card
        setupStatusCard()
        contentStack.addArrangedSubview(statusCard)

        // Broadcast button
        setupBroadcastButton()
        contentStack.addArrangedSubview(broadcastButton)

        // Mode selector
        setupModeSelector()
        contentStack.addArrangedSubview(modeSegment)
        contentStack.addArrangedSubview(modeDescriptionLabel)

        // Stats card
        setupStatsCard()
        contentStack.addArrangedSubview(statsCard)

        // PiP toggle
        let pipRow = createSettingRow(title: "Show PiP Overlay", control: pipToggle)
        pipToggle.addTarget(self, action: #selector(pipToggleChanged), for: .valueChanged)
        contentStack.addArrangedSubview(pipRow)
    }

    private func setupStatusCard() {
        statusCard.backgroundColor = .secondarySystemBackground
        statusCard.layer.cornerRadius = 16
        statusCard.translatesAutoresizingMaskIntoConstraints = false

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.backgroundColor = .systemGray
        statusDot.layer.cornerRadius = 8

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        statusLabel.text = "Not Armed"

        sessionTimerLabel.translatesAutoresizingMaskIntoConstraints = false
        sessionTimerLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        sessionTimerLabel.textColor = .secondaryLabel
        sessionTimerLabel.text = ""

        statusCard.addSubview(statusDot)
        statusCard.addSubview(statusLabel)
        statusCard.addSubview(sessionTimerLabel)

        NSLayoutConstraint.activate([
            statusCard.heightAnchor.constraint(equalToConstant: 80),

            statusDot.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 20),
            statusDot.centerYAnchor.constraint(equalTo: statusCard.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 16),
            statusDot.heightAnchor.constraint(equalToConstant: 16),

            statusLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 12),
            statusLabel.centerYAnchor.constraint(equalTo: statusCard.centerYAnchor, constant: -10),

            sessionTimerLabel.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 12),
            sessionTimerLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 2),
        ])
    }

    private func setupBroadcastButton() {
        broadcastButton.translatesAutoresizingMaskIntoConstraints = false
        broadcastButton.setTitle("Start Capture Session", for: .normal)
        broadcastButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        broadcastButton.backgroundColor = .systemBlue
        broadcastButton.setTitleColor(.white, for: .normal)
        broadcastButton.layer.cornerRadius = 14
        broadcastButton.heightAnchor.constraint(equalToConstant: 56).isActive = true
    }

    private func setupBroadcastPicker() {
        // The RPSystemBroadcastPickerView provides the system UI for starting a broadcast.
        // We overlay it on top of our custom button so the user taps our styled button
        // but the system picker handles the actual broadcast initiation.
        broadcastPicker.translatesAutoresizingMaskIntoConstraints = false
        broadcastPicker.preferredExtension = "com.clipcapture.app.broadcast"
        broadcastPicker.showsMicrophoneButton = false

        // Make the picker transparent and overlay it on the button
        broadcastPicker.alpha = 0.02 // Nearly invisible but still tappable

        broadcastButton.addSubview(broadcastPicker)
        NSLayoutConstraint.activate([
            broadcastPicker.topAnchor.constraint(equalTo: broadcastButton.topAnchor),
            broadcastPicker.leadingAnchor.constraint(equalTo: broadcastButton.leadingAnchor),
            broadcastPicker.trailingAnchor.constraint(equalTo: broadcastButton.trailingAnchor),
            broadcastPicker.bottomAnchor.constraint(equalTo: broadcastButton.bottomAnchor),
        ])
    }

    private func setupModeSelector() {
        modeSegment.translatesAutoresizingMaskIntoConstraints = false
        modeSegment.selectedSegmentIndex = 0
        modeSegment.addTarget(self, action: #selector(modeChanged), for: .valueChanged)

        modeDescriptionLabel.translatesAutoresizingMaskIntoConstraints = false
        modeDescriptionLabel.font = .systemFont(ofSize: 13)
        modeDescriptionLabel.textColor = .secondaryLabel
        modeDescriptionLabel.numberOfLines = 0
        modeDescriptionLabel.text = "Snap: Tap Action Button to capture one frame and extract text."
    }

    private func setupStatsCard() {
        statsCard.backgroundColor = .secondarySystemBackground
        statsCard.layer.cornerRadius = 16
        statsCard.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = UILabel()
        titleLabel.text = "Session Stats"
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        for label in [clipsCountLabel, lastCaptureLabel, memoryLabel, framerateLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            label.textColor = .secondaryLabel
        }

        clipsCountLabel.text = "Clips: 0"
        lastCaptureLabel.text = "Last capture: --"
        memoryLabel.text = "Extension memory: --"
        framerateLabel.text = "Status: Idle"

        let stack = UIStackView(arrangedSubviews: [
            titleLabel, clipsCountLabel, lastCaptureLabel, memoryLabel, framerateLabel
        ])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false

        statsCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: statsCard.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: statsCard.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: statsCard.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: statsCard.bottomAnchor, constant: -16),
        ])
    }

    private func createSettingRow(title: String, control: UIView) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = .secondarySystemBackground
        container.layer.cornerRadius = 12

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 16)
        label.translatesAutoresizingMaskIntoConstraints = false

        control.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(label)
        container.addSubview(control)

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 52),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            control.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        return container
    }

    // MARK: - State Updates

    private func updateStatus() {
        let isActive = sharedDefaults?.bool(forKey: AppConstants.UserDefaultsKeys.sessionActive) ?? false

        if isActive {
            statusDot.backgroundColor = .systemGreen
            statusLabel.text = "Armed"
            broadcastButton.setTitle("Capture Active", for: .normal)
            broadcastButton.backgroundColor = .systemGreen

            if sessionStartTime == nil {
                sessionStartTime = Date()
            }
        } else {
            statusDot.backgroundColor = .systemGray
            statusLabel.text = "Not Armed"
            sessionTimerLabel.text = ""
            broadcastButton.setTitle("Start Capture Session", for: .normal)
            broadcastButton.backgroundColor = .systemBlue
            sessionStartTime = nil
        }

        let modeString = sharedDefaults?.string(forKey: AppConstants.UserDefaultsKeys.captureMode) ?? "snap"
        modeSegment.selectedSegmentIndex = (modeString == "monitor") ? 1 : 0
    }

    private func updateStats() {
        let clips = clipStore.fetchRecentClips(limit: 1)
        let totalClips = clipStore.fetchRecentClips(limit: 10000).count
        clipsCountLabel.text = "Clips: \(totalClips)"

        if let lastClip = clips.first,
           let timestamp = lastClip.value(forKey: "timestamp") as? Date {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .abbreviated
            lastCaptureLabel.text = "Last capture: \(formatter.localizedString(for: timestamp, relativeTo: Date()))"
        }
    }

    // MARK: - Heartbeat

    private func startHeartbeat() {
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.heartbeat()
        }
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
    }

    private func heartbeat() {
        // Update session timer
        if let start = sessionStartTime {
            let elapsed = Int(Date().timeIntervalSince(start))
            let hours = elapsed / 3600
            let minutes = (elapsed % 3600) / 60
            let seconds = elapsed % 60
            sessionTimerLabel.text = String(format: "Session: %02d:%02d:%02d", hours, minutes, seconds)
        }

        // Check extension heartbeat
        let isActive = sharedDefaults?.bool(forKey: AppConstants.UserDefaultsKeys.sessionActive) ?? false
        if isActive {
            let lastHeartbeat = sharedDefaults?.double(forKey: AppConstants.UserDefaultsKeys.extensionHeartbeat) ?? 0
            let age = Date().timeIntervalSince1970 - lastHeartbeat
            if age > 15 {
                // Extension died
                statusDot.backgroundColor = .systemRed
                statusLabel.text = "Session Lost"
                framerateLabel.text = "Extension: DEAD (no heartbeat for \(Int(age))s)"
            } else {
                framerateLabel.text = "Extension: Active (heartbeat \(Int(age))s ago)"
            }
        }
    }

    // MARK: - Actions

    @objc private func modeChanged() {
        let mode: AppConstants.CaptureMode = modeSegment.selectedSegmentIndex == 1 ? .monitor : .snap
        sharedDefaults?.set(mode.rawValue, forKey: AppConstants.UserDefaultsKeys.captureMode)
        DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.modeChanged)

        switch mode {
        case .snap:
            modeDescriptionLabel.text = "Snap: Tap Action Button to capture one frame and extract text."
        case .monitor:
            let interval = sharedDefaults?.double(forKey: AppConstants.UserDefaultsKeys.monitorInterval) ?? 2.0
            modeDescriptionLabel.text = "Monitor: Auto-detect screen changes every \(Int(interval))s and extract text."
        }
    }

    @objc private func pipToggleChanged() {
        let appDelegate = UIApplication.shared.delegate as? AppDelegate
        if pipToggle.isOn {
            appDelegate?.pipController.start()
        } else {
            appDelegate?.pipController.stop()
        }
    }

    deinit {
        DarwinNotificationCenter.shared.removeObserver(name: AppConstants.Notifications.sessionEnded)
        DarwinNotificationCenter.shared.removeObserver(name: AppConstants.Notifications.storeUpdated)
    }
}
