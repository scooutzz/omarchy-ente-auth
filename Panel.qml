import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// The Bitwarden panel: every login that carries a key, the code it holds
// right now, and the seconds it has left.
//
// The codes come from the helper, which talks to the Bitwarden CLI. The
// vault session key stays in the helper: this panel only ever sees a code.
Panel {
  id: root
  moduleName: "bitwarden.bar"
  ipcTarget: "bitwarden.bar"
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

  // "" is the list, "form" is the form that adds or changes a code.
  property string view: ""
  property string filterText: ""
  property int cursorIndex: 0
  property bool cursorActive: false
  property string copiedValue: ""
  property double nowMs: Date.now()
  property double accountsAt: 0

  // The form.
  property string formMode: "add"     // add | edit
  property string formName: ""
  property string formUsername: ""
  property string formSecret: ""
  property string formNotes: ""
  property string formError: ""
  property string editingId: ""

  // The unlock.
  property string unlockPassword: ""
  property string unlockError: ""

  // The delete that waits for a yes.
  property string pendingDeleteId: ""
  property string pendingDeleteName: ""

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(foreground, 1.5)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property var bridge: BwBridge {}
  readonly property var visibleAccounts: Model.filterAccounts(bridge.accounts, filterText)

  // The widget is ready when the vault is open and the codes are there.
  readonly property bool ready: bridge.status === "ready"
  readonly property bool showSearch: root.ready

  // ---- lifecycle ---------------------------------------------------------

  onOpenedChanged: {
    if (opened) {
      // The panel opens with the first entry under the cursor, the clock
      // starts from now, so the countdowns are right, and the search starts
      // empty: it belongs to one visit.
      root.nowMs = Date.now()
      root.cursorIndex = 0
      root.cursorActive = true
      root.view = ""
      root.resetForm()
      root.clearSearch()
      root.bridge.start()
    } else {
      root.cursorActive = false
      root.view = ""
      root.resetForm()
    }
  }

  function refresh() {
    root.bridge.refresh()
  }

  // The search line is cleared when the panel opens: a filter left over from
  // the last visit would hide accounts for no reason.
  function clearSearch() {
    root.filterText = ""
    var input = panel.loadedContent ? panel.loadedContent.searchInput : null
    if (input) input.text = ""
  }

  // Typing starts the search: the first character opens the line and goes
  // in.
  function startSearch(character) {
    if (!root.ready) return
    var input = panel.loadedContent ? panel.loadedContent.searchInput : null
    if (!input) return
    input.forceActiveFocus()
    input.text = root.filterText + character
    root.filterText = input.text
    root.cursorIndex = 0
  }

  // ---- cursor ------------------------------------------------------------

  function moveCursor(delta) {
    var count = root.visibleAccounts.length
    if (count === 0) return
    root.cursorIndex = Math.max(0, Math.min(count - 1, root.cursorIndex + delta))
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
    if (root.view === "form") {
      root.submitForm()
      return
    }
    if (!root.ready) {
      root.runSetupAction()
      return
    }
    var account = root.visibleAccounts[root.cursorIndex]
    if (account) root.copyAccount(account.id)
  }

  // ---- the codes ---------------------------------------------------------

  // The helper answers with the seconds a code has left; the panel counts
  // them down from there.
  function secondsLeft(account) {
    if (!account) return 0
    var elapsed = Math.floor((root.nowMs - root.accountsAt) / 1000)
    var left = Number(account.expiresIn || 0) - elapsed
    return left > 0 ? left : 0
  }

  function copyAccount(id) {
    var account = root.accountFor(id)
    if (!account || !account.code) return
    root.copyToClipboard(account.code)
    root.copiedValue = account.code
    clearTimer.restart()
    // The code is in the clipboard now; the panel has done its job.
    root.close()
  }

  function accountFor(id) {
    for (var i = 0; i < root.bridge.accounts.length; i++) {
      if (root.bridge.accounts[i] && root.bridge.accounts[i].id === id) return root.bridge.accounts[i]
    }
    return null
  }

  // ---- the form ----------------------------------------------------------

  function openForm(account) {
    root.formMode = account ? "edit" : "add"
    root.editingId = account ? account.id : ""
    root.formName = account ? account.name : ""
    root.formUsername = account ? account.username : ""
    // The key stays in the vault: the field is empty unless a new one is
    // typed in.
    root.formSecret = ""
    root.formNotes = ""
    root.formError = ""
    root.view = "form"
    root.cursorActive = false
    Qt.callLater(root.focusFirstField)
  }

  function closeForm() {
    root.view = ""
    root.resetForm()
    root.cursorActive = true
    Qt.callLater(root.focusSearch)
  }

  function resetForm() {
    root.formMode = "add"
    root.editingId = ""
    root.formName = ""
    root.formUsername = ""
    root.formSecret = ""
    root.formNotes = ""
    root.formError = ""
  }

  function focusFirstField() {
    var form = panel.loadedContent ? panel.loadedContent.form : null
    if (form && form.focusName) form.focusName()
  }

  function focusSearch() {
    var input = panel.loadedContent ? panel.loadedContent.searchInput : null
    if (input) input.forceActiveFocus()
  }

  function submitForm() {
    if (root.formMode === "edit") {
      var fields = {
        name: root.formName,
        username: root.formUsername,
        notes: root.formNotes
      }
      if (root.formSecret !== "") fields.secret = root.formSecret
      root.bridge.edit(root.editingId, fields)
    } else {
      if (root.formSecret === "") {
        root.formError = strings.t("form.secretRequired")
        return
      }
      root.bridge.add({
        name: root.formName,
        username: root.formUsername,
        secret: root.formSecret,
        notes: root.formNotes
      })
    }
    root.view = ""
    root.resetForm()
  }

  // The QR code on the screen: the screen freezes, the user drags over the
  // code, and the decoded link comes straight to the widget.
  //
  // Omarchy's own capture command would put the link in the clipboard,
  // which leaves a secret behind and could hand over a link from an earlier
  // scan. This runs the same steps and prints the link instead.
  readonly property string captureScript: [
    "sel=''; tmp=$(mktemp); hp=''; sp=''",
    "cleanup() { [ -n \"$hp\" ] && kill \"$hp\" 2>/dev/null; [ -n \"$sp\" ] && kill \"$sp\" 2>/dev/null; rm -f \"$tmp\"; }",
    "trap cleanup EXIT INT TERM",
    "hyprpicker -r -z >/dev/null 2>&1 & hp=$!",
    "sleep .1",
    "slurp >\"$tmp\" 2>/dev/null & sp=$!",
    "wait \"$sp\"",
    "sel=$(cat \"$tmp\")",
    "[ -z \"$sel\" ] && exit 1",
    "grim -g \"$sel\" - 2>/dev/null | zbarimg -q --raw -Sdisable -Sqrcode.enable - 2>/dev/null"
  ].join("; ")

  property bool scanning: false

  function scanQrCode() {
    if (root.scanning) return
    root.scanning = true
    root.formError = ""
    scanProc.command = ["sh", "-c", root.captureScript]
    scanProc.running = true
  }

  // A scan that is never finished must not leave the panel saying it is
  // scanning forever.
  Timer {
    id: scanTimeout
    interval: 90000
    repeat: false
    onTriggered: {
      if (root.scanning) {
        scanProc.running = false
        root.scanning = false
        root.formError = strings.t("form.scanFailed")
      }
    }
  }

  function handleScannedCode(raw) {
    var uri = String(raw || "").trim()
    root.scanning = false
    scanTimeout.stop()
    // Only an otpauth URI is ever handed over.
    if (uri.indexOf("otpauth://") !== 0 || uri.length > 4096 || uri.indexOf("\n") !== -1) {
      root.formError = strings.t("form.notAnOtpLink")
      return
    }
    // A scanned code fills the form, where it can be read and corrected
    // before it is added.
    var parsed = Model.parseOtpAuthUri(uri)
    if (!parsed) {
      root.formError = strings.t("form.notAnOtpLink")
      return
    }
    root.formMode = "add"
    root.editingId = ""
    root.formName = parsed.issuer || parsed.account
    root.formUsername = parsed.account
    root.formSecret = parsed.secret
    root.formNotes = ""
    root.formError = ""
  }

  Process {
    id: scanProc
    onStarted: scanTimeout.restart()
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.handleScannedCode(text)
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("bitwarden", message)
      }
    }
  }

  // ---- setup actions -----------------------------------------------------

  // What is missing before the widget can show anything: the CLI, or a
  // session. Each one opens a floating terminal, where the password prompt
  // and the login prompt have somewhere to go.
  readonly property var setupAction: {
    if (root.bridge.status === "no-cli") {
      return {
        id: "install",
        label: strings.t("action.install"),
        terminal: "npm install -g @bitwarden/cli"
      }
    }
    if (root.bridge.status === "logged-out") {
      return {
        id: "login",
        label: strings.t("action.login"),
        terminal: "bw login"
      }
    }
    return null
  }

  function runSetupAction() {
    var action = root.setupAction
    if (!action) return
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
        if (message !== "") console.warn("bitwarden", message)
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
        if (message !== "") console.warn("bitwarden", message)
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
    interval: Math.max(0, Number(root.setting("clearClipboardAfter", 30))) * 1000
    repeat: false
    onTriggered: root.clearCopiedValue()
  }

  // ---- helpers -----------------------------------------------------------

  function secondsLabel(account) {
    var left = root.secondsLeft(account)
    return strings.t("panel.seconds").arg(Commons.I18n.formatNumber(left))
  }

  // The title and the hint of the empty state, which is also where the
  // widget explains itself when it cannot work yet.
  function stateTitle() {
    if (root.bridge.status === "no-cli") return strings.t("panel.noCli")
    if (root.bridge.status === "logged-out") return strings.t("panel.loggedOut")
    if (root.bridge.status === "error") return strings.t("panel.error")
    if (root.bridge.status === "locked") return strings.t("panel.locked")
    if (root.bridge.busy) return strings.t("panel.loading")
    if (root.filterText !== "") return strings.t("panel.noMatches").arg(root.filterText)
    return strings.t("panel.empty")
  }

  function stateHint() {
    if (root.bridge.status === "no-cli") return strings.t("panel.noCliHint")
    if (root.bridge.status === "logged-out") return strings.t("panel.loggedOutHint")
    if (root.bridge.status === "error") return root.bridge.errorText !== "" ? root.bridge.errorText : strings.t("panel.retryHint")
    if (root.bridge.status === "locked") return strings.t("panel.lockedHint")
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
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)
    // The keyboard goes to the password field while the vault is locked, and
    // to the panel itself otherwise: typing then starts the search.
    focusTarget: panel.loadedContent
      ? (root.bridge.status === "locked" ? panel.loadedContent.unlockInput : panel.loadedContent)
      : null

    content: Component {
      Item {
        id: contentRoot
        property alias listView: accountList
        property alias searchInput: searchInput
        property alias form: formColumn
        property alias unlockInput: passwordInput

        anchors.fill: parent
        focus: true
        implicitHeight: root.view === "form" ? formArea.implicitHeight : listColumn.implicitHeight

        // Every key comes here first, because the search line forwards them.
        // The ones this takes are the navigation keys; the rest are typed
        // into the search.
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          // Ctrl-j and Ctrl-k walk the list without disturbing the search.
          if (event.modifiers & Qt.ControlModifier) {
            if (event.key === Qt.Key_J) { root.moveCursor(1); event.accepted = true; return }
            if (event.key === Qt.Key_K) { root.moveCursor(-1); event.accepted = true; return }
            if (event.key === Qt.Key_N) {
              if (root.view !== "form") root.openForm(null)
              event.accepted = true
              return
            }
            if (event.key === Qt.Key_E) {
              var account = root.visibleAccounts[root.cursorIndex]
              if (account) root.openForm(account)
              event.accepted = true
              return
            }
            if (event.key === Qt.Key_X) {
              var target = root.visibleAccounts[root.cursorIndex]
              if (target) {
                root.pendingDeleteId = target.id
                root.pendingDeleteName = target.name
              }
              event.accepted = true
              return
            }
          }
          if (event.key === Qt.Key_Up) { root.moveCursor(-1); event.accepted = true; return }
          if (event.key === Qt.Key_Down) { root.moveCursor(1); event.accepted = true; return }
          if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { root.activateSelected(); event.accepted = true; return }
          if (event.key === Qt.Key_Escape) {
            // In the form, Escape goes back to the list; in the list it
            // clears the search, and closes the panel when there is none.
            if (root.view === "form") root.closeForm()
            else if (root.filterText !== "") root.clearSearch()
            else root.close()
            event.accepted = true
            return
          }
          // A printable character starts the search.
          if (!(event.modifiers & (Qt.AltModifier | Qt.ControlModifier | Qt.MetaModifier)) &&
              event.text && event.text.length === 1 && root.ready && root.view !== "form") {
            root.startSearch(event.text)
            event.accepted = true
            return
          }
        }

        // ---------- the list ----------
        Column {
          id: listColumn
          anchors.left: parent.left
          anchors.right: parent.right
          visible: root.view !== "form"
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

          // ---------- the unlock ----------
          Column {
            width: parent.width
            spacing: Style.space(8)
            visible: root.bridge.status === "locked"

            FieldLabel { text: strings.t("panel.masterPassword") }
            FormField {
              id: passwordInput
              password: true
              placeholderText: strings.t("panel.masterPasswordPlaceholder")
              text: root.unlockPassword
              onTextChanged: root.unlockPassword = text
              onAccepted: {
                root.bridge.unlock(root.unlockPassword)
                root.unlockPassword = ""
                text = ""
              }
            }

            Text {
              width: parent.width
              visible: root.bridge.errorText !== ""
              textFormat: Text.PlainText
              text: root.bridge.errorText
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }

          // ---------- add a code ----------
          // The first row of the list: the form that adds a code.
          CursorSurface {
            id: addRow
            width: parent.width
            height: Style.space(34)
            visible: root.ready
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
                text: "ctrl-n"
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
              onClicked: root.openForm(null)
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
            visible: root.ready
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
              visible: root.visibleAccounts.length === 0 && root.bridge.status !== "locked"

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

              // The step that gets the widget working.
              Item {
                width: parent.width
                height: Style.space(26)
                visible: root.setupAction !== null

                Rectangle {
                  anchors.fill: parent
                  radius: Style.cornerRadius
                  color: root.cursorActive ? Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12) : "transparent"
                }

                Text {
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: (root.cursorActive ? "▸ " : "  ") + (root.setupAction ? root.setupAction.label : "")
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  font.bold: root.cursorActive
                  elide: Text.ElideRight
                }

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.runSetupAction()
                }
              }
            }
          }

          // ---------- shortcuts ----------
          Text {
            width: parent.width
            visible: root.ready
            textFormat: Text.PlainText
            text: strings.t("panel.hint")
            color: Qt.darker(root.foreground, 1.9)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
          }
        }

        // ---------- the form ----------
        Item {
          id: formArea
          anchors.left: parent.left
          anchors.right: parent.right
          visible: root.view === "form"
          implicitHeight: formFlick.implicitHeight + formFooter.implicitHeight + Style.space(10)

          Flickable {
            id: formFlick
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            clip: true
            contentWidth: width
            contentHeight: formColumn.implicitHeight
            // The form is short: it grows to whatever it needs, and only
            // scrolls when the screen is too small for it.
            implicitHeight: formColumn.implicitHeight
            boundsBehavior: Flickable.StopAtBounds

            Column {
              id: formColumn
              width: formFlick.width
              spacing: Style.space(8)

              function focusName() {
                if (nameField) nameField.forceActiveFocus()
              }

              // ---------- header ----------
              RowLayout {
                width: parent.width
                spacing: Style.space(8)

                PanelActionButton {
                  iconText: "\u{F004D}"
                  tooltipText: strings.t("form.back")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  focusable: true
                  onClicked: root.closeForm()
                }

                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: root.formMode === "edit" ? strings.t("form.editTitle") : strings.t("form.title")
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                  elide: Text.ElideRight
                }

                // The QR code on the screen: Omarchy decodes it, and the
                // form fills itself in.
                PanelActionButton {
                  iconText: "\u{F0331}"
                  tooltipText: strings.t("form.scanQr")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  focusable: true
                  enabled: !root.scanning
                  visible: root.formMode === "add"
                  onClicked: root.scanQrCode()
                }
              }

              Text {
                width: parent.width
                textFormat: Text.PlainText
                visible: root.scanning
                text: strings.t("form.scanning")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              // ---------- name ----------
              FieldLabel { text: strings.t("form.name") }
              FormField {
                id: nameField
                placeholderText: strings.t("form.namePlaceholder")
                text: root.formName
                onTextChanged: root.formName = text
                onAccepted: usernameField.forceActiveFocus()
              }

              // ---------- username ----------
              FieldLabel { text: strings.t("form.username") }
              FormField {
                id: usernameField
                placeholderText: strings.t("form.usernamePlaceholder")
                text: root.formUsername
                onTextChanged: root.formUsername = text
                onAccepted: secretField.forceActiveFocus()
              }

              // ---------- secret ----------
              FieldLabel { text: strings.t("form.secret") }
              FormField {
                id: secretField
                password: true
                placeholderText: strings.t("form.secretPlaceholder")
                text: root.formSecret
                onTextChanged: root.formSecret = text
                onAccepted: root.submitForm()
              }

              // ---------- notes ----------
              FieldLabel { text: strings.t("form.notes") }
              FormField {
                id: notesField
                placeholderText: strings.t("form.notesPlaceholder")
                text: root.formNotes
                onTextChanged: root.formNotes = text
                onAccepted: root.submitForm()
              }

              // ---------- error ----------
              Text {
                width: parent.width
                visible: root.formError !== ""
                textFormat: Text.PlainText
                text: root.formError
                color: root.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }
            }
          }

          // ---------- footer ----------
          Column {
            id: formFooter
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            spacing: Style.space(8)

            PanelSeparator {
              foreground: root.foreground
            }

            Item {
              width: parent.width
              implicitHeight: footerButtons.implicitHeight

              Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: strings.t("form.hint")
                color: Qt.darker(root.foreground, 1.9)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Row {
                id: footerButtons
                anchors.right: parent.right
                spacing: Style.space(8)

                Button {
                  text: strings.t("form.cancel")
                  focusable: true
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.closeForm()
                }

                Button {
                  text: root.formMode === "edit" ? strings.t("form.save") : strings.t("form.add")
                  focusable: true
                  bordered: true
                  selected: true
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.submitForm()
                }
              }
            }
          }
        }

        // ---------- the delete that waits for a yes ----------
        ConfirmDialog {
          id: deleteConfirm
          anchors.fill: parent
          opened: root.pendingDeleteId !== ""
          z: 10
          message: strings.t("form.deleteConfirm").arg(root.pendingDeleteName)
          confirmText: strings.t("form.delete")
          cancelText: strings.t("form.cancel")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onCanceled: root.pendingDeleteId = ""
          onConfirmed: {
            root.bridge.remove(root.pendingDeleteId)
            root.pendingDeleteId = ""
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
    onTriggered: {
      root.nowMs = Date.now()
      // A code that ran out is asked for again straight away, so the panel
      // never sits on an expired code.
      if (root.ready && root.visibleAccounts.length > 0) {
        var expired = false
        for (var i = 0; i < root.visibleAccounts.length; i++) {
          if (root.secondsLeft(root.visibleAccounts[i]) <= 0) { expired = true; break }
        }
        if (expired) root.bridge.refresh()
      }
    }
  }

  // The list is fetched again every so often, so a change made in another
  // client shows up.
  Timer {
    interval: 60000
    repeat: true
    running: root.opened
    onTriggered: root.bridge.refresh()
  }

  // A small caps label above a form field.
  component FieldLabel: Text {
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    font.letterSpacing: 1.0
    topPadding: Style.space(2)
  }

  // The kit's text field, so the form looks like the rest of the shell.
  component FormField: TextField {
    width: parent ? parent.width : implicitWidth
    foreground: root.foreground
    font.pixelSize: Style.font.bodySmall
    activeFocusOnTab: true
    Keys.onEscapePressed: root.closeForm()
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
    readonly property bool selected: root.cursorActive && root.cursorIndex === index
    readonly property int secondsLeft: root.secondsLeft(account)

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
        text: row.account.name
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        font.bold: true
        elide: Text.ElideRight
      }

      Text {
        width: parent.width
        visible: row.account.username !== ""
        textFormat: Text.PlainText
        text: row.account.username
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
        text: row.account.code || "······"
        color: row.account.code ? root.foreground : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
        Layout.alignment: Qt.AlignRight
        horizontalAlignment: Text.AlignRight
        renderType: Text.NativeRendering
      }

      Text {
        textFormat: Text.PlainText
        text: row.account.code ? root.secondsLabel(row.account) : ""
        color: row.secondsLeft <= 5 && row.account.code ? root.urgent : root.dim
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
      width: parent.width * (row.account.code ? root.secondsLeft(row.account) / 30 : 0)
      color: row.secondsLeft <= 5 && row.account.code ? root.urgent : root.foreground
      opacity: row.account.code ? 0.5 : 0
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
