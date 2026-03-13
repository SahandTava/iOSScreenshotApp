import UIKit
import CoreData

/// Full detail view for a single clip, showing source frame, all derivates,
/// metadata, and actions (copy, re-extract, share, delete).
final class ClipDetailViewController: UIViewController {

    private let clip: NSManagedObject
    private let clipStore: ClipStore

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let frameImageView = UIImageView()
    private let textView = UITextView()
    private let metadataLabel = UILabel()

    init(clip: NSManagedObject, clipStore: ClipStore) {
        self.clip = clip
        self.clipStore = clipStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Clip Detail"
        view.backgroundColor = .systemBackground
        setupUI()
        loadContent()
        setupActions()
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 12),
            contentStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -16),
        ])

        // Source frame image
        frameImageView.contentMode = .scaleAspectFit
        frameImageView.clipsToBounds = true
        frameImageView.layer.cornerRadius = 12
        frameImageView.backgroundColor = .tertiarySystemFill
        frameImageView.translatesAutoresizingMaskIntoConstraints = false
        frameImageView.heightAnchor.constraint(equalToConstant: 200).isActive = true
        contentStack.addArrangedSubview(frameImageView)

        // Extracted text
        let textHeader = UILabel()
        textHeader.text = "Extracted Text"
        textHeader.font = .systemFont(ofSize: 15, weight: .semibold)
        contentStack.addArrangedSubview(textHeader)

        textView.isEditable = false
        textView.font = .systemFont(ofSize: 15)
        textView.backgroundColor = .secondarySystemBackground
        textView.layer.cornerRadius = 10
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.isScrollEnabled = false // Let it grow with content
        contentStack.addArrangedSubview(textView)

        // Metadata
        metadataLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        metadataLabel.textColor = .secondaryLabel
        metadataLabel.numberOfLines = 0
        contentStack.addArrangedSubview(metadataLabel)

        // Derivates section
        let derivatesHeader = UILabel()
        derivatesHeader.text = "Extraction Results"
        derivatesHeader.font = .systemFont(ofSize: 15, weight: .semibold)
        contentStack.addArrangedSubview(derivatesHeader)
    }

    private func loadContent() {
        // Load source frame
        if let framePath = clip.value(forKey: "sourceFramePath") as? String {
            let url = AppConstants.framesDirectoryURL.appendingPathComponent(framePath)
            if let data = try? Data(contentsOf: url) {
                frameImageView.image = UIImage(data: data)
            }
        }

        // Load derivates
        guard let derivates = clip.value(forKey: "derivates") as? Set<NSManagedObject> else { return }

        let sorted = derivates.sorted {
            let p1 = AppConstants.DerivateType(rawValue: ($0.value(forKey: "type") as? String) ?? "")?.displayPriority ?? 0
            let p2 = AppConstants.DerivateType(rawValue: ($1.value(forKey: "type") as? String) ?? "")?.displayPriority ?? 0
            return p1 > p2
        }

        // Show best text in the main text view
        if let best = sorted.first, let text = best.value(forKey: "text") as? String {
            textView.text = text
        }

        // Build metadata string
        let timestamp = clip.value(forKey: "timestamp") as? Date ?? Date()
        let mode = clip.value(forKey: "captureMode") as? String ?? "snap"
        let dateFormatter = DateFormatter()
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .medium

        var meta = "Captured: \(dateFormatter.string(from: timestamp))\n"
        meta += "Mode: \(mode.uppercased())\n"

        for derivate in sorted {
            let type = derivate.value(forKey: "type") as? String ?? "unknown"
            let confidence = derivate.value(forKey: "confidence") as? Float ?? 0
            let timeMs = derivate.value(forKey: "processingTimeMs") as? Int32 ?? 0
            let lang = derivate.value(forKey: "languagePreset") as? String ?? "auto"
            meta += "\n[\(type)] confidence: \(String(format: "%.1f%%", confidence * 100)) | \(timeMs)ms | \(lang)"
        }

        metadataLabel.text = meta

        // Add derivate cards
        for derivate in sorted {
            let card = createDerivateCard(derivate)
            contentStack.addArrangedSubview(card)
        }
    }

    private func createDerivateCard(_ derivate: NSManagedObject) -> UIView {
        let card = UIView()
        card.backgroundColor = .tertiarySystemBackground
        card.layer.cornerRadius = 10

        let type = derivate.value(forKey: "type") as? String ?? "unknown"
        let text = derivate.value(forKey: "text") as? String ?? ""
        let confidence = derivate.value(forKey: "confidence") as? Float ?? 0

        let typeLabel = UILabel()
        typeLabel.text = type
        typeLabel.font = .systemFont(ofSize: 12, weight: .bold)
        typeLabel.textColor = .secondaryLabel
        typeLabel.translatesAutoresizingMaskIntoConstraints = false

        let confLabel = UILabel()
        confLabel.text = String(format: "%.0f%%", confidence * 100)
        confLabel.font = .systemFont(ofSize: 12, weight: .medium)
        confLabel.textColor = confidence > 0.9 ? .systemGreen : (confidence > 0.7 ? .systemYellow : .systemRed)
        confLabel.translatesAutoresizingMaskIntoConstraints = false

        let textLabel = UILabel()
        textLabel.text = String(text.prefix(200))
        textLabel.font = .systemFont(ofSize: 13)
        textLabel.numberOfLines = 4
        textLabel.translatesAutoresizingMaskIntoConstraints = false

        let copyBtn = UIButton(type: .system)
        copyBtn.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        copyBtn.translatesAutoresizingMaskIntoConstraints = false
        copyBtn.tag = text.hashValue
        copyBtn.addTarget(self, action: #selector(copyDerivateText(_:)), for: .touchUpInside)

        card.addSubview(typeLabel)
        card.addSubview(confLabel)
        card.addSubview(textLabel)
        card.addSubview(copyBtn)

        NSLayoutConstraint.activate([
            typeLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            typeLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),

            confLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
            confLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),

            textLabel.topAnchor.constraint(equalTo: typeLabel.bottomAnchor, constant: 6),
            textLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            textLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -44),

            copyBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            copyBtn.centerYAnchor.constraint(equalTo: textLabel.centerYAnchor),
            copyBtn.widthAnchor.constraint(equalToConstant: 30),

            textLabel.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        // Store text for copy action
        objc_setAssociatedObject(copyBtn, &AssociatedKeys.clipText, text, .OBJC_ASSOCIATION_RETAIN)

        return card
    }

    private struct AssociatedKeys {
        static var clipText = "clipText"
    }

    @objc private func copyDerivateText(_ sender: UIButton) {
        if let text = objc_getAssociatedObject(sender, &AssociatedKeys.clipText) as? String {
            UIPasteboard.general.string = text
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()

            // Brief visual confirmation
            let original = sender.tintColor
            sender.tintColor = .systemGreen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                sender.tintColor = original
            }
        }
    }

    private func setupActions() {
        let copyButton = UIBarButtonItem(
            image: UIImage(systemName: "doc.on.doc"),
            style: .plain,
            target: self,
            action: #selector(copyBestText)
        )
        let shareButton = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.up"),
            style: .plain,
            target: self,
            action: #selector(shareClip)
        )
        let deleteButton = UIBarButtonItem(
            image: UIImage(systemName: "trash"),
            style: .plain,
            target: self,
            action: #selector(deleteClip)
        )
        deleteButton.tintColor = .systemRed

        navigationItem.rightBarButtonItems = [deleteButton, shareButton, copyButton]
    }

    @objc private func copyBestText() {
        UIPasteboard.general.string = textView.text
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    @objc private func shareClip() {
        var items: [Any] = [textView.text ?? ""]
        if let image = frameImageView.image {
            items.append(image)
        }
        let activityVC = UIActivityViewController(activityItems: items, applicationActivities: nil)
        present(activityVC, animated: true)
    }

    @objc private func deleteClip() {
        if let id = clip.value(forKey: "id") as? UUID {
            clipStore.permanentlyDeleteClip(id: id)
            navigationController?.popViewController(animated: true)
        }
    }
}
