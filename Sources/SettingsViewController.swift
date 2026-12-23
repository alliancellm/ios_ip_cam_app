import UIKit

final class SettingsViewController: UITableViewController {
    var onApply: (() -> Void)?
    var onClose: (() -> Void)?

    init() { super.init(style: .insetGrouped) }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Ayarlar"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Kapat", style: .done, target: self, action: #selector(close))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            onClose?()
        }
    }

    @objc func close() { dismiss(animated: true) }

    override func numberOfSections(in tv: UITableView) -> Int { Settings.sections.count + 1 }

    override func tableView(_ tv: UITableView, numberOfRowsInSection s: Int) -> Int {
        s < Settings.sections.count ? Settings.sections[s].items.count : 3
    }

    override func tableView(_ tv: UITableView, titleForHeaderInSection s: Int) -> String? {
        s < Settings.sections.count ? Settings.sections[s].title : "Eylemler"
    }

    override func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = UITableViewCell(style: .value1, reuseIdentifier: nil)
        c.textLabel?.numberOfLines = 0
        if ip.section == Settings.sections.count {
            c.textLabel?.text = ["Uygula (kamera ve kayıtları yeniden başlat)", "Varsayılanlara dön", "Log'u göster"][ip.row]
            c.textLabel?.textColor = .systemBlue
            return c
        }
        let it = Settings.sections[ip.section].items[ip.row]
        c.textLabel?.text = it.title
        if case .bool = it.kind {
            let sw = UISwitch()
            sw.isOn = Settings.bool(it.key)
            sw.tag = ip.section * 100 + ip.row
            sw.addTarget(self, action: #selector(toggled(_:)), for: .valueChanged)
            c.accessoryView = sw
            c.selectionStyle = .none
        } else {
            c.detailTextLabel?.text = Settings.display(it)
        }
        return c
    }

    @objc func toggled(_ s: UISwitch) {
        let it = Settings.sections[s.tag / 100].items[s.tag % 100]
        Settings.set(it.key, s.isOn)
    }

    override func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        if ip.section == Settings.sections.count {
            switch ip.row {
            case 0:
                onApply?()
                info("Uygulandı", "Kamera ve kayıtlar yeniden başlatıldı.")
            case 1:
                Settings.reset()
                tv.reloadData()
            default:
                showLog()
            }
            return
        }
        let it = Settings.sections[ip.section].items[ip.row]
        switch it.kind {
        case .bool: break
        case .choice(let opts):
            let a = UIAlertController(title: it.title, message: it.note, preferredStyle: .actionSheet)
            for o in opts {
                a.addAction(UIAlertAction(title: o, style: .default) { _ in
                    Settings.set(it.key, o)
                    tv.reloadRows(at: [ip], with: .none)
                })
            }
            a.addAction(UIAlertAction(title: "İptal", style: .cancel))
            if let pop = a.popoverPresentationController, let cell = tv.cellForRow(at: ip) {
                pop.sourceView = cell
                pop.sourceRect = cell.bounds
            }
            present(a, animated: true)
        case .int, .text:
            let a = UIAlertController(title: it.title, message: it.note, preferredStyle: .alert)
            a.addTextField { f in
                f.text = Settings.display(it)
                if case .int = it.kind { f.keyboardType = .numberPad }
            }
            a.addAction(UIAlertAction(title: "Kaydet", style: .default) { _ in
                let t = a.textFields?.first?.text ?? ""
                if case .int = it.kind {
                    if let n = Int(t) { Settings.set(it.key, n) }
                } else {
                    Settings.set(it.key, t)
                }
                tv.reloadRows(at: [ip], with: .none)
            })
            a.addAction(UIAlertAction(title: "İptal", style: .cancel))
            present(a, animated: true)
        }
    }

    private func info(_ t: String, _ m: String) {
        let a = UIAlertController(title: t, message: m, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Tamam", style: .default))
        present(a, animated: true)
    }

    private func showLog() {
        let v = UIViewController(); v.title = "Log"
        let tv = UITextView(frame: v.view.bounds)
        tv.isEditable = false
        tv.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        tv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let raw = FileManager.default.contents(atPath: Log.path) ?? Data()
        let txt = String(decoding: raw.suffix(8000), as: UTF8.self)
        tv.text = "log: \(Log.path)\n\n" + txt
        v.view.addSubview(tv)
        navigationController?.pushViewController(v, animated: true)
        DispatchQueue.main.async {
            tv.scrollRangeToVisible(NSRange(location: max(0, tv.text.count - 1), length: 1))
        }
    }
}
