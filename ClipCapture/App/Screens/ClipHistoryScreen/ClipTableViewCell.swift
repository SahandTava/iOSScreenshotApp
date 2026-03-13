import UIKit

/// Table cell displaying a clip's thumbnail, text preview, and metadata.
final class ClipTableViewCell: UITableViewCell {

    static let reuseID = "ClipTableViewCell"

    private let thumbnailImageView: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentMode = .scaleAspectFill
        iv.clipsToBounds = true
        iv.layer.cornerRadius = 8
        iv.backgroundColor = .tertiarySystemFill
        return iv
    }()

    private let textPreviewLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 14)
        label.numberOfLines = 3
        label.lineBreakMode = .byTruncatingTail
        return label
    }()

    private let timestampLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabel
        return label
    }()

    private let modeBadge: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = .white
        label.textAlignment = .center
        label.layer.cornerRadius = 4
        label.clipsToBounds = true
        return label
    }()

    private let favoriteIndicator: UIImageView = {
        let iv = UIImageView(image: UIImage(systemName: "star.fill"))
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.tintColor = .systemYellow
        iv.isHidden = true
        return iv
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        contentView.addSubview(thumbnailImageView)
        contentView.addSubview(textPreviewLabel)
        contentView.addSubview(timestampLabel)
        contentView.addSubview(modeBadge)
        contentView.addSubview(favoriteIndicator)

        NSLayoutConstraint.activate([
            thumbnailImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            thumbnailImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            thumbnailImageView.widthAnchor.constraint(equalToConstant: 60),
            thumbnailImageView.heightAnchor.constraint(equalToConstant: 44),
            thumbnailImageView.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 8),
            thumbnailImageView.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -8),

            textPreviewLabel.leadingAnchor.constraint(equalTo: thumbnailImageView.trailingAnchor, constant: 12),
            textPreviewLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            textPreviewLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),

            timestampLabel.leadingAnchor.constraint(equalTo: thumbnailImageView.trailingAnchor, constant: 12),
            timestampLabel.topAnchor.constraint(equalTo: textPreviewLabel.bottomAnchor, constant: 4),
            timestampLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),

            modeBadge.leadingAnchor.constraint(equalTo: timestampLabel.trailingAnchor, constant: 8),
            modeBadge.centerYAnchor.constraint(equalTo: timestampLabel.centerYAnchor),
            modeBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            modeBadge.heightAnchor.constraint(equalToConstant: 16),

            favoriteIndicator.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            favoriteIndicator.centerYAnchor.constraint(equalTo: timestampLabel.centerYAnchor),
            favoriteIndicator.widthAnchor.constraint(equalToConstant: 14),
            favoriteIndicator.heightAnchor.constraint(equalToConstant: 14),
        ])
    }

    func configure(text: String, timestamp: Date, mode: String, thumbnail: UIImage?, isFavorited: Bool) {
        textPreviewLabel.text = text
        thumbnailImageView.image = thumbnail

        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        timestampLabel.text = formatter.localizedString(for: timestamp, relativeTo: Date())

        modeBadge.text = " \(mode.uppercased()) "
        modeBadge.backgroundColor = mode == "monitor" ? .systemOrange : .systemBlue

        favoriteIndicator.isHidden = !isFavorited
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailImageView.image = nil
        textPreviewLabel.text = nil
        timestampLabel.text = nil
        favoriteIndicator.isHidden = true
    }
}
