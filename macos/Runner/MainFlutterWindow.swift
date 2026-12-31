import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var activeSecurityScopedURLs: [String: (url: URL, started: Bool)] = [:]
  private var desktopLyricsController: DesktopLyricsPanelController?
  private var desktopLyricsChannel: FlutterMethodChannel?
  private var windowAppearanceChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    applyWindowAppearance(isDark: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerAsrSecurityScopedStorageChannel(
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    registerDesktopLyricsChannel(
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    registerWindowAppearanceChannel(
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )

    super.awakeFromNib()
  }

  private func applyWindowAppearance(isDark: Bool) {
    self.titlebarAppearsTransparent = true
    if isDark {
      self.appearance = NSAppearance(named: .darkAqua)
      self.backgroundColor = NSColor(
        srgbRed: 0x18 / 255.0,
        green: 0x18 / 255.0,
        blue: 0x18 / 255.0,
        alpha: 1.0
      )
    } else {
      self.appearance = NSAppearance(named: .aqua)
      self.backgroundColor = NSColor(
        srgbRed: 1.0,
        green: 1.0,
        blue: 1.0,
        alpha: 1.0
      )
    }
  }

  private func registerWindowAppearanceChannel(
    binaryMessenger: FlutterBinaryMessenger
  ) {
    let channel = FlutterMethodChannel(
      name: "lyric_forge/window_appearance",
      binaryMessenger: binaryMessenger
    )
    self.windowAppearanceChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }
      if call.method == "setAppearance" {
        let args = call.arguments as? [String: Any]
        let isDark = (args?["dark"] as? Bool) ?? true
        DispatchQueue.main.async {
          self.applyWindowAppearance(isDark: isDark)
          result(true)
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func registerDesktopLyricsChannel(
    binaryMessenger: FlutterBinaryMessenger
  ) {
    let channel = FlutterMethodChannel(
      name: "lyric_forge/desktop_lyrics",
      binaryMessenger: binaryMessenger
    )
    self.desktopLyricsChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      let primary = (args?["primary"] as? String) ?? ""
      let secondary = (args?["secondary"] as? String) ?? ""

      DispatchQueue.main.async {
        switch call.method {
        case "show":
          let controller = self.desktopLyricsController ?? DesktopLyricsPanelController { [weak self] in
            self?.desktopLyricsChannel?.invokeMethod("closed", arguments: nil)
          }
          self.desktopLyricsController = controller
          controller.show(primary: primary, secondary: secondary)
          result(true)
        case "update":
          self.desktopLyricsController?.update(primary: primary, secondary: secondary)
          result(true)
        case "hide":
          self.desktopLyricsController?.hide()
          result(true)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }

  private func registerAsrSecurityScopedStorageChannel(
    binaryMessenger: FlutterBinaryMessenger
  ) {
    let channel = FlutterMethodChannel(
      name: "lyric_forge/asr_security_scoped_storage",
      binaryMessenger: binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterError(
          code: "window_unavailable",
          message: "macOS storage authorization window is unavailable",
          details: nil
        ))
        return
      }

      switch call.method {
      case "createAndStartBookmark":
        guard
          let arguments = call.arguments as? [String: Any],
          let rawPath = arguments["path"] as? String,
          !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
          result(FlutterError(
            code: "invalid_path",
            message: "A model storage folder is required",
            details: nil
          ))
          return
        }
        self.createAndStartBookmark(path: rawPath, result: result)

      case "restoreAndStartBookmark":
        guard
          let arguments = call.arguments as? [String: Any],
          let encoded = arguments["bookmark"] as? String,
          let data = Data(base64Encoded: encoded)
        else {
          result(FlutterError(
            code: "invalid_bookmark",
            message: "The saved model storage bookmark is invalid",
            details: nil
          ))
          return
        }
        self.restoreAndStartBookmark(data: data, result: result)

      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func createAndStartBookmark(
    path: String,
    result: @escaping FlutterResult
  ) {
    let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    do {
      let bookmark = try url.bookmarkData(
        options: [.withSecurityScope],
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      )
      activateSecurityScopedURL(url)
      result([
        "path": url.path,
        "bookmark": bookmark.base64EncodedString(),
      ])
    } catch {
      result(FlutterError(
        code: "bookmark_creation_failed",
        message: "无法保存模型目录的 macOS 持久访问授权",
        details: error.localizedDescription
      ))
    }
  }

  private func restoreAndStartBookmark(
    data: Data,
    result: @escaping FlutterResult
  ) {
    do {
      var stale = false
      let url = try URL(
        resolvingBookmarkData: data,
        options: [.withSecurityScope, .withoutUI],
        relativeTo: nil,
        bookmarkDataIsStale: &stale
      ).standardizedFileURL

      activateSecurityScopedURL(url)
      let bookmark: Data
      if stale {
        bookmark = try url.bookmarkData(
          options: [.withSecurityScope],
          includingResourceValuesForKeys: nil,
          relativeTo: nil
        )
      } else {
        bookmark = data
      }

      result([
        "path": url.path,
        "bookmark": bookmark.base64EncodedString(),
      ])
    } catch {
      result(FlutterError(
        code: "bookmark_restore_failed",
        message: "无法恢复模型目录的 macOS 持久访问授权，请重新选择模型存储位置",
        details: error.localizedDescription
      ))
    }
  }

  private func activateSecurityScopedURL(_ url: URL) {
    let key = url.standardizedFileURL.path
    if activeSecurityScopedURLs[key] != nil {
      return
    }

    let started = url.startAccessingSecurityScopedResource()
    activeSecurityScopedURLs[key] = (url: url, started: started)
  }

  deinit {
    desktopLyricsController?.hide()
    for entry in activeSecurityScopedURLs.values where entry.started {
      entry.url.stopAccessingSecurityScopedResource()
    }
  }
}

private final class DesktopLyricsPanelController: NSObject {
  private let panel: NSPanel
  private let primaryLabel: NSTextField
  private let secondaryLabel: NSTextField
  private let onClosed: () -> Void
  private var hasPositioned = false

  init(onClosed: @escaping () -> Void) {
    self.onClosed = onClosed

    let initialFrame = NSRect(x: 200, y: 80, width: 720, height: 96)
    let panel = NSPanel(
      contentRect: initialFrame,
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isMovableByWindowBackground = true
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    self.panel = panel

    let effectView = NSVisualEffectView(frame: NSRect(origin: .zero, size: initialFrame.size))
    effectView.autoresizingMask = [.width, .height]
    effectView.material = .hudWindow
    effectView.blendingMode = .behindWindow
    effectView.state = .active
    effectView.wantsLayer = true
    effectView.layer?.cornerRadius = 18
    effectView.layer?.masksToBounds = true
    effectView.layer?.borderWidth = 1
    effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor

    let primary = NSTextField(labelWithString: "")
    primary.font = NSFont.systemFont(ofSize: 24, weight: .bold)
    primary.textColor = .white
    primary.alignment = .center
    primary.lineBreakMode = .byTruncatingTail
    primary.maximumNumberOfLines = 1
    primary.translatesAutoresizingMaskIntoConstraints = false
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
    shadow.shadowOffset = NSSize(width: 0, height: -1)
    shadow.shadowBlurRadius = 4
    primary.shadow = shadow
    self.primaryLabel = primary

    let secondary = NSTextField(labelWithString: "")
    secondary.font = NSFont.systemFont(ofSize: 13, weight: .medium)
    secondary.textColor = NSColor.white.withAlphaComponent(0.76)
    secondary.alignment = .center
    secondary.lineBreakMode = .byTruncatingTail
    secondary.maximumNumberOfLines = 1
    secondary.translatesAutoresizingMaskIntoConstraints = false
    self.secondaryLabel = secondary

    let stack = NSStackView(views: [primary, secondary])
    stack.orientation = .vertical
    stack.alignment = .centerX
    stack.spacing = 4
    stack.translatesAutoresizingMaskIntoConstraints = false

    let closeButton = NSButton(title: "×", target: nil, action: nil)
    closeButton.isBordered = false
    closeButton.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
    closeButton.contentTintColor = NSColor.white.withAlphaComponent(0.72)
    closeButton.toolTip = "关闭桌面歌词"
    closeButton.translatesAutoresizingMaskIntoConstraints = false

    effectView.addSubview(stack)
    effectView.addSubview(closeButton)
    panel.contentView = effectView

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: effectView.leadingAnchor, constant: 42),
      stack.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -42),
      stack.centerYAnchor.constraint(equalTo: effectView.centerYAnchor),

      closeButton.topAnchor.constraint(equalTo: effectView.topAnchor, constant: 8),
      closeButton.trailingAnchor.constraint(equalTo: effectView.trailingAnchor, constant: -10),
      closeButton.widthAnchor.constraint(equalToConstant: 24),
      closeButton.heightAnchor.constraint(equalToConstant: 24),
    ])

    super.init()
    closeButton.target = self
    closeButton.action = #selector(handleClose)
  }

  @objc private func handleClose() {
    hide()
    onClosed()
  }

  func show(primary: String, secondary: String) {
    if !hasPositioned, let screenFrame = NSScreen.main?.visibleFrame {
      let width = min(740.0, max(420.0, screenFrame.width - 80.0))
      let height: CGFloat = 96.0
      let originX = screenFrame.midX - width / 2.0
      let originY = screenFrame.minY + 48.0
      panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
      hasPositioned = true
    }
    update(primary: primary, secondary: secondary)
    panel.orderFrontRegardless()
  }

  func update(primary: String, secondary: String) {
    primaryLabel.stringValue = primary.isEmpty ? "Elysium Player" : primary
    let trimmedSecondary = secondary.trimmingCharacters(in: .whitespacesAndNewlines)
    secondaryLabel.stringValue = trimmedSecondary
    secondaryLabel.isHidden = trimmedSecondary.isEmpty
  }

  func hide() {
    panel.orderOut(nil)
  }
}
