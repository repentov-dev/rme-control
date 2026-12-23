import AppKit
import SwiftUI

/// Показывает поповеры, привязанные к иконке в строке меню:
/// главный поповер (по клику) и короткие HUD — громкость, статус (Dim/Mono/Mute,
/// подключение устройства), предупреждение о клиппинге. Отвечает за задержку
/// показа, автоскрытие по таймеру и за то, чтобы HUD не перекрывали главный поповер.
@MainActor
final class HudPresenter {
    private let viewModel: MixerViewModel
    private let volumeBar: VolumeBarController
    private weak var statusItem: NSStatusItem?
    private var mainPopover: NSPopover?
    private var volumePopover: NSPopover?
    private var volumePopoverTarget: UUID?
    private var statusHUDPopover: NSPopover?
    private var statusHUDPopoverKind: HUDStatusKind?
    private var dimMonoPopover: NSPopover?
    private var dimMonoDismissTimer: Timer?
    private var outputPickerPopover: NSPopover?
    private var outputPickerDismissTimer: Timer?
    private var clipPopover: NSPopover?
    private var clipDismissTimer: Timer?
    private var clipVisible = false
    private var dismissTimer: Timer?
    private var pendingShowWork: DispatchWorkItem?
    private var mainPopoverMoveObserver: NSObjectProtocol?

    private var mainMaxContentHeight: CGFloat = 640
    private var mainOnToggleMeters: (() -> Void)?
    private var mainOnOpenSettings: (() -> Void)?
    private var mainOnOpenCompressor: ((CompressorTarget) -> Void)?
    private var mainOnOpenEQ: ((EQTarget) -> Void)?
    private var mainOnOpenRoomEQ: ((RoomEQTarget) -> Void)?

    private static let hudDuration: TimeInterval = 1.5
    private static let clipHUDDuration: TimeInterval = 5.0
    private static let dimMonoHUDDuration: TimeInterval = 2.0
    private static let outputPickerHUDDuration: TimeInterval = 2.0
    private static let showDelay: TimeInterval = 0.1

    init(viewModel: MixerViewModel, volumeBar: VolumeBarController) {
        self.viewModel = viewModel
        self.volumeBar = volumeBar
    }

    /// Создаёт главный поповер и привязывает все HUD к кнопке статус-бара.
    func attach(statusItem: NSStatusItem, onToggleMeters: @escaping () -> Void, onOpenSettings: @escaping () -> Void, onOpenCompressor: @escaping (CompressorTarget) -> Void, onOpenEQ: @escaping (EQTarget) -> Void, onOpenRoomEQ: @escaping (RoomEQTarget) -> Void) {
        self.statusItem = statusItem
        mainOnToggleMeters = onToggleMeters
        mainOnOpenSettings = onOpenSettings
        mainOnOpenCompressor = onOpenCompressor
        mainOnOpenEQ = onOpenEQ
        mainOnOpenRoomEQ = onOpenRoomEQ
        // Высота поповера не должна выходить за видимую область экрана.
        mainMaxContentHeight = mainContentHeightLimit(for: screenForStatusItem(statusItem.button))
        if let outputID = viewModel.volumeKeyOutputID {
            _ = volumePopover(for: outputID)
        }
    }

