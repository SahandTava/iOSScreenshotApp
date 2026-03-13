import UIKit

/// Settings screen for language presets, pipeline configuration, storage management,
/// monitor mode tuning, and model management.
final class SettingsViewController: UITableViewController {

    private let clipStore: ClipStore
    private let sharedDefaults = UserDefaults(suiteName: AppConstants.appGroupID)

    private enum Section: Int, CaseIterable {
        case language
        case pipeline
        case monitor
        case storage
        case models
        case about
    }

    init(clipStore: ClipStore) {
        self.clipStore = clipStore
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Settings"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.register(SettingSwitchCell.self, forCellReuseIdentifier: SettingSwitchCell.reuseID)
        tableView.register(SettingStepperCell.self, forCellReuseIdentifier: SettingStepperCell.reuseID)
    }

    // MARK: - DataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        return Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .language: return AppConstants.LanguagePreset.allCases.count
        case .pipeline: return 3
        case .monitor: return 2
        case .storage: return 3
        case .models: return 1
        case .about: return 2
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .language: return "Language Preset"
        case .pipeline: return "Extraction Pipeline"
        case .monitor: return "Monitor Mode"
        case .storage: return "Storage"
        case .models: return "Models"
        case .about: return "About"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .language:
            return "Language order affects which recognition model Vision loads. First recognition after switching may be slightly slower."
        case .monitor:
            return "Lower interval = more responsive but higher battery usage. Higher threshold = fewer false triggers."
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let currentPreset = sharedDefaults?.string(forKey: AppConstants.UserDefaultsKeys.languagePreset) ?? "zh_first"

        switch Section(rawValue: indexPath.section)! {

        case .language:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            let preset = AppConstants.LanguagePreset.allCases[indexPath.row]
            cell.textLabel?.text = preset.displayName
            cell.detailTextLabel?.text = preset.recognitionLanguages.joined(separator: ", ")
            cell.accessoryType = (preset.rawValue == currentPreset) ? .checkmark : .none
            return cell

        case .pipeline:
            switch indexPath.row {
            case 0:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingSwitchCell.reuseID, for: indexPath) as! SettingSwitchCell
                let useAccurate = UserDefaults.standard.bool(forKey: "useAccurateForSnap")
                cell.configure(title: "Use Accurate OCR for Snap", isOn: useAccurate != false) { newValue in
                    UserDefaults.standard.set(newValue, forKey: "useAccurateForSnap")
                }
                return cell
            case 1:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingSwitchCell.reuseID, for: indexPath) as! SettingSwitchCell
                let autoTier2 = UserDefaults.standard.bool(forKey: "autoTier2")
                cell.configure(title: "Auto Document Structure (Tier 2)", isOn: autoTier2) { newValue in
                    UserDefaults.standard.set(newValue, forKey: "autoTier2")
                }
                return cell
            case 2:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingSwitchCell.reuseID, for: indexPath) as! SettingSwitchCell
                let autoVLM = UserDefaults.standard.bool(forKey: "autoVLMRefine")
                cell.configure(title: "Auto VLM Refinement (Tier 3)", isOn: autoVLM) { newValue in
                    UserDefaults.standard.set(newValue, forKey: "autoVLMRefine")
                }
                return cell
            default:
                return tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            }

        case .monitor:
            switch indexPath.row {
            case 0:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingStepperCell.reuseID, for: indexPath) as! SettingStepperCell
                let interval = sharedDefaults?.double(forKey: AppConstants.UserDefaultsKeys.monitorInterval) ?? 2.0
                cell.configure(
                    title: "Sampling Interval",
                    value: interval,
                    range: 1...5,
                    step: 0.5,
                    suffix: "s"
                ) { [weak self] newValue in
                    self?.sharedDefaults?.set(newValue, forKey: AppConstants.UserDefaultsKeys.monitorInterval)
                    DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.modeChanged)
                }
                return cell
            case 1:
                let cell = tableView.dequeueReusableCell(withIdentifier: SettingStepperCell.reuseID, for: indexPath) as! SettingStepperCell
                let threshold = sharedDefaults?.integer(forKey: AppConstants.UserDefaultsKeys.changeThreshold)
                cell.configure(
                    title: "Change Threshold",
                    value: Double(threshold != 0 ? threshold! : 8),
                    range: 2...24,
                    step: 2,
                    suffix: " bits"
                ) { [weak self] newValue in
                    self?.sharedDefaults?.set(Int(newValue), forKey: AppConstants.UserDefaultsKeys.changeThreshold)
                    DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.modeChanged)
                }
                return cell
            default:
                return tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            }

        case .storage:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "Storage Used"
                cell.detailTextLabel?.text = storageUsedString()
                cell.accessoryType = .none
                cell.selectionStyle = .none
            case 1:
                cell.textLabel?.text = "Delete All Source Frames"
                cell.textLabel?.textColor = .systemRed
            case 2:
                let switchCell = tableView.dequeueReusableCell(withIdentifier: SettingSwitchCell.reuseID, for: indexPath) as! SettingSwitchCell
                let textOnly = UserDefaults.standard.bool(forKey: "textOnlyMode")
                switchCell.configure(title: "Text-Only Mode (no frames)", isOn: textOnly) { newValue in
                    UserDefaults.standard.set(newValue, forKey: "textOnlyMode")
                }
                return switchCell
            default: break
            }
            return cell

        case .models:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            cell.textLabel?.text = "Manage VLM Models"
            cell.accessoryType = .disclosureIndicator
            return cell

        case .about:
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            switch indexPath.row {
            case 0:
                cell.textLabel?.text = "Version"
                cell.detailTextLabel?.text = "1.0"
                cell.selectionStyle = .none
            case 1:
                cell.textLabel?.text = "Reset Onboarding"
            default: break
            }
            return cell
        }
    }

    // MARK: - Delegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        switch Section(rawValue: indexPath.section)! {
        case .language:
            let preset = AppConstants.LanguagePreset.allCases[indexPath.row]
            sharedDefaults?.set(preset.rawValue, forKey: AppConstants.UserDefaultsKeys.languagePreset)
            tableView.reloadSections(IndexSet(integer: indexPath.section), with: .automatic)

        case .storage:
            if indexPath.row == 1 {
                deleteAllFrames()
            }

        case .models:
            let modelVC = ModelManagerViewController()
            navigationController?.pushViewController(modelVC, animated: true)

        case .about:
            if indexPath.row == 1 {
                UserDefaults.standard.set(false, forKey: "hasCompletedOnboarding")
                let alert = UIAlertController(title: "Onboarding Reset", message: "Restart the app to see onboarding again.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }

        default:
            break
        }
    }

    // MARK: - Helpers

    private func storageUsedString() -> String {
        let framesDir = AppConstants.framesDirectoryURL
        guard let enumerator = FileManager.default.enumerator(at: framesDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return "0 MB"
        }
        var totalSize: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                totalSize += Int64(size)
            }
        }
        let mb = Double(totalSize) / (1024 * 1024)
        return String(format: "%.1f MB", mb)
    }

    private func deleteAllFrames() {
        let alert = UIAlertController(title: "Delete All Frames", message: "This removes all source screenshots but keeps extracted text.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { _ in
            try? FileManager.default.removeItem(at: AppConstants.framesDirectoryURL)
            try? FileManager.default.createDirectory(at: AppConstants.framesDirectoryURL, withIntermediateDirectories: true)
            self.tableView.reloadData()
        })
        present(alert, animated: true)
    }
}

