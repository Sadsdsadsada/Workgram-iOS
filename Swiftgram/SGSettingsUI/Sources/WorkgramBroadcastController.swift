import Foundation
import UIKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import AccountContext

public final class WorkgramBroadcastManager {
    public static let shared = WorkgramBroadcastManager()

    public struct TargetPeer: Equatable {
        public let id: EnginePeer.Id
        public let title: String
    }

    public var postText: String = ""
    public var intervalSeconds: Int = 5
    public var randomJitterSeconds: Int = 0
    public var isLooping: Bool = false
    public var targets: [TargetPeer] = []

    public private(set) var isRunning: Bool = false
    public private(set) var sentCount: Int = 0
    public private(set) var failedCount: Int = 0
    public private(set) var cycleCount: Int = 0
    public private(set) var nextDelaySeconds: Int = 0
    public private(set) var logs: [String] = []

    public var onUpdate: (() -> Void)?

    private var timer: Foundation.Timer?
    private var currentIndex: Int = 0
    private weak var activeContext: AccountContext?
    private let sendDisposable = MetaDisposable()

    private init() {}

    public func addTarget(id: EnginePeer.Id, title: String) {
        if !targets.contains(where: { $0.id == id }) {
            targets.append(TargetPeer(id: id, title: title))
            onUpdate?()
        }
    }

    public func clearTargets() {
        targets.removeAll()
        onUpdate?()
    }

    public func start(context: AccountContext) {
        if isRunning { return }
        let trimmed = postText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            appendLog("Ошибка: введите текст поста")
            onUpdate?()
            return
        }
        if targets.isEmpty {
            appendLog("Ошибка: выберите хотя бы один чат/группу/канал")
            onUpdate?()
            return
        }
        activeContext = context
        currentIndex = 0
        sentCount = 0
        failedCount = 0
        cycleCount = 1
        nextDelaySeconds = 0
        isRunning = true
        appendLog("Старт: рассылка в \(targets.count) чатов")
        onUpdate?()
        processNext()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        nextDelaySeconds = 0
        timer?.invalidate()
        timer = nil
        appendLog("Стоп: рассылка остановлена")
        onUpdate?()
    }

    private func processNext() {
        guard isRunning, let context = activeContext else { return }
        if currentIndex >= targets.count {
            if isLooping && !targets.isEmpty {
                currentIndex = 0
                cycleCount += 1
                appendLog("Цикл #\(cycleCount)")
            } else {
                isRunning = false
                nextDelaySeconds = 0
                appendLog("Готово: отправлено \(sentCount)")
                onUpdate?()
                return
            }
        }

        let target = targets[currentIndex]
        currentIndex += 1
        let text = postText.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = EnqueueMessage.message(
            text: text,
            attributes: [],
            inlineStickers: [:],
            mediaReference: nil,
            threadId: nil,
            replyToMessageId: nil,
            replyToStoryId: nil,
            localGroupingKey: nil,
            correlationId: nil,
            bubbleUpEmojiOrStickersets: []
        )
        sendDisposable.set((enqueueMessages(account: context.account, peerId: target.id, messages: [msg]) |> deliverOnMainQueue).start(next: { [weak self] _ in
            guard let self else { return }
            self.sentCount += 1
            self.appendLog("✓ \(target.title)")
            self.onUpdate?()
        }))

        if isRunning && (currentIndex < targets.count || isLooping) {
            let jitter = randomJitterSeconds > 0 ? Int.random(in: 0...randomJitterSeconds) : 0
            nextDelaySeconds = max(1, intervalSeconds) + jitter
            scheduleTick()
        } else {
            processNext()
        }
    }

    private func scheduleTick() {
        timer?.invalidate()
        timer = Foundation.Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self else {
                t.invalidate()
                return
            }
            if !self.isRunning {
                t.invalidate()
                return
            }
            if self.nextDelaySeconds > 1 {
                self.nextDelaySeconds -= 1
                self.onUpdate?()
            } else {
                t.invalidate()
                self.nextDelaySeconds = 0
                self.processNext()
            }
        }
    }

    private func appendLog(_ line: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        logs.insert("[\(df.string(from: Date()))] \(line)", at: 0)
        if logs.count > 50 {
            logs.removeLast()
        }
    }
}

