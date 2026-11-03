import AppKit

/// Three-step checklist shown until a phone is ready. It follows what is actually
/// happening (cable in → debugging on → allowed), so the user never clicks anything here.
final class SetupGuideView: NSStackView {
    enum State: Equatable {
        case plugIn
        case enableDebugging(USBPhones.Phone)
        case allow(name: String)
        case unlock(name: String)
    }

    private let title = NSTextField(labelWithString: "Connect your phone")
    private let subtitle = NSTextField(wrappingLabelWithString: "Mirroring starts by itself when these are done.")
    private let steps = NSStackView()
    private var state: State?

    private static let green = NSColor(red: 0.13, green: 0.71, blue: 0.45, alpha: 1)

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 14
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.spacing = 12
        let header = NSStackView(views: [title, subtitle])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 3
        addArrangedSubview(header)
        addArrangedSubview(steps)
        for v in [subtitle, steps] {
            v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        update(.plugIn)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ new: State) {
        guard new != state else { return }
        state = new
        steps.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let current: Int
        var plugTitle = "Plug your phone into this Mac"
        var plugDetail = ["Use a USB cable that can transfer data. Some charging-only cables can't."]
        var debugDetail: [String] = []
        var allowTitle = "Tap “Allow” on your phone"
        var allowDetail: [String] = []

        switch new {
        case .plugIn:
            current = 0
        case .enableDebugging(let phone):
            current = 1
            plugTitle = "\(phone.name) is plugged in"
            plugDetail = []
            debugDetail = phone.brand.steps.enumerated().map { "\($0 + 1). \($1)" }
                + ["Only needed once. Leave the cable plugged in."]
        case .allow(let name):
            current = 2
            plugTitle = "\(name) is plugged in"
            plugDetail = []
            allowDetail = ["Tick “Always allow from this computer” so you only do this once.",
                           "No pop-up? Unlock the phone, or unplug the cable and plug it back in."]
        case .unlock(let name):
            current = 2
            plugTitle = "\(name) is plugged in"
            plugDetail = []
            allowTitle = "Unlock your phone"
            allowDetail = ["Then tap “Allow” if your phone asks."]
        }

        steps.addArrangedSubview(row(1, plugTitle, current == 0 ? plugDetail : [], status: status(0, current)))
        steps.addArrangedSubview(row(2, "Turn on USB debugging", current == 1 ? debugDetail : [], status: status(1, current)))
        steps.addArrangedSubview(row(3, allowTitle, current == 2 ? allowDetail : [], status: status(2, current)))
    }

    private enum Status { case done, current, upcoming }

    private func status(_ i: Int, _ current: Int) -> Status {
        i < current ? .done : (i == current ? .current : .upcoming)
    }

    private func row(_ n: Int, _ text: String, _ detail: [String], status: Status) -> NSView {
        let badge: NSView
        switch status {
        case .done:
            let img = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: "Done")!)
            img.contentTintColor = Self.green
            img.symbolConfiguration = .init(pointSize: 18, weight: .regular)
            badge = img
        case .current, .upcoming:
            let label = NSTextField(labelWithString: "\(n)")
            label.font = .systemFont(ofSize: 12, weight: .bold)
            label.alignment = .center
            label.textColor = status == .current ? .white : .secondaryLabelColor
            label.wantsLayer = true
            label.drawsBackground = true
            label.backgroundColor = status == .current ? Self.green : NSColor.quaternaryLabelColor
            label.layer?.cornerRadius = 10
            badge = label
        }
        badge.widthAnchor.constraint(equalToConstant: 20).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let titleLabel = NSTextField(wrappingLabelWithString: text)
        titleLabel.font = .systemFont(ofSize: 13, weight: status == .current ? .semibold : .regular)
        titleLabel.textColor = status == .upcoming ? .secondaryLabelColor : .labelColor

        let column = NSStackView(views: [titleLabel])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        for line in detail {
            let l = NSTextField(wrappingLabelWithString: line)
            l.font = .systemFont(ofSize: 12)
            l.textColor = .secondaryLabelColor
            column.addArrangedSubview(l)
        }
        if status == .current {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            let waiting = NSTextField(labelWithString: "Waiting…")
            waiting.font = .systemFont(ofSize: 11)
            waiting.textColor = .tertiaryLabelColor
            let w = NSStackView(views: [spinner, waiting])
            w.spacing = 5
            column.addArrangedSubview(w)
        }

        let row = NSStackView(views: [badge, column])
        row.alignment = .top
        row.spacing = 10
        return row
    }
}