// MARK: - Setting Switch Cell

final class SettingSwitchCell: UITableViewCell {
    static let reuseID = "SettingSwitchCell"
    private let toggle = UISwitch()
    private var onChange: ((Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        toggle.addTarget(self, action: #selector(switched), for: .valueChanged)
        accessoryView = toggle
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, isOn: Bool, onChange: @escaping (Bool) -> Void) {
        textLabel?.text = title
        toggle.isOn = isOn
        self.onChange = onChange
    }

    @objc private func switched() {
        onChange?(toggle.isOn)
    }
}

// MARK: - Setting Stepper Cell

final class SettingStepperCell: UITableViewCell {
    static let reuseID = "SettingStepperCell"
    private let stepper = UIStepper()
    private let valueLabel = UILabel()
    private var suffix = ""
    private var onChange: ((Double) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none

        valueLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        valueLabel.textColor = .secondaryLabel
        valueLabel.translatesAutoresizingMaskIntoConstraints = false

        stepper.translatesAutoresizingMaskIntoConstraints = false
        stepper.addTarget(self, action: #selector(stepped), for: .valueChanged)

        let stack = UIStackView(arrangedSubviews: [valueLabel, stepper])
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        accessoryView = nil

        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, value: Double, range: ClosedRange<Double>, step: Double, suffix: String, onChange: @escaping (Double) -> Void) {
        textLabel?.text = title
        stepper.minimumValue = range.lowerBound
        stepper.maximumValue = range.upperBound
        stepper.stepValue = step
        stepper.value = value
        self.suffix = suffix
        self.onChange = onChange
        updateLabel()
    }

    @objc private func stepped() {
        updateLabel()
        onChange?(stepper.value)
    }

    private func updateLabel() {
        if stepper.stepValue >= 1 {
            valueLabel.text = "\(Int(stepper.value))\(suffix)"
        } else {
            valueLabel.text = String(format: "%.1f\(suffix)", stepper.value)
        }
    }
}
