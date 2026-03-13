import UIKit

/// A compact cell displaying a clip's text preview in the keyboard carousel.
///
/// Design constraints (memory ceiling ~40MB total for keyboard):
///   - No image data (no thumbnails)
///   - Simple text labels only
///   - prepareForReuse() clears all content
///   - No complex attributed strings or animations
final class ClipPillCell: UICollectionViewCell {

    static let reuseID = "ClipPillCell"

    // MARK: - UI Elements

    private let textLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12)
        label.textColor = .label
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    private let timestampLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 9)
        label.textColor = .secondaryLabel
        return label
    }()

    private let processingIndicator: UIActivityIndicatorView = {
        let indicator = UIActivityIndicatorView(style: .small)
        indicator.translatesAutoresizingMaskIntoConstraints = false
        indicator.hidesWhenStopped = true
        return indicator
    }()

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupUI()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    // MARK: - Setup

    private func setupUI() {
        contentView.backgroundColor = .secondarySystemBackground
        contentView.layer.cornerRadius = 10
        contentView.clipsToBounds = true

        contentView.addSubview(textLabel)
        contentView.addSubview(timestampLabel)
        contentView.addSubview(processingIndicator)

        NSLayoutConstraint.activate([
            textLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            textLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            textLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),

            timestampLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -4),
            timestampLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            timestampLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -8),

            processingIndicator.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            processingIndicator.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    // MARK: - Configuration

    /// Configure with clip data
    func configure(text: String, timestamp: Date) {
        processingIndicator.stopAnimating()
        textLabel.isHidden = false
        timestampLabel.isHidden = false

        textLabel.text = text
        timestampLabel.text = relativeTimestamp(timestamp)

        // Highlight recently captured clips
        let secondsAgo = Date().timeIntervalSince(timestamp)
        if secondsAgo < 10 {
            contentView.backgroundColor = .systemBlue.withAlphaComponent(0.15)
        } else {
            contentView.backgroundColor = .secondarySystemBackground
        }
    }

    /// Configure as a "processing" placeholder
    func configureAsProcessing() {
        textLabel.isHidden = true
        timestampLabel.text = "just now"
        timestampLabel.isHidden = false
        processingIndicator.startAnimating()
        contentView.backgroundColor = .systemYellow.withAlphaComponent(0.1)
    }

    // MARK: - Reuse

    override func prepareForReuse() {
        super.prepareForReuse()
        textLabel.text = nil
        timestampLabel.text = nil
        textLabel.isHidden = false
        timestampLabel.isHidden = false
        processingIndicator.stopAnimating()
        contentView.backgroundColor = .secondarySystemBackground
    }

    // MARK: - Selection Feedback

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.1) {
                self.contentView.alpha = self.isHighlighted ? 0.6 : 1.0
                self.contentView.transform = self.isHighlighted
                    ? CGAffineTransform(scaleX: 0.95, y: 0.95)
                    : .identity
            }
        }
    }

    // MARK: - Helpers

    private func relativeTimestamp(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "\(seconds)s ago" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}
