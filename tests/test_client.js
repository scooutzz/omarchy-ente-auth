// Contract tests: the real client, through the panel's own parsers.
//
//   node tests/test_client.js
//
// The panel never reads the client's answer itself: it hands the raw text to
// the helpers in Model.js. These tests run the client the way the bridge
// runs it and check that what comes back survives that trip.
//
// The tests that need a vault are skipped when there is none to read.

const fs = require("fs")
const path = require("path")
const { execFileSync } = require("child_process")

const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8")
const scope = {}
const names = [
  "cleanText", "cleanOtp", "cleanSecret", "isSafeId",
  "normalizeAccounts", "filterAccounts",
  "parseTimestamp", "remainingSeconds", "remainingFraction",
  "classifyError", "parseJson", "parseAccountList", "parseCode",
  "parseOtpAuthUri", "buildOtpAuthUri"
]
// eslint-disable-next-line no-eval
eval(`(function (scope) { ${source}\n${names.map(n => `scope.${n} = ${n}`).join("\n")} })(scope)`)

const client = process.env.ENTE_CLIENT ||
  path.join(process.env.HOME || "/root", ".local/bin/ente-client")

let failures = 0
function check(name, condition, detail) {
  if (condition) {
    console.log("ok   " + name)
  } else {
    failures++
    console.log("FAIL " + name + (detail ? " — " + detail : ""))
  }
}

// Runs the client and returns stdout, stderr and the exit status.
function run(args) {
  try {
    const out = execFileSync(client, args, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] })
    return { code: 0, out: out, err: "" }
  } catch (error) {
    return {
      code: error.status === undefined ? -1 : error.status,
      out: error.stdout || "",
      err: error.stderr || ""
    }
  }
}

if (!fs.existsSync(client)) {
  console.log("skip  the client is not installed at " + client)
  process.exit(0)
}

const status = run(["--json", "--offline", "status"])
if (status.code !== 0) {
  console.log("skip  no vault to read: " + status.err.trim().split("\n")[0])
  process.exit(0)
}

// ---- the list the bridge asks for -----------------------------------------

const list = run(["--json", "--offline", "list"])
check("list answers with status 0", list.code === 0, list.err.trim())

const accounts = scope.normalizeAccounts(scope.parseAccountList(list.out))
check("the list survives the panel's parser", accounts.length > 0,
  "got " + accounts.length + " accounts")
check("every account has a usable id", accounts.every(a => scope.isSafeId(a.id)))
check("every account has a label", accounts.every(a => a.label !== ""))
check("every account has a type", accounts.every(a => a.type !== ""))
check("no account carries a secret", !/secret|otpauth/i.test(list.out))

// ---- the code the bridge asks for -----------------------------------------

if (accounts.length > 0) {
  const id = accounts[0].id
  const view = run(["--json", "--offline", "view", id])
  check("view answers with status 0", view.code === 0, view.err.trim())

  const code = scope.parseCode(view.out)
  check("the code survives the panel's parser", code !== null)
  if (code) {
    check("the code is a string of digits", /^[0-9A-Za-z]+$/.test(code.otp))
    check("the code has an expiry in the future", code.validUntil > Date.now(),
      "validUntil=" + code.validUntil + " now=" + Date.now())
    check("the expiry is whole seconds", code.validUntil % 1000 === 0)
  }

  // The online read has to agree with the cached one.
  const online = run(["--json", "view", id])
  if (online.code === 0) {
    const other = scope.parseCode(online.out)
    check("the online code matches the cached one",
      other !== null && other.otp === code.otp,
      other ? other.otp + " != " + code.otp : "no code")
  } else {
    console.log("skip  the server is not reachable")
  }

  // A code that is not there must fail, and say so.
  const missing = run(["--json", "--offline", "view", "00000000-0000-0000-0000-000000000000"])
  check("an unknown id fails", missing.code !== 0)
  check("an unknown id explains itself", /no code with the id/.test(missing.err))
}

// ---- the errors the panel has to tell apart -------------------------------

const signedOut = run(["--json", "--offline", "list"])
if (signedOut.code !== 0 && /account login/.test(signedOut.err)) {
  check("a missing session is told apart", scope.classifyError(signedOut.err) === "signed-out")
}

// The client has to name a server it cannot reach in words the panel knows.
const unreachable = run(["--json", "list"])
if (unreachable.code !== 0 && /could not reach the server/.test(unreachable.err)) {
  check("an unreachable server is told apart",
    scope.classifyError(unreachable.err) === "offline",
    scope.classifyError(unreachable.err))
}

console.log("")
if (failures === 0) {
  console.log("All checks passed")
} else {
  console.log(failures + " check(s) failed")
  process.exit(1)
}
