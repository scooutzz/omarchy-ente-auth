import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// The Ente Auth panel: every account, the code it currently holds, and the
// seconds left before that code changes.
//
// The codes are read from the Ente CLI, which is the only holder of the
// account secrets. This panel never sees a secret, and a copied code is
// marked sensitive so Omarchy's clipboard history leaves it out.
Panel {
  id: root
  moduleName: "enteauth.bar"
  ipcTarget: "enteauth.bar"
  // The bar widget owns the single IPC handler this target allows.
  manageIpc: false

  // Injected by the bar widget.
  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // ---- state -------------------------------------------------------------

  property string filterText: ""
  property int cursorIndex: 0
  property bool cursorActive: false
  property string copiedValue: ""
  property double nowMs: Date.now()
  property bool scanning: false
  property bool scanFailed: false
  property int accountsBeforeAdd: 0

  readonly property int clearAfterSeconds: Math.max(0, Number(root.setting("clearClipboardAfter", 30)))
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.5)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var visibleAccounts: Model.filterAccounts(bridge.accounts, filterText)

  // There is nothing to search while the widget cannot read any codes yet.
  readonly property bool showSearch: !root.bridge.cliMissing && !root.bridge.signedOut

  // What the panel offers when there is nothing to show yet: installing the
  // CLI, signing in, or trying again.
  readonly property var setupActions: root.buildSetupActions()
  readonly property bool showingSetup: root.visibleAccounts.length === 0 && root.setupActions.length > 0
  readonly property var listView: panel.loadedContent ? panel.loadedContent.listView : null

  // The bridge does the talking to the CLI. It only works while the panel is
  // open, so a closed panel costs nothing.
  property var bridge: EnteBridge {
    configuredPath: String(root.setting("cliPath", ""))
    refreshSeconds: Math.max(10, Number(root.setting("refreshSeconds", 25)))
  }

  // ---- lifecycle ---------------------------------------------------------

  onOpenedChanged: {
    if (opened) {
      // The panel opens with the first entry under the cursor, the clock
      // starts from now, so the countdowns are right, and the search starts
      // empty: it belongs to one visit.
      root.nowMs = Date.now()
      root.cursorIndex = 0
      root.cursorActive = true
      root.clearSearch()
      root.bridge.start()
    } else {
      root.bridge.stop()
      root.cursorActive = false
    }
  }

  // The search line is cleared when the panel opens: a filter left over from
  // the last visit would hide accounts for no reason.
  function clearSearch() {
    root.filterText = ""
    var input = panel.loadedContent ? panel.loadedContent.searchInput : null
    if (input) input.text = ""
  }

  function refresh() {
    if (!root.opened) return
    if (root.bridge.cliMissing) {
      root.bridge.cliResolved = false
      root.bridge.resolve()
      return
    }
    root.bridge.refreshList()
    root.bridge.requestCodes(true)
  }

  // ---- cursor ------------------------------------------------------------

  function cursorCount() {
    if (root.showingSetup) return root.setupActions.length
    return root.visibleAccounts.length
  }

  function moveCursor(delta) {
    if (root.showingSetup) {
      var count = root.setupActions.length
      if (count === 0) return
      root.cursorIndex = Math.max(0, Math.min(count - 1, root.cursorIndex + delta))
      root.cursorActive = true
      return
    }
    // The add row sits above the accounts and takes the index -1.
    var accounts = root.visibleAccounts.length
    if (accounts === 0) return
    root.cursorIndex = Math.max(-1, Math.min(accounts - 1, root.cursorIndex + delta))
    root.cursorActive = true
    Qt.callLater(root.scrollCursorIntoView)
  }

  function scrollCursorIntoView() {
    var list = root.listView
    if (!list || list.count === 0) return
    var index = Math.max(0, Math.min(list.count - 1, root.cursorIndex))
    var position = list.itemAtIndex(index)
    if (!position) return
    if (position.y < list.contentY) list.contentY = position.y
    else if (position.y + position.height > list.contentY + list.height)
      list.contentY = position.y + position.height - list.height
  }

  function activateSelected() {
    if (root.showingSetup) {
      var action = root.setupActions[root.cursorIndex]
      if (action) root.runSetupAction(action)
      return
    }
    // The add row: scan a QR code and let the app import it.
    if (root.cursorIndex < 0) {
      root.addCode()
      return
    }
    var account = root.visibleAccounts[root.cursorIndex]
    if (account) root.copyAccount(account.id)
  }

  // Copies the code at a given place in the list, for a keybinding that
  // wants a code without the panel being open.
  function copyIndex(index) {
    var account = root.visibleAccounts[Number(index)]
    if (!account) return
    root.cursorIndex = Number(index)
    root.copyAccount(account.id)
  }

  // The new code reaches the server a moment after the app imported it.
  Timer {
    id: addRefreshTimer
    interval: 6000
    repeat: false
    onTriggered: {
      root.scanning = false
      root.scanFailed = false
      root.bridge.refreshList()
      root.bridge.requestCodes(true)
      // The app was asked to import the code. If the vault did not grow, it
      // did not: the usual reason is an app that is not signed in.
      if (root.accountsBeforeAdd > 0 && root.bridge.accounts.length <= root.accountsBeforeAdd) {
        root.notifyNotAdded()
      }
      root.accountsBeforeAdd = 0
    }
  }

  function notifyNotAdded() {
    notifyProc.command = [
      "omarchy-notification-send", "-g", "󰐲", "-u", "critical",
      strings.t("panel.notAdded"), strings.t("panel.notAddedHint")
    ]
    notifyProc.running = true
  }

  // ---- add a code -------------------------------------------------------

  // The code is added by the Ente Auth app itself: the CLI only reads. The
  // app takes an otpauth:// URI and imports it, so the flow is to scan the
  // QR code on the screen and hand the result over.
  //
  // Omarchy's own capture command decodes the QR and puts the result in the
  // clipboard, marked sensitive, because a QR code carries a secret. The
  // clipboard is read back here and cleared afterwards.
  function addCode() {
    if (root.scanning) return
    root.scanning = true
    root.close()
    scanProc.command = ["omarchy", "capture", "qr"]
    scanProc.running = true
  }

  // Reads whatever is in the clipboard and treats it as a scanned code.
  // This is the step after the capture, kept apart so it can be driven on
  // its own.
  function addFromClipboard() {
    clipboardProc.running = true
  }

  function handleScannedCode(raw) {
    var uri = String(raw || "").trim()
    // Only an otpauth URI is ever handed over.
    if (uri.indexOf("otpauth://") !== 0 || uri.length > 4096 || uri.indexOf("\n") !== -1) {
      root.reportScanFailure()
      return
    }
    addProc.command = ["enteauth", uri]
    addProc.running = true
    // Remember how many accounts there were, so the app can be told when it
    // did not add anything.
    root.accountsBeforeAdd = root.bridge.accounts.length
    // The clipboard held the secret a moment ago; it does not need to hold
    // it any longer.
    clearProc.command = ["sh", "-c", "IFS= read -r line; current=$(timeout 2 wl-paste -n 2>/dev/null); [ \"$current\" = \"$line\" ] && wl-copy --clear"]
    clearProc.pending = uri
    clearProc.running = true
    // The app syncs the new code to the server; the list follows a moment
    // later.
    addRefreshTimer.restart()
  }

  // The capture command says so itself when it finds no QR code; this is
  // for the case where the command is not there at all.
  function reportScanFailure() {
    root.scanning = false
    root.scanFailed = true
    notifyProc.command = [
      "omarchy-notification-send", "-g", "󰐲", "-u", "critical",
      strings.t("panel.scanFailed"), strings.t("panel.scanFailedHint")
    ]
    notifyProc.running = true
  }

  Process {
    id: notifyProc
  }

  Process {
    id: scanProc
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        // Omarchy showed its own notification about the failed scan.
        root.scanning = false
        root.scanFailed = true
        return
      }
      clipboardProc.running = true
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
      }
    }
  }

  Process {
    id: clipboardProc
    command: ["wl-paste", "-n"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.handleScannedCode(text)
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.scanning = false
        root.scanFailed = true
      }
    }
  }

  Process {
    id: addProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
      }
    }
  }

  // The new code reaches the server a moment after the app imported it.

  // ---- setup actions -----------------------------------------------------

  // The steps between a bare machine and a working panel. Each one opens a
  // floating terminal, where the password prompt and the login prompt have
  // somewhere to go.
  function buildSetupActions() {
    var actions = []
    if (root.bridge.cliMissing) {
      actions.push({
        id: "install",
        label: strings.t("action.install"),
        // The official release, installed for the user: no root, no
        // password, and always the current version.
        terminal: "mkdir -p $HOME/.local/bin; url=$(curl -fsSL https://api.github.com/repos/ente/ente/releases/latest | grep -o 'https://[^\"]*linux-amd64.tar.gz' | head -1); curl -fsSL $url | tar xz -C $HOME/.local/bin"
      })
    }
    if (root.bridge.signedOut) {
      // The CLI that was found is the one that signs in.
      actions.push({
        id: "login",
        label: strings.t("action.login"),
        terminal: (root.bridge.cliPath || "ente") + " account login --app auth"
      })
    }
    if (root.bridge.status === "error" || root.bridge.status === "offline") {
      actions.push({ id: "retry", label: strings.t("action.retry"), terminal: "" })
    }
    return actions
  }

  function runSetupAction(action) {
    if (!action) return
    if (action.id === "retry") {
      root.refresh()
      return
    }
    setupProc.command = ["omarchy-launch-floating-terminal-with-presentation", action.terminal]
    setupProc.running = true
    // The terminal needs the keyboard, and the panel would take it away
    // again, so the panel steps aside.
    root.close()
  }

  Process {
    id: setupProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
      }
    }
  }

  // ---- clipboard ---------------------------------------------------------

  // The code is handed over on the standard input and never in a command
  // line: a process list is readable by anything running on the machine.
  // The shell reads the line and gives wl-copy a clean end of input, which
  // wl-copy waits for before it offers the text.
  //
  // --sensitive marks the content, and the Omarchy clipboard history leaves
  // anything marked that way out.
  function copyToClipboard(value) {
    copyProc.command = ["sh", "-c", "IFS= read -r line; printf %s \"$line\" | wl-copy --sensitive"]
    copyProc.pending = value
    copyProc.running = true
  }

  function copyAccount(id) {
    var code = root.bridge.codeFor(id)
    if (!code) return
    root.copyToClipboard(code.otp)
    root.copiedValue = code.otp
    clearTimer.restart()
    // The code is in the clipboard now; the panel has done its job.
    root.close()
  }

  // Clearing the clipboard only happens when it still holds the code that was
  // copied: a newer copy by the user is theirs, not ours to throw away.
  function clearCopiedValue() {
    if (root.copiedValue === "") return
    clearProc.command = ["sh", "-c", "IFS= read -r line; current=$(timeout 2 wl-paste -n 2>/dev/null); [ \"$current\" = \"$line\" ] && wl-copy --clear"]
    clearProc.pending = root.copiedValue
    clearProc.running = true
    root.copiedValue = ""
  }

  Process {
    id: copyProc
    property string pending: ""
    stdinEnabled: false

    onStarted: {
      stdinEnabled = true
      write(pending + "\n")
    }

    onExited: pending = ""

    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
      }
    }
  }

  Process {
    id: clearProc
    property string pending: ""
    stdinEnabled: false

    onStarted: {
      stdinEnabled = true
      write(pending + "\n")
    }

    onExited: pending = ""
  }

  // The clipboard forgets the code a while after it was copied, unless the
  // clipboard holds something else by then.
  Timer {
    id: clearTimer
    interval: root.clearAfterSeconds * 1000
    repeat: false
    onTriggered: root.clearCopiedValue()
  }

  // ---- helpers -----------------------------------------------------------

  function secondsLabel(code) {
    if (!code) return ""
    var left = Model.remainingSeconds(code.validUntil, root.nowMs)
    return strings.t("panel.seconds").arg(Commons.I18n.formatNumber(left))
  }

  // The title and the hint of the empty state, which is also where the
  // widget explains itself when it cannot work yet.
  function stateTitle() {
    if (root.bridge.cliMissing) return strings.t("panel.noCli")
    if (root.bridge.signedOut) return strings.t("panel.signedOut")
    if (root.bridge.status === "error") return strings.t("panel.error")
    if (root.bridge.status === "offline") return strings.t("panel.offline")
    if (root.bridge.busy) return strings.t("panel.loading")
    if (root.filterText !== "") return strings.t("panel.noMatches").arg(root.filterText)
    return strings.t("panel.empty")
  }

  function stateHint() {
    if (root.bridge.cliMissing) return strings.t("panel.noCliHint")
    if (root.bridge.signedOut) return strings.t("panel.signedOutHint")
    if (root.bridge.status === "error") return root.bridge.errorText !== "" ? root.bridge.errorText : strings.t("panel.retryHint")
    if (root.bridge.status === "offline") return strings.t("panel.offlineHint")
    if (root.bridge.busy) return strings.t("panel.loading")
    if (root.filterText !== "") return strings.t("panel.noMatchesHint")
    return strings.t("panel.emptyHint")
  }

  // ---- panel -------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    // The search line takes the focus, so typing filters right away. Without
    // a search line there is nothing to type into, and the panel keeps the
    // focus itself.
    focusTarget: panel.loadedContent ? (root.showSearch ? panel.loadedContent.searchInput : panel.loadedContent) : null
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: Component {
      Item {
        id: contentRoot
        property alias listView: accountList
        property alias searchInput: searchInput

        anchors.fill: parent
        implicitHeight: column.implicitHeight

        // Every key comes here first, because the search line forwards them.
        // The ones this takes are the navigation keys; the rest are typed
        // into the search.
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          // Ctrl-j and Ctrl-k walk the list without disturbing the search.
          if (event.modifiers & Qt.ControlModifier) {
            if (event.key === Qt.Key_J) { root.moveCursor(1); event.accepted = true; return }
            if (event.key === Qt.Key_K) { root.moveCursor(-1); event.accepted = true; return }
          }
          if (event.key === Qt.Key_Up) { root.moveCursor(-1); event.accepted = true; return }
          if (event.key === Qt.Key_Down) { root.moveCursor(1); event.accepted = true; return }
          if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { root.activateSelected(); event.accepted = true; return }
          if (event.key === Qt.Key_Escape) { root.close(); event.accepted = true; return }
        }

        Column {
          id: column
          anchors.left: parent.left
          anchors.right: parent.right
          spacing: Style.space(10)

          // ---------- header ----------
          Item {
            width: parent.width
            implicitHeight: Math.max(titleText.implicitHeight, countText.implicitHeight)

            Text {
              id: titleText
              textFormat: Text.PlainText
              text: strings.t("panel.title")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
            }

            Text {
              id: countText
              textFormat: Text.PlainText
              text: root.bridge.accounts.length === 0 ? ""
                : strings.tn("panel.accounts", root.bridge.accounts.length).arg(Commons.I18n.formatNumber(root.bridge.accounts.length))
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          // ---------- add a code ----------
          // The first row of the list: the code is scanned and the Ente Auth
          // app imports it.
          CursorSurface {
            id: addRow
            width: parent.width
            height: Style.space(34)
            visible: root.visibleAccounts.length > 0
            hasCursor: root.cursorActive && root.cursorIndex < 0
            foreground: root.foreground
            accent: root.accent

            RowLayout {
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(8)
              spacing: Style.space(10)

              Text {
                textFormat: Text.PlainText
                // The Nerd Font plus, like the one the VPN plugin uses.
                // Four hex digits are not enough for this one: \uF041 would
                // be the glyph and the 5 the next character.
                text: "\u{F0415}"
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.icon
                Layout.preferredWidth: Style.space(24)
                horizontalAlignment: Text.AlignHCenter
              }

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: strings.t("panel.addCode")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              Text {
                textFormat: Text.PlainText
                text: "ctrl-k"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onEntered: {
                root.cursorActive = true
                root.cursorIndex = -1
              }
              onClicked: root.addCode()
            }
          }

          // ---------- search ----------
          TextField {
            id: searchInput
            width: parent.width
            font.pixelSize: Style.font.bodySmall
            placeholderText: strings.t("panel.search")
            placeholderTextColor: root.dim
            foreground: root.foreground
            selectByMouse: true
            // There is nothing to search while the widget cannot read any
            // codes yet.
            visible: root.showSearch
            // Every key comes to the panel first, so the arrows walk the
            // list and the rest is typed into the search.
            Keys.priority: Keys.BeforeItem
            Keys.forwardTo: [contentRoot]
            onTextChanged: {
              if (text !== root.filterText) {
                root.filterText = text
                root.cursorIndex = 0
              }
            }
          }

          // ---------- accounts ----------
          Item {
            width: parent.width
            height: root.visibleAccounts.length === 0 ? Style.space(96) : Math.min(Style.space(340), root.visibleAccounts.length * Style.space(42))

            ListView {
              id: accountList
              anchors.fill: parent
              model: root.visibleAccounts
              clip: true
              spacing: Style.space(2)
              boundsBehavior: Flickable.StopAtBounds

              delegate: AccountRow {}
            }

            // ---------- empty and error states ----------
            Column {
              anchors.centerIn: parent
              width: parent.width - Style.space(20)
              spacing: Style.space(4)
              visible: root.visibleAccounts.length === 0

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.stateTitle()
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
              }

              Text {
                width: parent.width
                textFormat: Text.PlainText
                text: root.stateHint()
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
              }

              // The steps that get the widget working, each one a click or
              // an Enter away.
              Column {
                width: parent.width
                spacing: Style.space(4)
                visible: root.showingSetup

                Repeater {
                  model: root.setupActions

                  Item {
                    id: actionRow
                    required property var modelData
                    required property int index

                    width: parent.width
                    height: Style.space(26)
                    readonly property bool selected: root.cursorActive && root.cursorIndex === index

                    Rectangle {
                      anchors.fill: parent
                      radius: Style.cornerRadius
                      color: actionRow.selected ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12) : "transparent"
                    }

                    Text {
                      anchors.left: parent.left
                      anchors.leftMargin: Style.space(8)
                      anchors.verticalCenter: parent.verticalCenter
                      textFormat: Text.PlainText
                      text: (actionRow.selected ? "▸ " : "  ") + actionRow.modelData.label
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: actionRow.selected
                      elide: Text.ElideRight
                    }

                    MouseArea {
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        root.cursorIndex = actionRow.index
                        root.cursorActive = false
                        root.runSetupAction(actionRow.modelData)
                      }
                      onEntered: {
                        root.cursorIndex = actionRow.index
                        root.cursorActive = true
                      }
                    }
                  }
                }
              }
            }
          }

          // ---------- shortcuts ----------
          Text {
            width: parent.width
            visible: root.visibleAccounts.length > 0 || root.showingSetup
            textFormat: Text.PlainText
            text: strings.t("panel.hint")
            color: Qt.darker(root.foreground, 1.9)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
          }
        }
      }
    }
  }

  Timer {
    id: clock
    interval: 1000
    repeat: true
    running: root.opened
    onTriggered: root.nowMs = Date.now()
  }

  // One account: who it belongs to on the left, the code on the right, and
  // the seconds it has left under it.
  component AccountRow: Item {
    id: row
    required property var modelData
    required property int index

    width: ListView.view ? ListView.view.width : 0
    height: Style.space(40)

    readonly property var account: modelData
    readonly property var code: root.bridge.codeFor(String(modelData.id))
    readonly property bool selected: root.cursorActive && root.cursorIndex === index
    readonly property int secondsLeft: code ? Model.remainingSeconds(code.validUntil, root.nowMs) : 0

    Rectangle {
      anchors.fill: parent
      anchors.rightMargin: -Style.space(4)
      radius: Style.cornerRadius
      color: row.selected ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12) : "transparent"
    }

    Column {
      anchors.left: parent.left
      anchors.right: codeBlock.left
      anchors.rightMargin: Style.space(12)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: row.account.issuer !== "" ? row.account.issuer : row.account.name
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        elide: Text.ElideRight
      }

      Text {
        width: parent.width
        visible: row.account.accountName !== ""
        textFormat: Text.PlainText
        text: row.account.accountName
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }
    }

    Column {
      id: codeBlock
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)

      Text {
        id: codeText
        textFormat: Text.PlainText
        // A code is a string: it keeps the zeroes it starts with.
        text: row.code ? row.code.otp : "······"
        color: row.code ? root.foreground : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
        Layout.alignment: Qt.AlignRight
        horizontalAlignment: Text.AlignRight
        renderType: Text.NativeRendering
      }

      Text {
        textFormat: Text.PlainText
        text: row.code ? root.secondsLabel(row.code) : ""
        color: row.secondsLeft <= 5 && row.code ? root.urgent : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        Layout.alignment: Qt.AlignRight
        horizontalAlignment: Text.AlignRight
      }
    }

    // The life left in the current code, drawn as a hairline under the row.
    Rectangle {
      anchors.bottom: parent.bottom
      anchors.left: parent.left
      anchors.right: parent.right
      height: 1
      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)
    }

    Rectangle {
      anchors.bottom: parent.bottom
      anchors.left: parent.left
      height: 1
      width: parent.width * (row.code ? Model.remainingFraction(row.code.validUntil, root.nowMs, 30) : 0)
      color: row.secondsLeft <= 5 && row.code ? root.urgent : root.foreground
      opacity: row.code ? 0.5 : 0
    }

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: {
        root.cursorIndex = row.index
        root.cursorActive = false
        root.copyAccount(String(row.account.id))
      }
      onEntered: {
        root.cursorIndex = row.index
        root.cursorActive = true
      }
    }
  }
}
