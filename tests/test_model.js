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
  "cleanText", "cleanSecret", "filterAccounts",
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
check("cleanText cuts long names", scope.cleanText("x".repeat(300)).length, 200)
check("cleanSecret upper cases and drops spaces", scope.cleanSecret("jbsw y3dp ehpk 3pxp"), "JBSWY3DPEHPK3PXP")
check("cleanSecret refuses a key that is not base32", scope.cleanSecret("not base32!"), "")
check("cleanSecret refuses an empty key", scope.cleanSecret(""), "")

// ---- accounts ------------------------------------------------------------

const accounts = [
  { id: "a1", name: "GitHub", username: "alice@example.com", code: "123456" },
  { id: "a2", name: "Contabo", username: "Fabio", code: "654321" }
]
check("filterAccounts keeps everything without a query", scope.filterAccounts(accounts, "").length, 2)
check("filterAccounts matches the name", scope.filterAccounts(accounts, "contabo").length, 1)
check("filterAccounts matches the account", scope.filterAccounts(accounts, "alice").length, 1)
check("filterAccounts matches the identifier", scope.filterAccounts(accounts, "a2").length, 1)
check("filterAccounts finds nothing for a stranger", scope.filterAccounts(accounts, "zzz").length, 0)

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
