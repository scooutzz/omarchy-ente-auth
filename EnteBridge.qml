import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// Talks to the Ente client.
//
// The client is the only thing that ever holds the account secrets: it
// decrypts them and hands back a finished code. Nothing here reads a secret,
// and no code is ever written to disk.
//
// Code reads prefer the client's own cache, so a missing network leaves the
// panel with codes instead of emptying it.
//
// This is an Item rather than a plain QtObject only because the processes
// and timers below are its children: a QtObject has no default property to
// hold them. It draws nothing.
Item {
  id: root
  visible: false

  // ---- configuration -----------------------------------------------------

  // An explicit path to the client, taken from the widget's settings. Empty
  // means "find it on PATH".
  property string configuredPath: ""

  // How often the codes are refreshed while the panel is open. A TOTP period
  // is 30 seconds by default, so a shorter interval is wasted work and a
  // much longer one shows a code that has already expired.
  property int refreshSeconds: 25

  // Whether the bridge does any work at all. The panel turns this on when it
  // opens and off when it closes, so a closed panel costs nothing.
  property bool active: false

  // ---- state -------------------------------------------------------------

  // The client of this plugin: it reads and writes the vault.
  property string cliPath: ""
  property bool cliResolved: false
  // The official Ente CLI: it is used for one thing, signing in.
  property string entePath: ""
  property bool enteResolved: false

  property var accounts: []
  property var codes: ({})

  // "unknown" | "ready" | "no-cli" | "signed-out" | "offline" | "error"
  property string status: "unknown"
  property string errorText: ""

  property bool listing: false
  property int pending: 0
  property int failed: 0

  readonly property bool ready: status === "ready" || status === "offline"
  readonly property bool signedOut: status === "signed-out"
  readonly property bool cliMissing: status === "no-cli"
  readonly property bool busy: listing || pending > 0
  // Anything the setup has to put in place before the panel can work.
  readonly property bool needsSetup: root.cliMissing || root.entePath === ""

  // ---- lifecycle ---------------------------------------------------------

  function start() {
    root.active = true
    // The programs are looked for again every time the panel opens: they may
    // have been installed since, and the setting may point somewhere else now.
    root.cliResolved = false
    root.enteResolved = false
    root.resolve()
  }

  function stop() {
    root.active = false
  }

  function resolve() {
    if (root.configuredPath !== "") {
      root.cliPath = root.configuredPath
      root.cliResolved = true
      root.entePath = ""
      root.enteResolved = true
      root.refreshList()
      return
    }
    root.cliPath = ""
    root.entePath = ""
    resolveProc.running = true
  }

  // ---- account list ------------------------------------------------------

  function refreshList() {
    if (root.cliPath === "" || listProc.running) return
    root.listing = true
    root.listErrorSeen = false
    listProc.command = [root.cliPath, "--json", "list"]
    listProc.running = true
  }

  function applyList(raw) {
    var list = Model.parseAccountList(raw)
    root.accounts = Model.normalizeAccounts(list)
    root.pruneCodes()
    if (root.status === "unknown" || root.status === "error" || root.status === "offline") {
      root.status = "ready"
    }
    root.errorText = ""
    root.requestCodes(true)
  }

  function applyListError(raw) {
    root.listErrorSeen = true
    var kind = Model.classifyError(raw)
    if (kind === "signed-out") root.status = "signed-out"
    else if (kind === "offline") root.status = "offline"
    else root.status = "error"
    root.errorText = Model.cleanText(raw, 200)
  }

  // Codes for accounts that are no longer in the list are dropped, so a code
  // removed on another device stops being offered here.
  function pruneCodes() {
    var known = {}
    for (var i = 0; i < root.accounts.length; i++) {
      if (root.accounts[i]) known[root.accounts[i].id] = true
    }
    var next = {}
    var changed = false
    for (var key in root.codes) {
      if (known[key]) next[key] = root.codes[key]
      else changed = true
    }
    if (changed) root.codes = next
  }

  // ---- codes -------------------------------------------------------------

  // Ask for the code of every account that has none (or all of them, when
  // the caller forces a refresh).
  function requestCodes(force) {
    var ids = []
    for (var i = 0; i < root.accounts.length; i++) {
      var account = root.accounts[i]
      if (!account || !Model.isSafeId(account.id)) continue
      var existing = root.codes[account.id]
      if (!force && existing && existing.otp) continue
      ids.push(account.id)
    }
    root.requestIds(ids)
  }

  function requestIds(ids) {
    var queue = []
    var now = Date.now()
    for (var i = 0; i < ids.length; i++) {
      var id = String(ids[i] || "")
      if (!Model.isSafeId(id)) continue
      // A code that was just asked for is not asked for again.
      var last = root.lastRequest[id] || 0
      if (now - last < 2000) continue
      root.lastRequest[id] = now
      queue.push(id)
    }
    if (queue.length === 0) return
    root.pending = queue.length
    root.failed = 0
    root.queue = queue
    root.pump()
  }

  function pump() {
    for (var i = 0; i < root.workers.length; i++) {
      var worker = root.workers[i]
      if (worker.running) continue
      if (root.queue.length === 0) return
      var id = root.queue.shift()
      worker.accountId = id
      worker.payload = ""
      worker.errorPayload = ""
      worker.fromCache = true
      worker.command = [root.cliPath, "--json", "--offline", "view", id]
      worker.running = true
    }
  }

  function workerExited(worker, exitCode) {
    var id = worker.accountId
    if (id === "") return

    if (exitCode === 0) {
      var code = Model.parseCode(worker.payload)
      if (code) {
        root.setCode(id, code)
        worker.accountId = ""
        root.pending = Math.max(0, root.pending - 1)
        root.pump()
        return
      }
    }

    // The cached read failed. Ask the server once for this account before
    // giving up on it: a first run has no cache to read from.
    if (worker.fromCache) {
      worker.fromCache = false
      worker.payload = ""
      worker.errorPayload = ""
      worker.command = [root.cliPath, "--json", "view", id]
      worker.running = true
      return
    }

    var kind = Model.classifyError(worker.errorPayload)
    if (kind === "signed-out") {
      root.status = "signed-out"
    } else if (kind === "offline") {
      if (root.status !== "signed-out") root.status = "offline"
    } else if (root.status !== "signed-out") {
      root.status = "error"
    }
    if (root.errorText === "") root.errorText = Model.cleanText(worker.errorPayload, 200)

    worker.accountId = ""
    root.failed++
    root.pending = Math.max(0, root.pending - 1)
    root.pump()
  }

  function setCode(id, code) {
    var next = {}
    for (var key in root.codes) next[key] = root.codes[key]
    next[id] = code
    root.codes = next
  }

  function codeFor(id) {
    var code = root.codes[id]
    return code && code.otp ? code : null
  }

  // A code that ran out is asked for again straight away, so the panel never
  // sits on an expired code waiting for the next full refresh.
  function refreshExpired() {
    var now = Date.now()
    var expired = []
    for (var i = 0; i < root.accounts.length; i++) {
      var account = root.accounts[i]
      if (!account) continue
      var code = root.codes[account.id]
      if (!code || !code.validUntil || code.validUntil <= now) expired.push(account.id)
    }
    if (expired.length > 0) root.requestIds(expired)
  }

  // ---- processes ---------------------------------------------------------

  property var queue: []
  property var workers: []
  property var lastRequest: ({})
  property bool listErrorSeen: false

  // Finds the client. A copy installed for the user wins over the one the
  // system has, so a release installed side by side with an older package is
  // the one that gets used. The command is fixed and nothing untrusted goes
  // into it.
  // Looks for both programs at once and answers one line each: the client of
  // this plugin first, then the Ente CLI. A program that is not there gets an
  // empty line, so the two never shift into each other. A copy installed for
  // the user wins over the one the system has, so a release and an older
  // package can live side by side. The command is fixed and nothing untrusted
  // goes into it.
  Process {
    id: resolveProc
    command: ["sh", "-c", "for name in ente-client ente; do if [ -x \"$HOME/.local/bin/$name\" ]; then printf '%s\\n' \"$HOME/.local/bin/$name\"; else command -v \"$name\" 2>/dev/null || printf '\\n'; fi; done"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text || "").split("\n")
        root.cliPath = String(lines[0] || "").trim()
        root.entePath = String(lines[1] || "").trim()
      }
    }
    onExited: {
      root.cliResolved = true
      root.enteResolved = true
      if (root.cliPath === "") {
        root.status = "no-cli"
      } else {
        root.refreshList()
      }
    }
  }

  Process {
    id: listProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyList(text)
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyListError(text)
    }
    onExited: function(exitCode) {
      root.listing = false
      // The stderr collector and the exit signal have no guaranteed order,
      // so the error is only recorded once.
      if (exitCode !== 0 && !root.listErrorSeen) {
        root.applyListError("Error: the client exited with status " + exitCode)
      }
      root.listErrorSeen = false
    }
  }

  // One worker per concurrent code read. Reading a code is a separate client
  // run, and a vault with a dozen accounts should not answer in a dozen
  // seconds: four at a time keeps the panel honest without flooding the
  // machine.
  Component {
    id: workerComponent

    Process {
      id: worker

      property string accountId: ""
      property string payload: ""
      property string errorPayload: ""
      property bool fromCache: true

      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: worker.payload = String(text || "")
      }

      stderr: StdioCollector {
        waitForEnd: true
        onStreamFinished: worker.errorPayload = String(text || "")
      }

      onExited: function(exitCode) { root.workerExited(worker, exitCode) }
    }
  }

  Timer {
    id: codeTimer
    interval: Math.max(10, root.refreshSeconds) * 1000
    repeat: true
    triggeredOnStart: false
    running: root.active && root.cliPath !== ""
    onTriggered: root.requestCodes(true)
  }

  Timer {
    id: listTimer
    interval: 300000
    repeat: true
    triggeredOnStart: false
    running: root.active && root.cliPath !== ""
    onTriggered: root.refreshList()
  }

  // A code that expired is asked for again the moment it does.
  Timer {
    id: expiryTimer
    interval: 1000
    repeat: true
    running: root.active && root.cliPath !== ""
    onTriggered: root.refreshExpired()
  }

  // The client may be installed, or the session may be signed in, while the
  // panel is open: the panel is where that happens, so it keeps looking.
  Timer {
    id: setupTimer
    interval: 4000
    repeat: true
    running: root.active && (root.cliMissing || root.signedOut)
    onTriggered: {
      if (root.cliMissing) {
        // The client may have been installed since the last look.
        root.cliResolved = false
        root.resolve()
      } else if (root.signedOut) {
        root.refreshList()
      }
    }
  }

  Component.onCompleted: {
    for (var i = 0; i < 4; i++) {
      var worker = workerComponent.createObject(root)
      if (worker) root.workers.push(worker)
    }
  }
}