    func toggleMainPopover() {
        guard let button = statusItem?.button else { return }
        if mainPopover?.isShown == true {
            stopObservingMainPopoverMoves()
            mainPopover?.performClose(nil)
            return
        }
        closeAll()
        mainPopover?.close()
        // Экран и доступная высота могли измениться с момента attach:
        // в полноэкранном режиме строка меню скрыта, а на другом мониторе
        // высота вообще другая. Считаем заново перед каждым показом.
        let screen = screenForStatusItem(button)
        mainMaxContentHeight = mainContentHeightLimit(for: screen)
        // Решаем по фактической высоте контента: при переполнении — ScrollView,
        // иначе обычный вид без прокрутки. Так «резинового» отскока нет.
        mainPopover = makeMainPopover()
        mainPopover?.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        mainPopover?.contentViewController?.view.window?.makeKey()

        // Если AppKit всё равно перевернул поповер или строка меню увела его
        // за верхний край, возвращаем окно на экран.
        if let screen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.observeMainPopoverMoves(on: screen)
                self.correctMainPopoverPosition(on: screen)
            }
        }
    }

    /// Экран, на котором нажали на иконку: в полноэкранном режиме окно строки
    /// меню может быть ещё не привязано к экрану, поэтому есть запасной путь
    /// по позиции курсора.
    private func screenForStatusItem(_ button: NSStatusBarButton?) -> NSScreen? {
        if let screen = button?.window?.screen {
            return screen
        }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
    }

    /// Полноэкранный Space определяем по системным presentation options
    /// активного приложения. Если RME Control уже успел стать активным и options
    /// сбросились, остаётся геометрия: в fullscreen строка меню скрыта, поэтому
    /// верх `visibleFrame` совпадает с верхом `frame`.
    private func isFullScreenPresentation(for screen: NSScreen?) -> Bool {
        if NSApp.currentSystemPresentationOptions.contains(.fullScreen) {
            return true
        }
        guard let screen else { return false }
        return screen.visibleFrame.maxY >= screen.frame.maxY - 0.5
    }

    /// Максимальная высота контента с запасом на стрелку и тень поповера.
    /// В fullscreen/autohide строка меню выезжает по клику и отнимает высоту,
    /// поэтому её толщина вычитается отдельно.
    private func mainContentHeightLimit(for screen: NSScreen?) -> CGFloat {
        guard let screen else { return 640 }
        let fullScreen = isFullScreenPresentation(for: screen)
        let menuBarHidden = screen.visibleFrame.maxY >= screen.frame.maxY - 0.5
        let menuBarInset = menuBarHidden ? NSStatusBar.system.thickness : 0
        let margin: CGFloat = fullScreen ? 64 : 48
        return max(280, screen.visibleFrame.height - menuBarInset - margin)
    }

    /// В полноэкранном режиме NSPopover следует за иконкой, когда строка меню
    /// прячется, и может уехать за верхний край. Если окно вышло за экран,
    /// возвращаем его: верхняя кромка встаёт по верхнему краю экрана.
    private func correctMainPopoverPosition(on screen: NSScreen) {
        guard let popover = mainPopover,
              popover.isShown
        else { return }

        positionHUDAtTop(of: popover, screen: screen)
    }

    /// Строка меню в полноэкранном режиме прячется и уводит иконку вверх вместе
    /// с поповером. Следим за перемещением окна и возвращаем его на экран.
    private func observeMainPopoverMoves(on screen: NSScreen) {
        stopObservingMainPopoverMoves()
        guard let window = mainPopover?.contentViewController?.view.window else { return }
        let correctPosition: @MainActor @Sendable () -> Void = { [weak self] in
            self?.correctMainPopoverPosition(on: screen)
        }
        mainPopoverMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { _ in
            DispatchQueue.main.async { correctPosition() }
        }
    }

    private func stopObservingMainPopoverMoves() {
        if let observer = mainPopoverMoveObserver {
            NotificationCenter.default.removeObserver(observer)
            mainPopoverMoveObserver = nil
        }
    }

    /// Keep all menu-bar alerts anchored below the menu bar, including when
    /// AppKit reports a temporarily hidden menu bar on an inactive display.
    private func presentHUD(_ popover: NSPopover, from button: NSStatusBarButton) {
        let screen = screenForStatusItem(button)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        guard let screen else { return }
        positionHUDAtTop(of: popover, screen: screen)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak popover] in
            guard let self, let popover else { return }
            self.positionHUDAtTop(of: popover, screen: screen)
        }
    }

    private func positionHUDAtTop(of popover: NSPopover, screen: NSScreen) {
        guard let button = statusItem?.button,
              popover.isShown,
              let window = popover.contentViewController?.view.window
        else { return }

        let barHeight = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top)
        let anchor: NSRect?
        if let buttonWindow = button.window, buttonWindow.isVisible {
            anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        } else {
            anchor = nil
        }
        let frame = Self.menuBarHUDFrame(window.frame, screen: screen.frame,
                                         visible: screen.visibleFrame,
                                         barHeight: barHeight, anchor: anchor)
        if frame != window.frame {
            window.setFrame(frame, display: true)
        }
    }

    /// The menu-bar reservation is honored even if visibleFrame temporarily
    /// includes the menu bar. Keep AppKit's horizontal icon alignment.
    static func menuBarHUDFrame(_ frame: NSRect, screen: NSRect, visible: NSRect,
                                barHeight: CGFloat, anchor: NSRect?) -> NSRect {
        var top = min(visible.maxY, screen.maxY - barHeight)
        if let anchor, anchor.intersects(screen), anchor.minY >= screen.maxY - barHeight * 2 {
            top = min(top, anchor.minY)
        }
        var corrected = frame
        corrected.origin.y = min(frame.minY, top - frame.height)
        // Don't move an alert back over the menu bar if it is too tall to fit.
        if corrected.minY < visible.minY && frame.height <= top - visible.minY {
            corrected.origin.y = visible.minY
        }
        corrected.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
        return corrected
    }

    /// Главный поповер: обычный вид, если контент помещается, иначе — с прокруткой.
    private func makeMainPopover() -> NSPopover {
        let view = VolumeControlView(
            viewModel: viewModel,
            maxContentHeight: mainMaxContentHeight,
            scrollable: mainPopoverNeedsScrolling(),
            onToggleMeters: mainOnToggleMeters,
            onOpenSettings: mainOnOpenSettings,
            onOpenCompressor: mainOnOpenCompressor,
            onOpenEQ: mainOnOpenEQ,
            onOpenRoomEQ: mainOnOpenRoomEQ
        )
        return makePopover(view, behavior: .transient)
    }

    /// Измеряет контент в том виде, в каком он будет показан без прокрутки.
    private func mainPopoverNeedsScrolling() -> Bool {
        let probe = VolumeControlView(viewModel: viewModel, maxContentHeight: mainMaxContentHeight)
        let controller = NSHostingController(rootView: probe)
        controller.sizingOptions = .preferredContentSize
        controller.view.layoutSubtreeIfNeeded()
        return controller.preferredContentSize.height > mainMaxContentHeight
    }

    /// - Parameter immediate: показывать сразу, без задержки — для изменений,
    ///   которые приходят из TotalMix, чтобы HUD успевал появиться во время перетаскивания фейдера.
    func showVolumeHUD(outputID: UUID, immediate: Bool = false) {
        guard mainPopover?.isShown != true, let button = statusItem?.button else { return }
        if volumeBar.isEnabled && outputID != viewModel.volumeKeyOutputID { return }
        cancelPending()
        closeStatusHUD()
        closeDimMonoPopover()
        closeOutputPickerHUD()

        if volumeBar.isEnabled {
            volumePopover?.close()
            volumeBar.show(outputID: outputID)
            return
        }
        let vp = volumePopover(for: outputID)
        if !vp.isShown {
            if immediate {
                presentHUD(vp, from: button)
            } else {
                scheduleShow { [weak self] in
                    guard let self, let button = self.statusItem?.button, let vp = self.volumePopover, !vp.isShown else { return }
                    self.presentHUD(vp, from: button)
                }
            }
        }
        scheduleDismiss(after: Self.hudDuration)
    }

    func showStatusHUD(kind: HUDStatusKind, duration: TimeInterval) {
        guard mainPopover?.isShown != true, statusItem?.button != nil else { return }
        cancelPending()
        closeVolumeHUD()
        closeDimMonoPopover()
        closeOutputPickerHUD()

        if statusHUDPopover == nil || statusHUDPopoverKind != kind || statusHUDPopover?.contentViewController?.view.window == nil {
            statusHUDPopover?.close()
            statusHUDPopover = makePopover(StatusHUDView(viewModel: viewModel, kind: kind), behavior: .applicationDefined)
            statusHUDPopoverKind = kind
        }

        guard let hud = statusHUDPopover else { return }
        if !hud.isShown {
            scheduleShow { [weak self] in
                guard let self, let button = self.statusItem?.button, let hud = self.statusHUDPopover, !hud.isShown else { return }
                self.presentHUD(hud, from: button)
            }
        }
        scheduleDismiss(after: duration)
    }

    func showClipIndicator(inputID: UUID) {
        if mainPopover?.isShown == true { return }
        guard let button = statusItem?.button else { return }

        if !clipVisible {
            clipPopover?.close()
            let name = viewModel.inputLabel(for: inputID)
            let p = makePopover(
                SingleStatusHUDView(icon: "exclamationmark.triangle.fill", title: String(localized: "Clipping on \(name)"), on: true, tint: .red),
                behavior: .applicationDefined
            )
            clipPopover = p

            NSApp.activate()
            presentHUD(p, from: button)
            clipVisible = true
        }

        clipDismissTimer?.invalidate()
        clipDismissTimer = scheduleTimer(after: Self.clipHUDDuration) { [weak self] in
            self?.closeClipIndicator()
        }
    }

    func updateDimMonoHUD(kind: HUDStatusKind) {
        let on: Bool
        switch kind {
        case .dim: on = viewModel.dimOn
        case .mono: on = viewModel.monoOn
        case .mute: on = viewModel.isVolumeKeyOutputMuted
        default: return
        }
        let icon = HUDStatusText.icon(kind)
        let status = HUDStatusText.onOff(kind, on: on)
        let title: String
        if kind == .mute, let outputID = viewModel.volumeKeyOutputID {
            title = "\(viewModel.outputName(for: outputID)): \(status)"
        } else {
            title = status
        }
        if mainPopover?.isShown == true { return }
        guard let button = statusItem?.button else { return }

        cancelPending()
        closeVolumeHUD()
        closeStatusHUD()
        closeOutputPickerHUD()
        dimMonoPopover?.close()
        let p = makePopover(SingleStatusHUDView(icon: icon, title: title, on: on), behavior: .applicationDefined)
        dimMonoPopover = p

        NSApp.activate()
        presentHUD(p, from: button)

        dimMonoDismissTimer?.invalidate()
        dimMonoDismissTimer = scheduleTimer(after: Self.dimMonoHUDDuration) { [weak self] in
            self?.closeDimMonoPopover()
        }
    }

    /// HUD выбора выхода для клавиш громкости. Показывается поверх остальных HUD
    /// и закрывает главный поповер, если он открыт.
    func showOutputPickerHUD() {
        guard let button = statusItem?.button else { return }
        if mainPopover?.isShown == true {
            stopObservingMainPopoverMoves()
            mainPopover?.close()
        }
        cancelPending()
        closeVolumeHUD()
        closeStatusHUD()
        closeDimMonoPopover()

        // Show the new selected output in the widget immediately, even if its
        // panel was hidden. The normal output-picker alert is retained.
        volumeBar.showSelectedOutput()

        if outputPickerPopover == nil {
            outputPickerPopover = makePopover(OutputPickerHUDView(viewModel: viewModel), behavior: .applicationDefined)
        }
        if outputPickerPopover?.isShown != true, let picker = outputPickerPopover {
            presentHUD(picker, from: button)
        }

        outputPickerDismissTimer?.invalidate()
        outputPickerDismissTimer = scheduleTimer(after: Self.outputPickerHUDDuration) { [weak self] in
            self?.closeOutputPickerHUD()
        }
    }

    func closeAll() {
        cancelPending()
        stopObservingMainPopoverMoves()
        mainPopover?.close()
        closeVolumeHUD()
        closeStatusHUD()
        closeDimMonoPopover()
        closeOutputPickerHUD()
        closeClipIndicator()
    }

    // MARK: - Private

    private func makePopover<Content: View>(_ rootView: Content, behavior: NSPopover.Behavior) -> NSPopover {
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.behavior = behavior
        popover.contentViewController = hosting
        return popover
    }

    /// Таймер в режиме `.common`, чтобы срабатывал и во время трекинга мыши/меню.
    private func scheduleTimer(after interval: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func closeClipIndicator() {
        clipDismissTimer?.invalidate()
        clipDismissTimer = nil
        if clipPopover?.isShown == true { clipPopover?.close() }
        clipVisible = false
    }

    private func closeDimMonoPopover() {
        dimMonoDismissTimer?.invalidate()
        dimMonoDismissTimer = nil
        if dimMonoPopover?.isShown == true { dimMonoPopover?.close() }
    }

    private func closeOutputPickerHUD() {
        outputPickerDismissTimer?.invalidate()
        outputPickerDismissTimer = nil
        if outputPickerPopover?.isShown == true { outputPickerPopover?.close() }
    }

    private func volumePopover(for outputID: UUID) -> NSPopover {
        if let p = volumePopover, volumePopoverTarget == outputID {
            return p
        }
        volumePopover?.close()
        let p = makePopover(VolumeHUDView(viewModel: viewModel, outputID: outputID), behavior: .applicationDefined)
        volumePopover = p
        volumePopoverTarget = outputID
        return p
    }

    private func scheduleShow(_ work: @escaping @MainActor () -> Void) {
        let item = DispatchWorkItem {
            MainActor.assumeIsolated { work() }
        }
        pendingShowWork = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: item)
    }

    private func scheduleDismiss(after interval: TimeInterval) {
        dismissTimer?.invalidate()
        dismissTimer = scheduleTimer(after: interval) { [weak self] in
            self?.closeVolumeHUD()
            self?.closeStatusHUD()
        }
    }

    private func cancelPending() {
        pendingShowWork?.cancel()
        pendingShowWork = nil
        dismissTimer?.invalidate()
        dismissTimer = nil
    }

    private func closeVolumeHUD() {
        volumeBar.hideTransient()
        if volumePopover?.isShown == true { volumePopover?.close() }
    }

    private func closeStatusHUD() {
        if statusHUDPopover?.isShown == true { statusHUDPopover?.close() }
    }
}
