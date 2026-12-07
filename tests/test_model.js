// Unit tests for the pure helpers in Model.js.
//
//   node tests/test_model.js
//
// The file is plain JavaScript with no imports, so the functions are read
// into a scope and checked here.

const fs = require("fs")
const path = require("path")

const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8")
const scope = {}
const names = [
  "cleanText", "plainText", "cleanOtp", "cleanSecret", "isSafeId",
  "normalizeAccounts", "filterAccounts",
  "parseTimestamp", "remainingSeconds", "remainingFraction",
  "classifyError", "parseJson", "parseAccountList", "parseCode",
  "parseOtpAuthUri", "buildOtpAuthUri"
]
// eslint-disable-next-line no-eval
eval(source + "\n;" + names.map(n => "scope." + n + " = " + n + ";").join("\n"))

let failures = 0

function check(name, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected)
  if (!ok) {
    failures++
    console.log("FAIL " + name)
    console.log("  expected: " + JSON.stringify(expected))
    console.log("  actual:   " + JSON.stringify(actual))
  } else {
    console.log("ok   " + name)
  }
}

// ---- text ----------------------------------------------------------------

check("cleanText strips control characters", scope.cleanText("a\nb\u0000c"), "abc")
check("cleanText cuts long names", scope.cleanText("x".repeat(200), 10).length, 10)

// The notification body is drawn by the shell as styled text, so a failure
// that quotes what the server answered must not be able to carry markup.
check("plainText leaves ordinary text alone",
  scope.plainText("the server answered 401"), "the server answered 401")
check("plainText defuses a tag",
  scope.plainText('<img src="https://example.invalid/tracker">'),
  "&lt;img src=\"https://example.invalid/tracker\"&gt;")
check("plainText defuses an entity",
  scope.plainText("a & b"), "a &amp; b")
check("plainText defuses a closing tag",
  scope.plainText("</b>"), "&lt;/b&gt;")
check("plainText keeps no angle bracket",
  /[<>]/.test(scope.plainText('<b onclick="x">y</b>')), false)
check("plainText still cuts long text",
  scope.plainText("x".repeat(200), 10).length, 10)
check("plainText strips control characters too",
  scope.plainText("a\nb"), "ab")
check("cleanSecret upper cases and drops spaces", scope.cleanSecret("jbsw y3dp ehpk 3pxp"), "JBSWY3DPEHPK3PXP")
check("cleanSecret rejects a non base32 secret", scope.cleanSecret("not-base32!"), "")
check("isSafeId takes a uuid", scope.isSafeId("17903f98-6c03-403d-b74a-efbb6dad1e8b"), true)
check("isSafeId refuses a shell word", scope.isSafeId("a; rm -rf /"), false)

// ---- accounts ------------------------------------------------------------

const accounts = scope.normalizeAccounts([
  { id: "a1", name: "GitHub (alice@example.com)", issuer: "GitHub", accountName: "alice@example.com", type: "totp" },
  { id: "bad id!", name: "Nope", issuer: "Nope" },
  { id: "a2", name: "Contabo (Fabio)", issuer: "Contabo", accountName: "Fabio", type: "totp" }
])
check("normalizeAccounts drops an unusable id", accounts.length, 2)
check("normalizeAccounts builds the label", accounts[0].label, "GitHub · alice@example.com")
check("filterAccounts matches the issuer", scope.filterAccounts(accounts, "contabo").length, 1)
check("filterAccounts matches the account name", scope.filterAccounts(accounts, "alice").length, 1)
check("filterAccounts with an empty query keeps all", scope.filterAccounts(accounts, "").length, 2)

// ---- time ----------------------------------------------------------------

check("parseTimestamp reads an ISO date", scope.parseTimestamp("2026-12-02T21:27:00Z"), Date.UTC(2026, 11, 2, 21, 27, 0))
check("remainingSeconds counts down", scope.remainingSeconds(Date.UTC(2026, 11, 2, 21, 27, 0), Date.UTC(2026, 11, 2, 21, 26, 30)), 30)
check("remainingSeconds never goes below zero", scope.remainingSeconds(Date.UTC(2026, 11, 2, 21, 27, 0), Date.UTC(2026, 11, 2, 21, 30, 0)), 0)
check("remainingFraction is a fraction", scope.remainingFraction(Date.UTC(2026, 11, 2, 21, 27, 0), Date.UTC(2026, 11, 2, 21, 26, 30), 30), 1)

// ---- errors --------------------------------------------------------------

check("classifyError knows a signed out CLI", scope.classifyError("Error: no accounts; use account login --app <APP>"), "signed-out")
check("classifyError knows an offline CLI", scope.classifyError("Error: connection refused"), "offline")
check("classifyError falls back to an error", scope.classifyError("Error: something else"), "error")

// ---- otpauth links -------------------------------------------------------

const parsed = scope.parseOtpAuthUri("otpauth://totp/GitHub:alice@example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&algorithm=SHA256&digits=8&period=60")
check("parseOtpAuthUri reads the type", parsed.type, "totp")
check("parseOtpAuthUri reads the issuer", parsed.issuer, "GitHub")
check("parseOtpAuthUri reads the account", parsed.account, "alice@example.com")
check("parseOtpAuthUri reads the secret", parsed.secret, "JBSWY3DPEHPK3PXP")
check("parseOtpAuthUri reads the algorithm", parsed.algorithm, "SHA256")
check("parseOtpAuthUri reads the digits", parsed.digits, "8")
check("parseOtpAuthUri reads the period", parsed.period, "60")

const parsedNoIssuer = scope.parseOtpAuthUri("otpauth://totp/GitHub:alice?secret=JBSWY3DPEHPK3PXP")
check("parseOtpAuthUri takes the issuer from the label", parsedNoIssuer.issuer, "GitHub")
check("parseOtpAuthUri refuses a link without a secret", scope.parseOtpAuthUri("otpauth://totp/GitHub:alice"), null)
check("parseOtpAuthUri refuses another scheme", scope.parseOtpAuthUri("https://example.com"), null)

check("buildOtpAuthUri writes the label", scope.buildOtpAuthUri({
  issuer: "GitHub", account: "alice@example.com", secret: "JBSWY3DPEHPK3PXP",
  type: "totp", algorithm: "SHA1", digits: "6", period: "30"
}), "otpauth://totp/GitHub%3Aalice%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&algorithm=SHA1&digits=6&period=30")

check("buildOtpAuthUri needs a secret", scope.buildOtpAuthUri({ issuer: "GitHub", secret: "" }), "")

const hotp = scope.buildOtpAuthUri({ issuer: "Bank", account: "me", secret: "JBSWY3DPEHPK3PXP", type: "hotp" })
check("buildOtpAuthUri leaves out the totp details for a hotp", hotp.indexOf("algorithm="), -1)

// The round trip: what the form builds is what the scan would read.
const roundTrip = scope.parseOtpAuthUri(scope.buildOtpAuthUri({
  issuer: "Contabo & Co", account: "fabio@example.com", secret: "jbswy3dpehpk3pxp",
  type: "totp", algorithm: "SHA1", digits: "6", period: "30"
}))
check("the link survives a round trip", [roundTrip.issuer, roundTrip.account, roundTrip.secret],
  ["Contabo & Co", "fabio@example.com", "JBSWY3DPEHPK3PXP"])

if (failures > 0) {
  console.log("\n" + failures + " check(s) failed")
  process.exit(1)
}
console.log("\nAll checks passed")
