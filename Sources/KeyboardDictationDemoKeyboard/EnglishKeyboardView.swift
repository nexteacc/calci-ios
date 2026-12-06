import UIKit

enum KeyboardColors {
    static let key = UIColor { traits in
        let color: UIColor = traits.userInterfaceStyle == .dark ? .systemGray2 : .systemBackground
        return color.resolvedColor(with: traits)
    }
    static let pressedKey = UIColor.systemGray4
    static let action = UIColor.secondarySystemBackground
    static let pressedAction = UIColor.systemGray4
    static let text = UIColor.label
    static let submit = adaptive(0x2458C7, 0x315ECC)
    static let pressedSubmit = adaptive(0x1C469F, 0x254AA5)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> UIColor {
        UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
}

final class EnglishKeyButton: UIButton {
    private var face = UIColor.clear
    private var pressedFace = UIColor.clear

    override var isHighlighted: Bool {
        didSet { refreshFace(for: traitCollection) }
    }

    override func setImage(_ image: UIImage?, for state: UIControl.State) {
        super.setImage(image?.withRenderingMode(.alwaysTemplate), for: state)
    }

    func setFace(_ resting: UIColor, pressed: UIColor) {
        face = resting
        pressedFace = pressed
        refreshFace(for: traitCollection)
    }

    func refreshFace(for traits: UITraitCollection) {
        backgroundColor = (isHighlighted ? pressedFace : face).resolvedColor(with: traits)
    }
}

final class EnglishKeyboardView: UIView {
    private enum Layout {
        static let sideInset: CGFloat = 8
        static let columnGap: CGFloat = 5
        static let rowGap: CGFloat = 7
        static let controlWidth: CGFloat = 44
        static let previewHeight: CGFloat = 39
        static let previewGap: CGFloat = 3
    }

    private enum Page {
        case letters, numbers, symbols

        var rows: [String] {
            switch self {
            case .letters: return ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
            case .numbers: return ["1234567890", "@#$%&-/()", ".,?!'\"+"]
            case .symbols: return ["~`|•√π÷×¶:", "[]{}<>^_=", "\\;*€£¥°"]
            }
        }
    }

    private enum Shift {
        case off, once, locked
    }

    let globeButton = EnglishKeyButton(type: .custom)
    let deleteButton = EnglishKeyButton(type: .custom)
    let returnButton = EnglishKeyButton(type: .custom)
    let panelButton = EnglishKeyButton(type: .custom)
    let emojiPicker = EmojiKeyboardView(frame: .zero)
    var insertText: ((String) -> Void)?
    var onKeyDown: (() -> Void)?
    var onCursorStart: (() -> Bool)?
    var onCursorStep: ((Int) -> Void)?
    var onCursorEnd: (() -> Void)?

    private let modifierButton = EnglishKeyButton(type: .custom)
    private let numberButton = EnglishKeyButton(type: .custom)
    private let spaceButton = EnglishKeyButton(type: .custom)
    private let emojiButton = EnglishKeyButton(type: .custom)
    private let keyPreview = UILabel()
    private weak var previewedKey: UIButton?
    private var letterRows: [[EnglishKeyButton]] = []
    private var typingRows: [UIView] = []
    private var page = Page.letters
    private var shift = Shift.off
    private var lastShiftTap: TimeInterval?
    private var didHoldSpace = false
    private var cursorDrag: (lastX: CGFloat, remainder: CGFloat)?
    private(set) var showsEmoji = false

    private var characterKeys: [EnglishKeyButton] { letterRows.flatMap { $0 } }
    private var actionKeys: [EnglishKeyButton] { [modifierButton, deleteButton, panelButton, numberButton, emojiButton, returnButton] }

    var currentDeleteButton: UIButton { showsEmoji ? emojiPicker.deleteButton : deleteButton }

