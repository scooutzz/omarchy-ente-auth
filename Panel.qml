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
//
// Adding a code is the app's job, not the CLI's: the panel hands the app an
// otpauth:// link, and the app imports it into the vault.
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

  // "" is the list of accounts, "add" is the form that adds one.
  property string view: ""

  property string filterText: ""
  property int cursorIndex: 0
  property bool cursorActive: false
  property string copiedValue: ""
  property double nowMs: Date.now()
  property bool scanning: false

  // ---- the form ----------------------------------------------------------

  property string formIssuer: ""
  property string formAccount: ""
  property string formSecret: ""
  property string formType: "totp"
  property string formAlgorithm: "SHA1"
  property string formDigits: "6"
  property string formPeriod: "30"
  property string formError: ""
  property bool formAdvanced: false

  // The code the form is changing, empty while it is adding one.
  property string editingId: ""

  // The code the panel is asking about, empty while it asks nothing.
  property string confirmDeleteId: ""
  // The name the confirmation shows, so the answer is about a code and not
  // about a list of them.
  property string confirmDeleteName: ""
  // Whether the confirmation takes an answer yet. A second click of a double
  // click must not delete a code.
  property bool confirmReady: false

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
      root.view = ""
      root.resetForm()
      root.clearSearch()
      root.bridge.start()
    } else {
      root.bridge.stop()
      root.cursorActive = false
      // Nothing of the form survives the closing: the next visit starts
      // from an empty form and the list.
      root.resetForm()
    }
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

  // The search line is cleared when the panel opens: a filter left over from
  // the last visit would hide accounts for no reason.
  function clearSearch() {
    root.filterText = ""
    var input = panel.loadedContent ? panel.loadedContent.searchInput : null
    if (input) input.text = ""
  }

  // ---- cursor ------------------------------------------------------------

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
    // The add row opens the form.
    if (root.cursorIndex < 0) {
      root.openForm()
      return
    }
    var account = root.visibleAccounts[root.cursorIndex]
    if (account) root.copyAccount(account.id)
  }

  // The account under the cursor, or nothing when the cursor is on the add
  // row or on the setup steps.
  function selectedAccount() {
    if (root.showingSetup) return null
    if (root.cursorIndex < 0) return null
    return root.visibleAccounts[root.cursorIndex] || null
  }

  function editSelected() {
    var account = root.selectedAccount()
    if (account) root.openEdit(String(account.id))
  }

  // Deleting takes two presses, exactly like the button on the row: the
  // first one arms the code under the cursor, the second one deletes it.
  function deleteSelected() {
    var account = root.selectedAccount()
    if (account) root.requestDelete(String(account.id))
  }

  // ---- the form ----------------------------------------------------------

  function openForm() {
    root.editingId = ""
    root.view = "add"
    root.formError = ""
    root.cursorActive = false
    Qt.callLater(root.focusFirstField)
  }

  // The form, filled with a code that is already in the vault.
  function openEdit(id) {
    if (root.bridge.cliPath === "" || showProc.running) return
    root.editingId = id
    root.view = "add"
    root.formError = ""
    root.cursorActive = false
    root.cancelDelete()
    showProc.command = [root.bridge.cliPath, "show", id]
    showProc.running = true
  }

  // Deleting a code cannot be undone, so the panel asks first.
  function requestDelete(id) {
    if (id === "") return
    var account = null
    for (var i = 0; i < root.bridge.accounts.length; i++) {
      var candidate = root.bridge.accounts[i]
      if (candidate && String(candidate.id) === id) { account = candidate; break }
    }
    if (!account) return

    root.confirmDeleteId = id
    root.confirmDeleteName = Model.cleanText(account.label || account.name, 60)
    root.confirmReady = false
    confirmGuard.restart()
  }

  function cancelDelete() {
    root.confirmDeleteId = ""
    root.confirmDeleteName = ""
    root.confirmReady = false
    confirmGuard.stop()
  }

  function confirmDelete() {
    // A double click must not answer the question it just asked.
    if (!root.confirmReady) return
    var id = root.confirmDeleteId
    root.cancelDelete()
    if (root.bridge.cliPath === "" || deleteProc.running) return
    deleteProc.command = [root.bridge.cliPath, "delete", id]
    deleteProc.running = true
  }

  function closeForm() {
    root.view = ""
    root.formError = ""
    root.cursorActive = true
    // The focus has to go back to the search line, or the keys would land
    // in a field that is not on screen any more.
    Qt.callLater(root.focusSearch)
  }

  // An empty form, and the list as the view: where the panel starts, and
  // where it comes back to when it closes.
  function resetForm() {
    root.view = ""
    root.scanning = false
    root.editingId = ""
    root.confirmDeleteId = ""
    root.confirmDeleteName = ""
    root.confirmReady = false
    root.formIssuer = ""
    root.formAccount = ""
    root.formSecret = ""
    root.formType = "totp"
    root.formAlgorithm = "SHA1"
    root.formDigits = "6"
    root.formPeriod = "30"
    root.formError = ""
    root.formAdvanced = false
  }

  function focusSearch() {
    if (!root.showSearch) return
    var input = panel.loadedContent ? panel.loadedContent.searchInput : null
    if (input) input.forceActiveFocus()
  }

  function focusFirstField() {
    var field = panel.loadedContent ? panel.loadedContent.issuerInput : null
    if (field) field.forceActiveFocus()
  }

  // The link the client adds to the vault. Nothing is handed over without a
  // secret.
  function buildUri() {
    var uri = Model.buildOtpAuthUri({
      issuer: root.formIssuer,
      account: root.formAccount,
      secret: root.formSecret,
      type: root.formType,
      algorithm: root.formAlgorithm,
      digits: root.formDigits,
      period: root.formPeriod
    })
    if (uri === "") {
      root.formError = strings.t("form.secretRequired")
      return ""
    }
    root.formError = ""
    return uri
  }

  function submitForm() {
    var uri = root.buildUri()
    if (uri === "") return
    // The client writes the code to the server and brings its cache up to
    // date, so the list follows as soon as it answers.
    addProc.command = root.editingId !== ""
      ? [root.bridge.cliPath, "edit", root.editingId, uri]
      : [root.bridge.cliPath, "add", uri]
    addProc.running = true
    root.closeForm()
  }

  // Something the client refused: it says why.
  function notifyFailure(title, detail, fallback) {
    notifyProc.command = [
      "omarchy-notification-send", "-g", "󰐲", "-u", "critical",
      title, Model.cleanText(detail, 160) || fallback
    ]
    notifyProc.running = true
  }

  // ---- add a code -------------------------------------------------------

  // The QR code on the screen: the screen freezes, the user drags over the
  // code, and the decoded link comes straight to the widget.
  //
  // Omarchy's own capture command would put the link in the clipboard,
  // which leaves a secret behind and could hand over a link from an earlier
  // scan when the selection is cancelled. This runs the same steps and
  // prints the link instead.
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
    root.fillFormFromUri(uri)
  }

  // A scanned code fills the form, where it can be read and corrected
  // before it is added.
  function fillFormFromUri(uri) {
    var parsed = null
    // A link that is not well formed must not take the panel down with it.
    try {
      parsed = Model.parseOtpAuthUri(uri)
    } catch (e) {
      parsed = null
    }
    if (!parsed) {
      root.formError = strings.t("form.notAnOtpLink")
      return
    }
    root.formType = parsed.type
    root.formIssuer = parsed.issuer
    root.formAccount = parsed.account
    root.formSecret = parsed.secret
    root.formAlgorithm = parsed.algorithm
    root.formDigits = parsed.digits
    root.formPeriod = parsed.period
    root.formError = ""
  }

  Process {
    id: scanProc
    onStarted: scanTimeout.restart()
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.handleScannedCode(text)
    }
    onExited: function(exitCode) {
      scanTimeout.stop()
      if (exitCode !== 0) {
        root.scanning = false
        root.formError = strings.t("form.scanFailed")
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
      }
    }
  }

  // Adds or changes a code. The client answers on its own, so the list is
  // read again the moment it does.
  Process {
    id: addProc

    property string failure: ""

    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
        addProc.failure = message
      }
    }

    onExited: function(exitCode) {
      var editing = root.editingId !== ""
      if (exitCode === 0) {
        root.bridge.refreshList()
        root.bridge.requestCodes(true)
      } else if (editing) {
        root.notifyFailure(strings.t("panel.notEdited"), addProc.failure, strings.t("panel.notAddedHint"))
      } else {
        root.notifyFailure(strings.t("panel.notAdded"), addProc.failure, strings.t("panel.notAddedHint"))
      }
      addProc.failure = ""
      root.editingId = ""
    }
  }

  // Reads the link of a code, so that the form can be filled with it.
  Process {
    id: showProc

    property string failure: ""

    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.fillFormFromUri(String(text || "").trim())
    }

    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
        showProc.failure = message
      }
    }

    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.formError = Model.cleanText(showProc.failure, 160) || strings.t("form.notLoaded")
      }
      showProc.failure = ""
    }
  }

  // Removes a code.
  Process {
    id: deleteProc

    property string failure: ""

    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("ente-auth", message)
        deleteProc.failure = message
      }
    }

    onExited: function(exitCode) {
      if (exitCode === 0) {
        root.bridge.refreshList()
      } else {
        root.notifyFailure(strings.t("panel.notRemoved"), deleteProc.failure, strings.t("panel.notAddedHint"))
      }
      deleteProc.failure = ""
    }
  }

  // The confirmation starts refusing answers, so the second click of a double
  // click cannot delete the code.
  Timer {
    id: confirmGuard
    interval: 250
    repeat: false
    onTriggered: root.confirmReady = true
  }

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
      actions.push({
        id: "login",
        label: strings.t("action.login"),
        // The CLI that was found is the one that signs in.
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
    // The search line takes the focus, so typing filters right away. In the
    // form the first field takes it, so the typing goes into the form.
    focusTarget: panel.loadedContent
      ? (root.view === "add"
        ? panel.loadedContent.issuerInput
        : (root.showSearch ? panel.loadedContent.searchInput : panel.loadedContent))
      : null
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: Component {
      Item {
        id: contentRoot
        property alias listView: accountList
        property alias searchInput: searchInput
        property alias issuerInput: issuerField

        anchors.fill: parent
        // The form is the field column and the footer under it; the list is
        // its own column.
        implicitHeight: root.view === "add" ? formArea.implicitHeight : listColumn.implicitHeight

        // Every key comes here first, because the search line forwards them.
        // The ones this takes are the navigation keys; the rest are typed
        // into the search.
        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          // The confirmation takes every key while it is open, so nothing
          // reaches the list behind it.
          if (root.confirmDeleteId !== "") {
            deleteConfirm.handleKey(event)
            event.accepted = true
            return
          }
          // Ctrl-n opens the form that adds a code; ctrl-e and ctrl-d work on
          // the code under the cursor.
          if (event.modifiers & Qt.ControlModifier) {
            if (event.key === Qt.Key_N) {
              if (root.view !== "add") root.openForm()
              event.accepted = true
              return
            }
            if (event.key === Qt.Key_E) {
              if (root.view !== "add") root.editSelected()
              event.accepted = true
              return
            }
            if (event.key === Qt.Key_D) {
              if (root.view !== "add") root.deleteSelected()
              event.accepted = true
              return
            }
            if (event.key === Qt.Key_J) { root.moveCursor(1); event.accepted = true; return }
            if (event.key === Qt.Key_K) { root.moveCursor(-1); event.accepted = true; return }
          }
          if (event.key === Qt.Key_Up) { root.moveCursor(-1); event.accepted = true; return }
          if (event.key === Qt.Key_Down) { root.moveCursor(1); event.accepted = true; return }
          if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { root.activateSelected(); event.accepted = true; return }
          if (event.key === Qt.Key_Escape) {
            // In the form, Escape goes back to the list; in the list it
            // closes the panel.
            if (root.view === "add") root.closeForm()
            else root.close()
            event.accepted = true
            return
          }
        }

        // ---------- the list ----------
        Column {
          id: listColumn
          anchors.left: parent.left
          anchors.right: parent.right
          visible: root.view !== "add"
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

          // ---------- add a code ----------
          // The first row of the list: the form that adds a code.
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
              onClicked: root.openForm()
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

        // ---------- the form ----------
        Item {
          id: formArea
          anchors.left: parent.left
          anchors.right: parent.right
          visible: root.view === "add"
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
                  text: root.editingId !== "" ? strings.t("form.editTitle") : strings.t("form.title")
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                  elide: Text.ElideRight
                }

                // The QR code on the screen: Omarchy decodes it, and the
                // form fills itself in. A code that is already in the vault
                // has nothing to scan.
                PanelActionButton {
                  iconText: "\u{F0331}"
                  tooltipText: strings.t("form.scanQr")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  focusable: true
                  visible: root.editingId === ""
                  enabled: !root.scanning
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

              // ---------- type ----------
              FieldLabel { text: strings.t("form.type") }
              Row {
                width: parent.width
                spacing: Style.space(6)

                Repeater {
                  model: ["totp", "hotp", "steam"]

                  Button {
                    required property var modelData
                    width: (parent.width - parent.spacing * 2) / 3
                    text: modelData.toUpperCase()
                    fontSize: Style.font.bodySmall
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    horizontalPadding: Style.spacing.controlPaddingX
                    verticalPadding: Style.spacing.controlPaddingY
                    bordered: true
                    active: root.formType === modelData
                    onClicked: root.formType = modelData
                  }
                }
              }

              // ---------- issuer ----------
              FieldLabel { text: strings.t("form.issuer") }
              FormField {
                id: issuerField
                placeholderText: strings.t("form.issuerPlaceholder")
                text: root.formIssuer
                onTextChanged: root.formIssuer = text
                onAccepted: accountField.forceActiveFocus()
              }

              // ---------- account ----------
              FieldLabel { text: strings.t("form.account") }
              FormField {
                id: accountField
                placeholderText: strings.t("form.accountPlaceholder")
                text: root.formAccount
                onTextChanged: root.formAccount = text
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

              // ---------- the rest, rarely needed ----------
              // The algorithm, the digits and the period are almost always
              // the defaults, so they stay out of the way until they are
              // asked for.
              CursorSurface {
                id: advancedToggle
                width: parent.width
                implicitHeight: advancedLabel.implicitHeight
                visible: root.formType === "totp"
                activeFocusOnTab: true
                foreground: root.foreground
                accent: root.accent

                Text {
                  id: advancedLabel
                  textFormat: Text.PlainText
                  text: (root.formAdvanced ? "▾ " : "▸ ") + strings.t("form.advanced")
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  font.letterSpacing: 1.0
                  topPadding: Style.space(2)
                  leftPadding: Style.space(4)
                }

                Keys.onReturnPressed: root.formAdvanced = !root.formAdvanced
                Keys.onEnterPressed: root.formAdvanced = !root.formAdvanced
                Keys.onSpacePressed: root.formAdvanced = !root.formAdvanced

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.formAdvanced = !root.formAdvanced
                }
              }

              Column {
                width: parent.width
                spacing: Style.space(8)
                visible: root.formAdvanced && root.formType === "totp"

                FieldLabel { text: strings.t("form.algorithm") }
                Row {
                  width: parent.width
                  spacing: Style.space(6)

                  Repeater {
                    model: ["SHA1", "SHA256", "SHA512"]

                    Button {
                      required property var modelData
                      width: (parent.width - parent.spacing * 2) / 3
                      text: modelData
                      fontSize: Style.font.bodySmall
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      horizontalPadding: Style.spacing.controlPaddingX
                      verticalPadding: Style.spacing.controlPaddingY
                      bordered: true
                      active: root.formAlgorithm === modelData
                      onClicked: root.formAlgorithm = modelData
                    }
                  }
                }

                FieldLabel { text: strings.t("form.digits") }
                Row {
                  width: parent.width
                  spacing: Style.space(6)

                  Repeater {
                    model: ["6", "8"]

                    Button {
                      required property var modelData
                      width: (parent.width - parent.spacing) / 2
                      text: modelData
                      fontSize: Style.font.bodySmall
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      horizontalPadding: Style.spacing.controlPaddingX
                      verticalPadding: Style.spacing.controlPaddingY
                      bordered: true
                      active: root.formDigits === modelData
                      onClicked: root.formDigits = modelData
                    }
                  }
                }

                FieldLabel { text: strings.t("form.period") }
                FormField {
                  id: periodField
                  placeholderText: "30"
                  text: root.formPeriod
                  validator: IntValidator { bottom: 10; top: 300 }
                  onTextChanged: root.formPeriod = text
                  onAccepted: root.submitForm()
                }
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
                  text: root.editingId !== "" ? strings.t("form.save") : strings.t("form.add")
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

        // ---------- the confirmation ----------
        // Deleting a code cannot be undone, so the panel asks first, and
        // names the code it is asking about.
        ConfirmDialog {
          id: deleteConfirm
          anchors.fill: parent
          opened: root.confirmDeleteId !== ""
          message: strings.t("confirm.deleteMessage").arg(root.confirmDeleteName)
            + "\n" + strings.t("confirm.cannotUndo")
          cancelText: strings.t("form.cancel")
          confirmText: strings.t("row.delete")
          fontFamily: root.fontFamily
          onCanceled: root.cancelDelete()
          onConfirmed: root.confirmDelete()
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

    // What can be done with a code: change it, or remove it. They sit above
    // the row, so a click on them does not copy the code.
    Row {
      id: rowActions
      anchors.right: codeBlock.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)
      // Quieter on the rows the pointer is not on, so a list of codes stays
      // a list of codes.
      opacity: row.selected ? 1 : 0.55

      PanelActionButton {
        iconText: "\u{F03EB}"
        tooltipText: strings.t("row.edit")
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: root.openEdit(String(row.account.id))
      }

      // Deleting a code cannot be undone, so the panel asks first.
      PanelActionButton {
        iconText: "\u{F0A7A}"
        tooltipText: strings.t("row.delete")
        foreground: root.foreground
        // The kit paints a destructive action red when the pointer is on it.
        hoverColor: root.urgent
        fontFamily: root.fontFamily
        onClicked: root.requestDelete(String(row.account.id))
      }
    }
  }
}
