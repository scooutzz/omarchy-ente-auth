import QtQuick
import Quickshell
import Quickshell.Io

// Talks to the Bitwarden helper.
//
// The helper is a small Python process that wraps the Bitwarden CLI. It
// holds the vault session key and computes the codes from the keys the vault
// holds, so the widget only ever sees a code and the seconds it has left.
//
// One JSON object goes down on the helper's standard input, one comes back
// on its standard output. The answers come back in the order the questions
// were asked, so a queue of what was asked is enough to tell them apart.
Item {
  id: root
  visible: false

  // "unknown" | "no-cli" | "logged-out" | "locked" | "ready" | "error"
  property string status: "unknown"
  property string errorText: ""
  property string email: ""
  property var accounts: []
  property bool busy: false
  property bool active: false

  // What was asked, in order, so each answer finds its question.
  property var waiting: []
  // Questions asked before the helper was up: they go out once it is.
  property var queued: []
  // How much of the helper's output has been read, and what is left of the
  // line that is still on its way.
  property int offset: 0
  property string buffer: ""

  readonly property string helperPath: String(Qt.resolvedUrl("Helper/bw_helper.py")).replace(/^file:\/\//, "")

  function start() {
    root.active = true
    root.send("status")
  }

  function stop() {
    root.active = false
  }

  // ---- questions ----------------------------------------------------------

  function send(kind, payload) {
    var request = payload || {}
    request.cmd = kind
    root.waiting.push(kind)
    root.busy = true

    if (!helper.running) {
      root.queued.push(JSON.stringify(request))
      helper.command = ["python3", root.helperPath]
      helper.running = true
      return
    }
    helper.write(JSON.stringify(request) + "\n")
  }

  // The helper was not up yet: the questions that were asked in the meantime
  // go out now.
  function flush() {
    for (var i = 0; i < root.queued.length; i++) {
      helper.write(root.queued[i] + "\n")
    }
    root.queued = []
  }

  function unlock(password) {
    root.errorText = ""
    root.send("unlock", { password: password })
  }

  function refresh() {
    if (root.status !== "ready") return
    root.send("list")
  }

  function add(fields) {
    root.errorText = ""
    root.send("add", fields)
  }

  function edit(id, fields) {
    root.errorText = ""
    var payload = fields || {}
    payload.id = id
    root.send("edit", payload)
  }

  function remove(id) {
    root.errorText = ""
    root.send("delete", { id: id })
  }

  // ---- answers ------------------------------------------------------------

  function consume() {
    var all = collector.text || ""
    if (all.length <= root.offset) return
    var fresh = all.substring(root.offset)
    root.offset = all.length

    var chunk = root.buffer + fresh
    var lines = chunk.split("\n")
    // Whatever came after the last newline is still on its way.
    root.buffer = lines.pop()

    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim()
      if (line === "") continue
      var answer = null
      try {
        answer = JSON.parse(line)
      } catch (error) {
        continue
      }
      root.handle(answer)
    }
  }

  function handle(answer) {
    var kind = root.waiting.length > 0 ? root.waiting.shift() : ""
    root.busy = root.waiting.length > 0

    if (answer.status) root.status = answer.status
    if (answer.email !== undefined) root.email = answer.email || ""

    if (answer.ok === false) {
      root.errorText = String(answer.error || "")
      if (root.status !== "ready") root.status = answer.status || root.status
      if (kind === "unlock" && root.errorText !== "") root.status = "locked"
      return
    }

    root.errorText = ""

    if (kind === "status") {
      if (root.status === "unlocked") {
        root.status = "ready"
        root.send("list")
      } else if (root.status === "locked" || root.status === "logged-out" || root.status === "no-cli") {
        // The panel asks for the password, or says what is missing.
      } else {
        root.status = "ready"
        root.send("list")
      }
      return
    }

    if (kind === "unlock") {
      root.status = "ready"
      root.send("list")
      return
    }

    if (kind === "list") {
      if (Array.isArray(answer.accounts)) root.accounts = answer.accounts
      return
    }

    if (kind === "add" || kind === "edit" || kind === "delete") {
      root.send("list")
      return
    }
  }

  // ---- the helper ---------------------------------------------------------

  Process {
    id: helper
    stdinEnabled: true

    onStarted: root.flush()

    stdout: StdioCollector {
      id: collector
      waitForEnd: false
      onTextChanged: root.consume()
    }

    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var message = String(text || "").trim()
        if (message !== "") console.warn("bitwarden helper:", message)
      }
    }
  }
}
