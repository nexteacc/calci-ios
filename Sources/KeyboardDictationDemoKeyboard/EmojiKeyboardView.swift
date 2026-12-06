import UIKit

final class EmojiKeyboardView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private struct Group {
        let title: String
        let icon: String
        let emoji: [String]

        init(_ title: String, _ icon: String, _ characters: String) {
            self.title = title
            self.icon = icon
            emoji = characters.split(separator: " ").map(String.init)
        }
    }

    private static let groups = [
        Group("笑脸", "face.smiling", "😀 😃 😄 😁 😆 😅 😂 🤣 🥲 ☺️ 😊 🙂 🙃 😉 😌 😍 🥰 😘 😗 😙 😚 😋 😛 😝 😜 🤪 🤩 🥳 😎 🤓 🧐 😏 😒 😞 😔 😟 😕 🙁 ☹️ 😣 😖 😫 😩 🥺 😢 😭 😤 😠 😡 🤬 😳 🫣 😶 😬 🙄 😯 😮 😲 😱 😴 🤤 🤔 🤫 🤭 🫢 🫠 😮‍💨 🤐 😷 🤒 🤕 🤢 🤮 🤧 🥵 🥶 😵 🤯 🤠 😇 🤑 👻 💀 🤖 💩"),
        Group("手势与人物", "hand.raised", "👋 🤚 🖐️ ✋ 🖖 👌 🤌 🤏 ✌️ 🤞 🫰 🤟 🤘 🤙 👈 👉 👆 👇 ☝️ 👍 👎 ✊ 👊 🤛 🤜 👏 🙌 🫶 👐 🤲 🤝 🙏 ✍️ 💅 🤳 💪 🫵 👀 👁️ 👂 🧠 🗣️ 🫂 👶 🧒 👦 👧 🧑 👨 👩 🧓 👴 👵 🙋 🙆 🙅 🤷 🤦 🙇 🧑‍💻 🧑‍🎨 🧑‍🍳 💃 🕺 🧘 🏃 🚶"),
        Group("动物与自然", "leaf", "🐶 🐱 🐭 🐹 🐰 🦊 🐻 🐼 🐨 🐯 🦁 🐮 🐷 🐸 🐵 🐔 🐧 🐦 🐤 🦆 🦉 🦅 🦋 🐝 🐛 🐢 🦎 🐍 🐙 🦑 🐠 🐟 🐬 🐳 🦈 🦭 🐊 🐘 🦒 🦓 🐎 🐕 🐈 🦜 🦢 🐾 🌱 🌿 🍀 🍃 🍂 🍁 🌵 🌳 🌲 🌴 🌷 🌻 🌹 🌺 🌸 🌼 🪴 🌍 🌙 ⭐️ 🌟 ✨ ☀️ ⛅️ ☁️ 🌈 🌧️ ⛈️ ❄️ 🔥 💧 🌊"),
        Group("食物与饮料", "fork.knife", "🍏 🍎 🍐 🍊 🍋 🍌 🍉 🍇 🍓 🫐 🍒 🍑 🥭 🍍 🥝 🥑 🍅 🥕 🌽 🥦 🧄 🧅 🍞 🥐 🥖 🧀 🥚 🍳 🥗 🍔 🍟 🍕 🌭 🥪 🌮 🌯 🥘 🍝 🍜 🍲 🍛 🍣 🍱 🍙 🍚 🥟 🍤 🍗 🥩 🍿 🍩 🍪 🍰 🎂 🧁 🍫 🍬 🍭 🍦 🍨 🥨 🥛 ☕️ 🍵 🧋 🥤 🧃 🍺 🍻 🍷 🥂 🍹 🧊"),
        Group("活动", "soccerball", "⚽️ 🏀 🏈 ⚾️ 🎾 🏐 🏉 🥏 🎱 🏓 🏸 🥊 🥋 ⛳️ 🥅 🏹 🎣 🤿 🏄 🏊 🚴 🧗 🏋️ 🤸 🏆 🥇 🥈 🥉 🏅 🎖️ 🎯 🎮 🕹️ 🎲 🧩 ♟️ 🎳 🎨 🎭 🎬 🎤 🎧 🎼 🎹 🎸 🥁 🎻 🎺 🎷 🎉 🎊 🎈 🎁"),
        Group("旅行与地点", "location", "🚗 🚕 🚙 🚌 🚎 🏎️ 🚓 🚑 🚒 🚚 🚜 🛵 🚲 🛴 🚄 🚅 🚇 🚉 ✈️ 🛫 🛬 🚁 🚀 🛸 ⛵️ 🚤 🛳️ 🚢 ⚓️ 🧭 🗺️ ⛽️ 🚦 🏠 🏡 🏢 🏨 🏥 🏫 🏬 🏯 🏰 🗼 🗽 🏝️ ⛰️ 🏔️ 🏕️ ⛺️ 🏖️ 🏜️ 🌋 🌇 🌃 🌉 🎡 🎢"),
        Group("物品", "lightbulb", "⌚️ 📱 💻 ⌨️ 🖥️ 🖱️ 🖨️ 📷 📸 🎥 📺 📻 ☎️ 🔋 🔌 💡 🔦 🕯️ 🧯 💸 💵 💰 💳 🪙 💎 ⚖️ 🧰 🛠️ 🔧 🔨 🧲 🔑 🔒 🔓 🪄 🧪 🔬 🔭 💊 🩹 🩺 🚪 🪑 🛋️ 🛏️ 🪞 🛒 🛍️ 🎒 💼 🧳 ☂️ 🕶️ 👓 👕 👟 📚 📖 ✏️ 📝 📌 📎 📍 📏 📅 📆 📦 ✉️ 📮 ⏰ ⏳ ⌛️"),
        Group("符号与旗帜", "heart", "❤️ 🩷 🧡 💛 💚 🩵 💙 💜 🤎 🖤 🩶 🤍 💔 ❤️‍🔥 💕 💞 💓 💗 💖 💘 💝 💟 ☮️ ✝️ ☯️ ♻️ ✅ ☑️ ✔️ ❌ ❎ ⚠️ ⛔️ 🚫 ❗️ ❓ ‼️ ⁉️ ➕ ➖ ✖️ ➗ ♾️ 🔴 🟠 🟡 🟢 🔵 🟣 ⚫️ ⚪️ 🔷 🔶 🔺 ◀️ ▶️ ⬅️ ➡️ ⬆️ ⬇️ 🔄 🆗 🆕 💯 🏁 🏳️ 🏴 🏳️‍🌈 🇨🇳 🇺🇸 🇬🇧 🇯🇵 🇰🇷 🇻🇳 🇸🇬 🇫🇷 🇩🇪 🇨🇦 🇦🇺 🇪🇺"),
    ]

    private final class EmojiCell: UICollectionViewCell {
        private let label = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            label.font = .systemFont(ofSize: 25)
            label.textAlignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(label)
            contentView.layer.cornerRadius = 7
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                label.topAnchor.constraint(equalTo: contentView.topAnchor),
                label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            ])
            isAccessibilityElement = true
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { return nil }

        override var isHighlighted: Bool {
            didSet { contentView.backgroundColor = isHighlighted ? KeyboardColors.pressedKey : .clear }
        }

        func setEmoji(_ value: String) {
            label.text = value
            accessibilityLabel = value
        }
    }

    let deleteButton = EnglishKeyButton(type: .custom)
    var onEmoji: ((String) -> Void)?

    private let grid: UICollectionView
    private var categoryButtons: [EnglishKeyButton] = []
    private var selectedGroup = 0
    private var gridWidth: CGFloat = 0

    override init(frame: CGRect) {
        let flow = UICollectionViewFlowLayout()
        flow.minimumInteritemSpacing = 0
        flow.minimumLineSpacing = 1
        grid = UICollectionView(frame: .zero, collectionViewLayout: flow)
        super.init(frame: frame)
        backgroundColor = .clear
        grid.backgroundColor = .clear
        grid.register(EmojiCell.self, forCellWithReuseIdentifier: "Emoji")
        grid.dataSource = self
        grid.delegate = self
        grid.showsVerticalScrollIndicator = false
        grid.contentInsetAdjustmentBehavior = .never
        grid.translatesAutoresizingMaskIntoConstraints = false
        addSubview(grid)

        for (index, group) in Self.groups.enumerated() {
            let button = EnglishKeyButton(type: .custom)
            button.setImage(UIImage(systemName: group.icon), for: .normal)
            button.setPreferredSymbolConfiguration(.init(pointSize: 14, weight: .medium), forImageIn: .normal)
            button.tintColor = KeyboardColors.text
            button.layer.cornerRadius = 7
            button.accessibilityLabel = group.title
            button.addAction(UIAction { [weak self] _ in self?.selectGroup(index) }, for: .touchUpInside)
            categoryButtons.append(button)
        }
        let categories = UIStackView(arrangedSubviews: categoryButtons)
        categories.spacing = 2
        categories.distribution = .fillEqually
        let toolbar = UIStackView(arrangedSubviews: [categories, deleteButton])
        toolbar.spacing = 5
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toolbar)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            grid.topAnchor.constraint(equalTo: topAnchor),
            grid.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -4),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: bottomAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 34),
            deleteButton.widthAnchor.constraint(equalToConstant: 44),
        ])
        selectGroup(0)
    }

    required init?(coder: NSCoder) { return nil }

    func refreshAppearance(for traits: UITraitCollection) {
        for button in categoryButtons + [deleteButton] {
            button.refreshFace(for: traits)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if gridWidth != grid.bounds.width {
            gridWidth = grid.bounds.width
            grid.collectionViewLayout.invalidateLayout()
        }
    }

    private func selectGroup(_ index: Int) {
        selectedGroup = index
        for (category, button) in categoryButtons.enumerated() {
            let selected = category == index
            button.setFace(selected ? KeyboardColors.action : .clear,
                           pressed: KeyboardColors.pressedAction)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
        grid.reloadData()
        grid.setContentOffset(.zero, animated: false)
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        Self.groups[selectedGroup].emoji.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "Emoji", for: indexPath)
        (cell as? EmojiCell)?.setEmoji(Self.groups[selectedGroup].emoji[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        onEmoji?(Self.groups[selectedGroup].emoji[indexPath.item])
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = collectionView.bounds.width
        let columns = max(1, Int(width / 40))
        return CGSize(width: max(1, floor(width / CGFloat(columns))), height: 37)
    }
}
