import QtQuick
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The bar button for Ente Auth.
//
// The widget is an icon only: the codes live in the panel, and the bar keeps
// them out of sight until they are asked for.
BarWidget {
  id: root
  moduleName: "enteauth.bar"

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // Shape contract for shell.summon/hide/toggle routing: the bar looks a
  // panel widget up by these three.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false

  function open() {
    if (panelLoader.item) panelLoader.item.open()
  }

  function close() {
    if (panelLoader.item) panelLoader.item.close()
  }

  function togglePanel() {
    if (panelLoader.item) panelLoader.item.toggle()
  }

  function copyIndex(index) {
    if (panelLoader.item && panelLoader.item.copyIndex) panelLoader.item.copyIndex(index)
  }

  // Starts the QR scan that adds a code to the Ente Auth app.
  function add() {
    if (panelLoader.item && panelLoader.item.addCode) panelLoader.item.addCode()
  }

  function addFromClipboard() {
    panelLoader.item.addFromClipboard()
  }

  // The panel knows whether the widget is ready to work; the bar shows that
  // in the icon, so a missing CLI or a missing session is noticed without
  // opening the panel.
  readonly property string status: panelLoader.item && panelLoader.item.bridge
    ? panelLoader.item.bridge.status
    : "unknown"
  readonly property bool needsSetup: status === "no-cli" || status === "signed-out"

  // Forwarded so this widget can stand in for the panel as the bar's popout
  // identity.
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  ShellIpc {
    target: "enteauth.bar"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function refresh(): void { root.broadcast("refresh") }
    function copy(index: int): void { root.copyIndex(index) }
    function add(): void { root.add() }
    function addFromClipboard(): void { root.addFromClipboard() }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // oct-key
    text: "\uF43D"
    // The icon lights up while the widget still needs something from the
    // user: the CLI is missing, or there is no session yet.
    active: root.needsSetup
    tooltipText: strings.t("bar.tooltip")
    onPressed: function(b) { root.togglePanel() }
  }
}
