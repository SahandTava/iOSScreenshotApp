import UIKit

/// Guides the user through the three setup steps:
///   1. Enable the keyboard extension + Full Access
///   2. Assign Action Button to ClipCapture Snap
///   3. Start the first capture session
final class OnboardingViewController: UIViewController {

    var onComplete: (() -> Void)?

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private var stepViews: [OnboardingStepView] = []
    private let continueButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupUI()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateStepStatus()
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 24
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 40),
            contentStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            contentStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -40),
        ])

        // Title
        let titleLabel = UILabel()
        titleLabel.text = "Welcome to ClipCapture"
        titleLabel.font = .systemFont(ofSize: 28, weight: .bold)
        titleLabel.textAlignment = .center
        contentStack.addArrangedSubview(titleLabel)

        let subtitleLabel = UILabel()
        subtitleLabel.text = "Capture any screen. Extract any text.\nThree quick steps to get started."
        subtitleLabel.font = .systemFont(ofSize: 16)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        contentStack.addArrangedSubview(subtitleLabel)

        let spacer = UIView()
        spacer.heightAnchor.constraint(equalToConstant: 8).isActive = true
        contentStack.addArrangedSubview(spacer)

        // Step 1: Keyboard
        let step1 = OnboardingStepView(
            number: 1,
            title: "Enable Keyboard",
            description: "Go to Settings > General > Keyboard > Keyboards > Add New Keyboard > ClipCapture.\n\nThen enable \"Allow Full Access\" to let the keyboard read your clips.",
            buttonTitle: "Open Keyboard Settings",
            action: { [weak self] in
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
                // Check status when user returns
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self?.updateStepStatus()
                }
            }
        )
        stepViews.append(step1)
        contentStack.addArrangedSubview(step1)

        // Step 2: Action Button
        let step2 = OnboardingStepView(
            number: 2,
            title: "Assign Action Button",
            description: "Go to Settings > Action Button and set it to Shortcuts > ClipCapture Snap.\n\nThis lets you capture any screen with a single button press.",
            buttonTitle: "I've Done This",
            action: { [weak self] in
                UserDefaults.standard.set(true, forKey: "actionButtonConfigured")
                self?.updateStepStatus()
            }
        )
        stepViews.append(step2)
        contentStack.addArrangedSubview(step2)

        // Step 3: First Capture
        let step3 = OnboardingStepView(
            number: 3,
            title: "Start Capturing",
            description: "You're all set! Tap \"Get Started\" to open the capture screen and arm your first session.",
            buttonTitle: nil,
            action: nil
        )
        stepViews.append(step3)
        contentStack.addArrangedSubview(step3)

        // Continue button
        continueButton.translatesAutoresizingMaskIntoConstraints = false
        continueButton.setTitle("Get Started", for: .normal)
        continueButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        continueButton.backgroundColor = .systemBlue
        continueButton.setTitleColor(.white, for: .normal)
        continueButton.layer.cornerRadius = 14
        continueButton.addTarget(self, action: #selector(continueTapped), for: .touchUpInside)
        contentStack.addArrangedSubview(continueButton)
        continueButton.heightAnchor.constraint(equalToConstant: 56).isActive = true

        // Skip button
        let skipButton = UIButton(type: .system)
        skipButton.setTitle("Skip Setup", for: .normal)
        skipButton.setTitleColor(.secondaryLabel, for: .normal)
        skipButton.addTarget(self, action: #selector(continueTapped), for: .touchUpInside)
        contentStack.addArrangedSubview(skipButton)
    }

    private func updateStepStatus() {
        // Check keyboard status
        // We can't perfectly detect this, so we check if our keyboard has written a "heartbeat"
        let keyboardActive = UserDefaults(suiteName: AppConstants.appGroupID)?
            .bool(forKey: "keyboardHasLoaded") ?? false
        stepViews[0].setCompleted(keyboardActive)

        // Check action button (user-confirmed)
        let actionConfigured = UserDefaults.standard.bool(forKey: "actionButtonConfigured")
        stepViews[1].setCompleted(actionConfigured)

        // Step 3 is always "ready"
        stepViews[2].setCompleted(false)
    }

    @objc private func continueTapped() {
        onComplete?()
    }
}

// MARK: - Onboarding Step View

final class OnboardingStepView: UIView {

    private let checkmark = UIImageView()
    private let numberLabel = UILabel()
    private var actionButton: UIButton?

    init(number: Int, title: String, description: String, buttonTitle: String?, action: (() -> Void)?) {
        super.init(frame: .zero)

        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 16

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        // Header
        let header = UIStackView()
        header.axis = .horizontal
        header.spacing = 12
        header.alignment = .center

        numberLabel.text = "\(number)"
        numberLabel.font = .systemFont(ofSize: 18, weight: .bold)
        numberLabel.textColor = .white
        numberLabel.textAlignment = .center
        numberLabel.backgroundColor = .systemBlue
        numberLabel.layer.cornerRadius = 16
        numberLabel.clipsToBounds = true
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        numberLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true
        numberLabel.heightAnchor.constraint(equalToConstant: 32).isActive = true

        checkmark.image = UIImage(systemName: "checkmark.circle.fill")
        checkmark.tintColor = .systemGreen
        checkmark.translatesAutoresizingMaskIntoConstraints = false
        checkmark.widthAnchor.constraint(equalToConstant: 32).isActive = true
        checkmark.heightAnchor.constraint(equalToConstant: 32).isActive = true
        checkmark.isHidden = true

        let titleLabel = UILabel()
        titleLabel.text = title
        titleLabel.font = .systemFont(ofSize: 18, weight: .semibold)

        header.addArrangedSubview(numberLabel)
        header.addArrangedSubview(checkmark)
        header.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(header)

        let descLabel = UILabel()
        descLabel.text = description
        descLabel.font = .systemFont(ofSize: 14)
        descLabel.textColor = .secondaryLabel
        descLabel.numberOfLines = 0
        stack.addArrangedSubview(descLabel)

        if let buttonTitle = buttonTitle {
            let btn = UIButton(type: .system)
            btn.setTitle(buttonTitle, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
            if let action = action {
                btn.addAction(UIAction { _ in action() }, for: .touchUpInside)
            }
            stack.addArrangedSubview(btn)
            self.actionButton = btn
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func setCompleted(_ completed: Bool) {
        numberLabel.isHidden = completed
        checkmark.isHidden = !completed
        actionButton?.isEnabled = !completed
        if completed {
            actionButton?.setTitle("Done", for: .normal)
            actionButton?.setTitleColor(.systemGreen, for: .normal)
        }
    }
}
