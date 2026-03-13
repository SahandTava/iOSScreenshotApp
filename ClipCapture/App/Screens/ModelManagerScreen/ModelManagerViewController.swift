import UIKit

/// Manages on-device VLM model downloads, storage, and benchmarking.
///
/// Shows available models, their download status, disk usage, and RAM requirements.
/// Users can download, delete, and benchmark models against a sample screenshot.
final class ModelManagerViewController: UITableViewController {

    /// Represents a VLM model available for download
    struct ModelInfo {
        let id: String
        let name: String
        let description: String
        let sizeGB: Double
        let ramGB: Double
        let runtime: String // "coreml" or "mlx"
        var isDownloaded: Bool
        var isDownloading: Bool
        var downloadProgress: Float
    }

    private var models: [ModelInfo] = [
        ModelInfo(
            id: "qwen2.5-vl-3b-coreml",
            name: "Qwen 2.5 VL 3B",
            description: "Strong multilingual vision-language model. Excellent CJK support.",
            sizeGB: 2.1,
            ramGB: 3.5,
            runtime: "coreml",
            isDownloaded: false,
            isDownloading: false,
            downloadProgress: 0
        ),
        ModelInfo(
            id: "qwen2.5-vl-3b-mlx",
            name: "Qwen 2.5 VL 3B (MLX)",
            description: "MLX variant with prefix caching for Monitor mode optimization.",
            sizeGB: 2.3,
            ramGB: 3.5,
            runtime: "mlx",
            isDownloaded: false,
            isDownloading: false,
            downloadProgress: 0
        ),
        ModelInfo(
            id: "minicpm-v-2.6-coreml",
            name: "MiniCPM-V 2.6",
            description: "Compact vision model. Good balance of speed and accuracy.",
            sizeGB: 1.8,
            ramGB: 3.0,
            runtime: "coreml",
            isDownloaded: false,
            isDownloading: false,
            downloadProgress: 0
        ),
        ModelInfo(
            id: "fastvlm-0.5b-coreml",
            name: "FastVLM 0.5B",
            description: "Ultra-fast triage model. Use as a pre-filter before larger models.",
            sizeGB: 0.4,
            ramGB: 0.8,
            runtime: "coreml",
            isDownloaded: false,
            isDownloading: false,
            downloadProgress: 0
        ),
        ModelInfo(
            id: "smolvlm-500m-coreml",
            name: "SmolVLM 500M",
            description: "Smallest viable VLM. Fast inference, moderate quality.",
            sizeGB: 0.5,
            ramGB: 1.0,
            runtime: "coreml",
            isDownloaded: false,
            isDownloading: false,
            downloadProgress: 0
        ),
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Models"
        tableView.register(ModelCell.self, forCellReuseIdentifier: ModelCell.reuseID)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 100

        checkDownloadedModels()
    }

    private func checkDownloadedModels() {
        let modelsDir = AppConstants.sharedContainerURL.appendingPathComponent("models", isDirectory: true)
        for i in models.indices {
            let modelDir = modelsDir.appendingPathComponent(models[i].id, isDirectory: true)
            models[i].isDownloaded = FileManager.default.fileExists(atPath: modelDir.path)
        }
        tableView.reloadData()
    }