public final class WorkgramBroadcastController: ViewController {
    private let context: AccountContext
    private var presentationData: PresentationData

    private let scrollView = UIScrollView()
    private let stackView = UIStackView()
    private let textView = UITextView()
    private let intervalField = UITextField()
    private let jitterField = UITextField()
    private let loopSwitch = UISwitch()
    private let targetsLabel = UILabel()
    private let statusLabel = UILabel()
    private let logsLabel = UILabel()
    private let startButton = UIButton(type: .system)

    public init(context: AccountContext) {
        self.context = context
        self.presentationData = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: self.presentationData))
        self.title = "Рассылка (Workgram)"
    }

    required public init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func loadDisplayNode() {
        self.displayNode = ViewControllerTracingNode()
        self.displayNode.backgroundColor = self.presentationData.theme.list.blocksBackgroundColor
        setupUI()
        self.displayNodeDidLoad()
    }

    override public func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let topInset = self.navigationLayout(layout: layout).navigationFrame.maxY
        self.scrollView.frame = CGRect(x: 0, y: topInset, width: layout.size.width, height: max(0, layout.size.height - topInset))
    }

    private func setupUI() {
        let mgr = WorkgramBroadcastManager.shared
        mgr.onUpdate = { [weak self] in
            self?.refreshUI()
        }

        scrollView.alwaysBounceVertical = true
        displayNode.view.addSubview(scrollView)

        stackView.axis = .vertical
        stackView.spacing = 12
        stackView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 16),
            stackView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            stackView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -24),
            stackView.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -32)
        ])

        let textColor = presentationData.theme.list.itemPrimaryTextColor
        let cardColor = presentationData.theme.list.itemBlocksBackgroundColor

        textView.text = mgr.postText
        textView.font = UIFont.systemFont(ofSize: 15)
        textView.textColor = textColor
        textView.backgroundColor = cardColor
        textView.layer.cornerRadius = 10
        textView.heightAnchor.constraint(equalToConstant: 110).isActive = true
        stackView.addArrangedSubview(makeHeader("Текст поста для рассылки"))
        stackView.addArrangedSubview(textView)

        intervalField.keyboardType = .numberPad
        intervalField.text = "\(mgr.intervalSeconds)"
        intervalField.placeholder = "Интервал (сек)"
        intervalField.borderStyle = .roundedRect
        intervalField.textColor = textColor
        intervalField.backgroundColor = cardColor
        stackView.addArrangedSubview(makeHeader("Интервал (сек)"))
        stackView.addArrangedSubview(intervalField)

        jitterField.keyboardType = .numberPad
        jitterField.text = "\(mgr.randomJitterSeconds)"
        jitterField.placeholder = "Случайный разброс (+сек)"
        jitterField.borderStyle = .roundedRect
        jitterField.textColor = textColor
        jitterField.backgroundColor = cardColor
        stackView.addArrangedSubview(makeHeader("Случайный разброс (+сек)"))
        stackView.addArrangedSubview(jitterField)

        let loopRow = UIStackView()
        loopRow.axis = .horizontal
        let loopLbl = UILabel()
        loopLbl.text = "Зациклить рассылку по кругу"
        loopLbl.textColor = textColor
        loopLbl.font = UIFont.systemFont(ofSize: 15)
        loopSwitch.isOn = mgr.isLooping
        loopSwitch.addTarget(self, action: #selector(loopChanged), for: .valueChanged)
        loopRow.addArrangedSubview(loopLbl)
        loopRow.addArrangedSubview(loopSwitch)
        stackView.addArrangedSubview(loopRow)

        let addChatBtn = makeButton(title: "+ Добавить чат / группу / канал", color: UIColor.systemBlue, action: #selector(pickChatTapped))
        let clearChatBtn = makeButton(title: "Очистить список чатов", color: UIColor.systemGray, action: #selector(clearChatsTapped))
        stackView.addArrangedSubview(addChatBtn)
        stackView.addArrangedSubview(clearChatBtn)

        targetsLabel.numberOfLines = 0
        targetsLabel.font = UIFont.systemFont(ofSize: 13)
        targetsLabel.textColor = textColor
        stackView.addArrangedSubview(targetsLabel)

        startButton.layer.cornerRadius = 10
        startButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        startButton.setTitleColor(.white, for: .normal)
        startButton.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16)
        startButton.addTarget(self, action: #selector(startStopTapped), for: .touchUpInside)
        stackView.addArrangedSubview(startButton)

        statusLabel.numberOfLines = 0
        statusLabel.font = UIFont.systemFont(ofSize: 13)
        statusLabel.textColor = textColor
        stackView.addArrangedSubview(statusLabel)

        logsLabel.numberOfLines = 0
        logsLabel.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        logsLabel.textColor = textColor
        stackView.addArrangedSubview(logsLabel)

        refreshUI()
    }

    private func makeHeader(_ title: String) -> UILabel {
        let lbl = UILabel()
        lbl.text = title
        lbl.font = UIFont.boldSystemFont(ofSize: 13)
        lbl.textColor = presentationData.theme.list.sectionHeaderTextColor
        return lbl
    }

    private func makeButton(title: String, color: UIColor, action: Selector) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(.white, for: .normal)
        btn.backgroundColor = color
        btn.layer.cornerRadius = 10
        btn.heightAnchor.constraint(equalToConstant: 40).isActive = true
        btn.addTarget(self, action: action, for: .touchUpInside)
        return btn
    }

    @objc private func loopChanged() {
        WorkgramBroadcastManager.shared.isLooping = loopSwitch.isOn
    }

    @objc private func clearChatsTapped() {
        WorkgramBroadcastManager.shared.clearTargets()
    }

    @objc private func pickChatTapped() {
        let controller = context.sharedContext.makePeerSelectionController(PeerSelectionControllerParams(
            context: context,
            filter: [.onlyWriteable, .excludeDisabled],
            hasChatListSelector: true,
            title: "Выберите чат / группу / канал"
        ))
        controller.peerSelected = { [weak controller] peer, _ in
            let title = peer.compactDisplayTitle
            WorkgramBroadcastManager.shared.addTarget(id: peer.id, title: title)
            controller?.dismiss()
        }
        (self.navigationController as? NavigationController)?.pushViewController(controller)
    }

    @objc private func startStopTapped() {
        let mgr = WorkgramBroadcastManager.shared
        mgr.postText = textView.text ?? ""
        mgr.intervalSeconds = max(1, Int(intervalField.text ?? "") ?? 5)
        mgr.randomJitterSeconds = max(0, Int(jitterField.text ?? "") ?? 0)
        mgr.isLooping = loopSwitch.isOn
        if mgr.isRunning {
            mgr.stop()
        } else {
            mgr.start(context: context)
        }
    }

    private func refreshUI() {
        let mgr = WorkgramBroadcastManager.shared
        if mgr.targets.isEmpty {
            targetsLabel.text = "Выбрано чатов: 0"
        } else {
            let names = mgr.targets.map { $0.title }.joined(separator: ", ")
            targetsLabel.text = "Выбрано (\(mgr.targets.count)): \(names)"
        }
        startButton.setTitle(mgr.isRunning ? "Остановить рассылку" : "Запустить рассылку", for: .normal)
        startButton.backgroundColor = mgr.isRunning ? UIColor.systemRed : UIColor.systemGreen
        if mgr.isRunning {
            statusLabel.text = "Идёт рассылка • Отправлено: \(mgr.sentCount) • Цикл #\(mgr.cycleCount) • След. через \(mgr.nextDelaySeconds) сек"
        } else {
            statusLabel.text = "Остановлено • Отправлено: \(mgr.sentCount)"
        }
        logsLabel.text = mgr.logs.isEmpty ? "Логов пока нет" : mgr.logs.prefix(15).joined(separator: "\n")
    }
}