    override init(frame: CGRect) {
        super.init(frame: frame)
        semanticContentAttribute = .forceLeftToRight
        backgroundColor = .clear
        let rows = UIStackView()
        rows.axis = .vertical
        rows.distribution = .fillEqually
        rows.spacing = Layout.rowGap
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Layout.sideInset),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Layout.sideInset),
        ])

        for (index, characters) in Page.letters.rows.enumerated() {
            let keys = characters.indices.map { _ in EnglishKeyButton(type: .custom) }
            let row = UIStackView(arrangedSubviews: keys)
            row.spacing = Layout.columnGap
            row.distribution = .fillEqually
            letterRows.append(keys)
            for (column, key) in keys.enumerated() {
                style(key)
                key.titleLabel?.font = .systemFont(ofSize: 21, weight: .regular)
                key.addAction(UIAction { [weak self, weak key] _ in
                    guard let self, let key else { return }
                    self.onKeyDown?()
                    self.showPreview(for: key)
                }, for: .touchDown)
                key.addAction(UIAction { [weak self, weak key] _ in
                    guard let key else { return }
                    self?.showPreview(for: key)
                }, for: .touchDragEnter)
                key.addAction(UIAction { [weak self, weak key] _ in
                    guard let self, self.previewedKey === key else { return }
                    self.hidePreview()
                }, for: [.touchDragExit, .touchUpInside, .touchUpOutside, .touchCancel])
                key.addAction(UIAction { [weak self] _ in self?.typeKey(row: index, column: column) }, for: .touchUpInside)
            }
            switch index {
            case 0:
                rows.addArrangedSubview(row)
                typingRows.append(row)
            case 1:
                let insetRow = UIView()
                rows.addArrangedSubview(insetRow)
                typingRows.append(insetRow)
                insetRow.addSubview(row)
                row.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    row.topAnchor.constraint(equalTo: insetRow.topAnchor),
                    row.bottomAnchor.constraint(equalTo: insetRow.bottomAnchor),
                    row.centerXAnchor.constraint(equalTo: insetRow.centerXAnchor),
                    row.widthAnchor.constraint(equalTo: insetRow.widthAnchor, multiplier: 0.9,
                                               constant: -Layout.columnGap / 10),
                ])
            default:
                let actionRow = UIStackView(arrangedSubviews: [modifierButton, row, deleteButton])
                actionRow.spacing = 10
                rows.addArrangedSubview(actionRow)
                typingRows.append(actionRow)
                NSLayoutConstraint.activate([
                    modifierButton.widthAnchor.constraint(equalTo: deleteButton.widthAnchor),
                    keys[0].widthAnchor.constraint(equalTo: letterRows[0][0].widthAnchor),
                ])
            }
        }

        spaceButton.setTitle("空格", for: .normal)
        spaceButton.accessibilityLabel = "空格"
        spaceButton.accessibilityHint = "长按后左右拖动光标"
        spaceButton.addAction(UIAction { [weak self] _ in self?.didHoldSpace = false }, for: .touchDown)
        spaceButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.didHoldSpace, self.cursorDrag == nil else { return }
            self.onKeyDown?()
            self.insertText?(" ")
        }, for: .touchUpInside)
        let spaceHold = UILongPressGestureRecognizer(target: self, action: #selector(holdSpace(_:)))
        spaceHold.minimumPressDuration = 0.35
        spaceHold.allowableMovement = 12
        spaceButton.addGestureRecognizer(spaceHold)
        style(spaceButton)
        spaceButton.titleLabel?.font = .systemFont(ofSize: 15)
        style(globeButton, isAction: true)
        for key in actionKeys {
            style(key, isAction: true)
            key.addAction(UIAction { [weak self] _ in self?.onKeyDown?() }, for: .touchDown)
        }
        panelButton.setImage(UIImage(systemName: "scribble"), for: .normal)
        panelButton.accessibilityLabel = "切回手写与语音"
        emojiButton.setImage(UIImage(systemName: "face.smiling"), for: .normal)
        emojiButton.accessibilityLabel = "表情"
        emojiButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setEmojiVisible(!self.showsEmoji)
        }, for: .touchUpInside)
        modifierButton.addAction(UIAction { [weak self] _ in self?.tapModifier() }, for: .touchUpInside)
        numberButton.addAction(UIAction { [weak self] _ in self?.toggleNumberPage() }, for: .touchUpInside)
        let controls = UIStackView(arrangedSubviews: [panelButton, globeButton, numberButton, emojiButton, spaceButton, returnButton])
        controls.spacing = Layout.columnGap
        rows.addArrangedSubview(controls)
        let globeWidth = globeButton.widthAnchor.constraint(equalToConstant: Layout.controlWidth)
        globeWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            panelButton.widthAnchor.constraint(equalToConstant: Layout.controlWidth),
            globeWidth,
            numberButton.widthAnchor.constraint(equalToConstant: Layout.controlWidth),
            emojiButton.widthAnchor.constraint(equalToConstant: Layout.controlWidth),
            returnButton.widthAnchor.constraint(equalTo: controls.widthAnchor, multiplier: 0.22),
        ])
        emojiPicker.translatesAutoresizingMaskIntoConstraints = false
        emojiPicker.isHidden = true
        emojiPicker.onEmoji = { [weak self] emoji in
            guard let self, self.showsEmoji, self.cursorDrag == nil else { return }
            self.onKeyDown?()
            self.insertText?(emoji)
        }
        style(emojiPicker.deleteButton, isAction: true)
        emojiPicker.deleteButton.addAction(UIAction { [weak self] _ in self?.onKeyDown?() }, for: .touchDown)
        addSubview(emojiPicker)
        NSLayoutConstraint.activate([
            emojiPicker.topAnchor.constraint(equalTo: rows.topAnchor),
            emojiPicker.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -Layout.rowGap),
            emojiPicker.leadingAnchor.constraint(equalTo: rows.leadingAnchor),
            emojiPicker.trailingAnchor.constraint(equalTo: rows.trailingAnchor),
        ])
        keyPreview.isHidden = true
        keyPreview.isUserInteractionEnabled = false
        keyPreview.accessibilityElementsHidden = true
        keyPreview.layer.backgroundColor = KeyboardColors.key.resolvedColor(with: traitCollection).cgColor
        keyPreview.textColor = KeyboardColors.text
        keyPreview.font = .systemFont(ofSize: 27, weight: .medium)
        keyPreview.textAlignment = .center
        keyPreview.layer.cornerRadius = 9
        keyPreview.layer.shadowColor = UIColor.black.cgColor
        keyPreview.layer.shadowOpacity = 0.18
        keyPreview.layer.shadowRadius = 5
        keyPreview.layer.shadowOffset = CGSize(width: 0, height: 2)
        addSubview(keyPreview)
        refreshKeys()
    }

    required init?(coder: NSCoder) { return nil }

    func reset() {
        page = .letters
        shift = .off
        lastShiftTap = nil
        setEmojiVisible(false)
    }

    func refreshAppearance(for traits: UITraitCollection) {
        keyPreview.layer.backgroundColor = KeyboardColors.key.resolvedColor(with: traits).cgColor
        for key in characterKeys + actionKeys + [spaceButton, globeButton] {
            key.refreshFace(for: traits)
        }
        emojiPicker.refreshAppearance(for: traits)
    }

    func endInteraction() {
        hidePreview()
        finishCursorDrag()
    }

    private func showPreview(for key: UIButton) {
        guard !showsEmoji, cursorDrag == nil, let character = key.title(for: .normal) else { return }
        hidePreview()
        let keyFrame = key.convert(key.bounds, to: self)
        previewedKey = key
        let y = keyFrame.minY - Layout.previewHeight - Layout.previewGap
        guard y >= 1 else {
            key.titleLabel?.transform = CGAffineTransform(scaleX: 1.28, y: 1.28)
            return
        }
        let width = min(bounds.width, max(41, keyFrame.width + 9))
        let x = min(max(0, keyFrame.midX - width / 2), bounds.width - width)
        keyPreview.frame = CGRect(x: x, y: y, width: width, height: Layout.previewHeight)
        keyPreview.layer.shadowPath = UIBezierPath(roundedRect: keyPreview.bounds, cornerRadius: 9).cgPath
        keyPreview.text = character
        keyPreview.isHidden = false
    }

    private func hidePreview() {
        previewedKey?.titleLabel?.transform = .identity
        previewedKey = nil
        keyPreview.isHidden = true
    }

    @objc private func holdSpace(_ gesture: UILongPressGestureRecognizer) {
        let x = gesture.location(in: self).x
        switch gesture.state {
        case .began:
            didHoldSpace = true
            guard onCursorStart?() == true else { return }
            hidePreview()
            cursorDrag = (lastX: x, remainder: 0)
            setCursorMode(true)
        case .changed:
            moveCursor(to: x)
        case .ended:
            moveCursor(to: x)
            finishCursorDrag()
        case .cancelled, .failed:
            finishCursorDrag()
        default:
            break
        }
    }

    private func moveCursor(to x: CGFloat) {
        guard let drag = cursorDrag else { return }
        let distance = drag.remainder + x - drag.lastX
        let pointsPerStep: CGFloat = 10
        let steps = Int(distance / pointsPerStep)
        cursorDrag = (lastX: x, remainder: distance - CGFloat(steps) * pointsPerStep)
        if steps != 0 { onCursorStep?(steps) }
    }

    private func finishCursorDrag() {
        guard cursorDrag != nil else { return }
        cursorDrag = nil
        setCursorMode(false)
        onCursorEnd?()
    }

    private func setCursorMode(_ active: Bool) {
        for key in characterKeys {
            key.setTitleColor(active ? .clear : KeyboardColors.text, for: .normal)
            key.setTitleColor(active ? .clear : KeyboardColors.text, for: .highlighted)
        }
        for key in characterKeys + actionKeys + [globeButton] {
            key.isUserInteractionEnabled = !active
        }
        spaceButton.setTitle(active ? nil : "空格", for: .normal)
        spaceButton.accessibilityValue = active ? "光标模式" : nil
        updateEmojiVisibility()
    }

    private func style(_ button: EnglishKeyButton, isAction: Bool = false) {
        button.layer.cornerRadius = 8
        button.setFace(isAction ? KeyboardColors.action : KeyboardColors.key,
                       pressed: isAction ? KeyboardColors.pressedAction : KeyboardColors.pressedKey)
        button.tintColor = KeyboardColors.text
        button.setTitleColor(KeyboardColors.text, for: .normal)
        button.setTitleColor(KeyboardColors.text, for: .highlighted)
        button.setPreferredSymbolConfiguration(.init(pointSize: 18, weight: .medium), forImageIn: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.titleLabel?.minimumScaleFactor = 0.65
    }

    private func setEmojiVisible(_ visible: Bool) {
        showsEmoji = visible
        hidePreview()
        updateEmojiVisibility()
        refreshKeys()
    }

    private func updateEmojiVisibility() {
        let visible = showsEmoji && cursorDrag == nil
        emojiPicker.isHidden = !visible
        for row in typingRows {
            row.alpha = visible ? 0 : 1
            row.accessibilityElementsHidden = visible
        }
    }

    private func toggleNumberPage() {
        page = !showsEmoji && page == .letters ? .numbers : .letters
        shift = .off
        lastShiftTap = nil
        setEmojiVisible(false)
    }

    private func tapModifier() {
        switch page {
        case .letters:
            let now = ProcessInfo.processInfo.systemUptime
            if shift == .once, let lastShiftTap, now - lastShiftTap <= 0.35 {
                shift = .locked
            } else {
                shift = shift == .off ? .once : .off
            }
            lastShiftTap = now
        case .numbers:
            page = .symbols
        case .symbols:
            page = .numbers
        }
        refreshKeys()
    }

    private func typeKey(row: Int, column: Int) {
        guard !showsEmoji, cursorDrag == nil, let character = letterRows[row][column].title(for: .normal) else { return }
        insertText?(character)
        if shift == .once {
            shift = .off
            lastShiftTap = nil
            refreshKeys()
        }
    }

    private func refreshKeys() {
        for (keys, characters) in zip(letterRows, page.rows) {
            let displayed = shift == .off ? characters : characters.uppercased()
            for (key, character) in zip(keys, displayed) {
                key.setTitle(String(character), for: .normal)
            }
        }
        let isLetters = page == .letters
        let numberTitle = isLetters && !showsEmoji ? "123" : "ABC"
        if numberButton.currentTitle != numberTitle {
            UIView.performWithoutAnimation {
                numberButton.setTitle(numberTitle, for: .normal)
                numberButton.layoutIfNeeded()
            }
        }
        numberButton.accessibilityLabel = isLetters && !showsEmoji ? "数字与符号" : "英文字母"
        emojiButton.accessibilityLabel = showsEmoji ? "返回英文键盘" : "表情"
        emojiButton.setFace(showsEmoji ? KeyboardColors.pressedAction : KeyboardColors.action,
                            pressed: KeyboardColors.pressedAction)
        let shiftIcon = shift == .locked ? "capslock.fill" : shift == .once ? "shift.fill" : "shift"
        modifierButton.setImage(isLetters ? UIImage(systemName: shiftIcon) : nil, for: .normal)
        modifierButton.setTitle(isLetters ? nil : page == .numbers ? "#+=" : "123", for: .normal)
        modifierButton.accessibilityLabel = isLetters ? "大写切换" : page == .numbers ? "更多符号" : "数字"
        modifierButton.accessibilityValue = shift == .off ? nil : shift == .locked ? "大写锁定" : "单次大写"
    }
}