    // MARK: - DataSource

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return models.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: ModelCell.reuseID, for: indexPath) as! ModelCell
        cell.configure(with: models[indexPath.row])
        cell.onAction = { [weak self] in
            self?.handleModelAction(at: indexPath.row)
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return "Available Models"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let totalDownloaded = models.filter { $0.isDownloaded }.reduce(0.0) { $0 + $1.sizeGB }
        return String(format: "Total downloaded: %.1f GB", totalDownloaded)
    }

    // MARK: - Actions

    private func handleModelAction(at index: Int) {
        if models[index].isDownloaded {
            // Show options: Delete, Benchmark
            let alert = UIAlertController(title: models[index].name, message: nil, preferredStyle: .actionSheet)
            alert.addAction(UIAlertAction(title: "Benchmark", style: .default) { [weak self] _ in
                self?.benchmarkModel(at: index)
            })
            alert.addAction(UIAlertAction(title: "Set as Active", style: .default) { [weak self] _ in
                UserDefaults.standard.set(self?.models[index].id, forKey: "activeVLMModel")
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
            })
            alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
                self?.deleteModel(at: index)
            })
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            present(alert, animated: true)
        } else if !models[index].isDownloading {
            // Start download (simulated — actual download depends on model hosting)
            simulateDownload(at: index)
        }
    }

    private func simulateDownload(at index: Int) {
        models[index].isDownloading = true
        models[index].downloadProgress = 0
        tableView.reloadRows(at: [IndexPath(row: index, section: 0)], with: .automatic)

        // Create the model directory
        let modelsDir = AppConstants.sharedContainerURL.appendingPathComponent("models/\(models[index].id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)

        // Simulate download progress
        // In real implementation, this would use URLSession to download model weights
        var progress: Float = 0
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            progress += Float.random(in: 0.05...0.15)
            if progress >= 1.0 {
                timer.invalidate()
                self.models[index].isDownloading = false
                self.models[index].isDownloaded = true
                self.models[index].downloadProgress = 1.0

                // Write a placeholder file to mark as "downloaded"
                let markerFile = modelsDir.appendingPathComponent("model.info")
                try? "downloaded".write(to: markerFile, atomically: true, encoding: .utf8)
            } else {
                self.models[index].downloadProgress = progress
            }
            self.tableView.reloadRows(at: [IndexPath(row: index, section: 0)], with: .none)
        }
    }

    private func deleteModel(at index: Int) {
        let modelsDir = AppConstants.sharedContainerURL.appendingPathComponent("models/\(models[index].id)", isDirectory: true)
        try? FileManager.default.removeItem(at: modelsDir)
        models[index].isDownloaded = false
        tableView.reloadRows(at: [IndexPath(row: index, section: 0)], with: .automatic)
    }

    private func benchmarkModel(at index: Int) {
        let alert = UIAlertController(
            title: "Benchmark: \(models[index].name)",
            message: "Running inference on sample screenshot...\n\n(This would run the actual model on a captured frame and show latency, memory usage, and output quality.)\n\nRuntime: \(models[index].runtime)\nEstimated RAM: \(models[index].ramGB) GB",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

// MARK: - Model Cell

final class ModelCell: UITableViewCell {
    static let reuseID = "ModelCell"

    private let nameLabel = UILabel()
    private let descLabel = UILabel()
    private let sizeLabel = UILabel()
    private let statusLabel = UILabel()
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let actionButton = UIButton(type: .system)

    var onAction: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        setupUI()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupUI() {
        nameLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        descLabel.font = .systemFont(ofSize: 13)
        descLabel.textColor = .secondaryLabel
        descLabel.numberOfLines = 2
        descLabel.translatesAutoresizingMaskIntoConstraints = false

        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        sizeLabel.textColor = .tertiaryLabel
        sizeLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.isHidden = true

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)

        let textStack = UIStackView(arrangedSubviews: [nameLabel, descLabel, sizeLabel, progressBar])
        textStack.axis = .vertical
        textStack.spacing = 4
        textStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(textStack)
        contentView.addSubview(actionButton)
        contentView.addSubview(statusLabel)

        NSLayoutConstraint.activate([
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            textStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            textStack.trailingAnchor.constraint(equalTo: actionButton.leadingAnchor, constant: -12),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12),

            actionButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            actionButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            actionButton.widthAnchor.constraint(equalToConstant: 80),

            statusLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            statusLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
        ])
    }

    func configure(with model: ModelManagerViewController.ModelInfo) {
        nameLabel.text = model.name
        descLabel.text = model.description
        sizeLabel.text = String(format: "%.1f GB · %@ · RAM: %.1f GB", model.sizeGB, model.runtime.uppercased(), model.ramGB)

        if model.isDownloading {
            actionButton.setTitle("Cancel", for: .normal)
            progressBar.isHidden = false
            progressBar.progress = model.downloadProgress
            statusLabel.text = String(format: "%.0f%%", model.downloadProgress * 100)
            statusLabel.textColor = .systemBlue
        } else if model.isDownloaded {
            actionButton.setTitle("Options", for: .normal)
            progressBar.isHidden = true
            statusLabel.text = "Installed"
            statusLabel.textColor = .systemGreen

            let activeModel = UserDefaults.standard.string(forKey: "activeVLMModel")
            if model.id == activeModel {
                statusLabel.text = "Active"
                statusLabel.textColor = .systemBlue
            }
        } else {
            actionButton.setTitle("Download", for: .normal)
            progressBar.isHidden = true
            statusLabel.text = ""
        }
    }

    @objc private func actionTapped() {
        onAction?()
    }
}
