// Pure helpers for the Ente Auth widget.
//
// Everything the Ente CLI hands us comes from a server and is treated as
// untrusted: names are length-limited and stripped of control characters
// before they reach a Text, and ids are checked before they are handed back
// to the CLI as an argument. Nothing here talks to the shell; the QML side
// owns the process calls.

var MAX_NAME_LENGTH = 80
var MAX_ACCOUNT_NAME_LENGTH = 120
var MAX_OTP_LENGTH = 16

// Ente ids are opaque strings, but they are used as a command-line argument
// and as a key in the code map, so they are kept to a shape that cannot carry
// surprises: letters, digits, dash and underscore.
var SAFE_ID = /^[A-Za-z0-9_-]+$/

// ---- text ----------------------------------------------------------------

// Strips control characters and clips the length. A name that arrives from
// the server ends up in a label, so a newline or a bidi control in it would
// be able to move text around on screen.
function cleanText(value, maxLength) {
  var text = String(value === undefined || value === null ? "" : value)
  // eslint-disable-next-line no-control-regex
  text = text.replace(/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/g, "")
  var limit = maxLength || MAX_NAME_LENGTH
  return text.length > limit ? text.substring(0, limit) : text
}

// A code is a string, never a number: a TOTP value keeps its leading zeroes.
function cleanOtp(value) {
  var otp = String(value === undefined || value === null ? "" : value)
  if (!/^[0-9A-Za-z]+$/.test(otp)) return ""
  return otp.length > MAX_OTP_LENGTH ? "" : otp
}

function isSafeId(id) {
  return SAFE_ID.test(String(id || ""))
}

// ---- accounts ------------------------------------------------------------

// Turns the CLI's list into the shape the panel draws: every field is a
// cleaned string, and an account without a usable id is dropped rather than
// shown as an empty row.
function normalizeAccounts(raw) {
  var list = Array.isArray(raw) ? raw : []
  var result = []
  for (var i = 0; i < list.length; i++) {
    var entry = list[i]
    if (!entry || typeof entry !== "object") continue
    var id = String(entry.id === undefined || entry.id === null ? "" : entry.id)
    if (!isSafeId(id)) continue

    var issuer = cleanText(entry.issuer, MAX_NAME_LENGTH)
    var name = cleanText(entry.name, MAX_NAME_LENGTH)
    var accountName = cleanText(entry.accountName, MAX_ACCOUNT_NAME_LENGTH)
    var type = cleanText(entry.type, 16).toLowerCase()

    // The CLI's "name" is what the app shows; it already carries the issuer
    // for most accounts, so it is only used when there is nothing better.
    var label = issuer !== "" ? issuer : name
    if (accountName !== "" && accountName !== label) label = label !== "" ? label + " · " + accountName : accountName
    if (label === "") label = name

    result.push({
      id: id,
      issuer: issuer,
      name: name,
      accountName: accountName,
      type: type,
      label: cleanText(label, MAX_NAME_LENGTH + MAX_ACCOUNT_NAME_LENGTH)
    })
  }
  return result
}

// The panel's search: a case-insensitive match over the issuer, the name and
// the account name.
function filterAccounts(accounts, query) {
  var list = Array.isArray(accounts) ? accounts : []
  var needle = String(query === undefined || query === null ? "" : query).trim().toLowerCase()
  if (needle === "") return list
  var result = []
  for (var i = 0; i < list.length; i++) {
    var account = list[i]
    if (!account) continue
    var haystack = [account.issuer, account.name, account.accountName, account.label]
      .join(" ").toLowerCase()
    if (haystack.indexOf(needle) !== -1) result.push(account)
  }
  return result
}

// ---- time ----------------------------------------------------------------

// The CLI reports the expiry as a UTC timestamp. Both shapes it may use are
// accepted: an ISO 8601 string, or a number of seconds since the epoch.
function parseTimestamp(value) {
  if (value === undefined || value === null || value === "") return 0
  if (typeof value === "number" && isFinite(value)) {
    // Anything below this is far too small to be a timestamp in seconds, so
    // it is milliseconds instead.
    return value < 100000000 ? value * 1000 : value
  }
  var text = String(value).trim()
  if (/^-?[0-9]+$/.test(text)) return parseTimestamp(Number(text))
  var parsed = Date.parse(text)
  return isNaN(parsed) ? 0 : parsed
}

// Seconds left before the code changes. A code with no known expiry reads as
// expired rather than as "forever".
function remainingSeconds(validUntil, nowMs) {
  var until = parseTimestamp(validUntil)
  if (until <= 0) return 0
  var left = Math.ceil((until - Number(nowMs || Date.now())) / 1000)
  return left > 0 ? left : 0
}

// How much of the code's life is left, as a fraction, for the depletion bar.
// A code with no known expiry reads as empty rather than as full.
function remainingFraction(validUntil, nowMs, periodSeconds) {
  var period = Number(periodSeconds || 30)
  if (period <= 0) return 0
  var until = parseTimestamp(validUntil)
  if (until <= 0) return 0
  var left = Math.ceil((until - Number(nowMs || Date.now())) / 1000)
  var fraction = left / period
  return fraction > 1 ? 1 : (fraction < 0 ? 0 : fraction)
}

// ---- errors --------------------------------------------------------------

// The CLI reports failures on stderr as "Error: <message>". The two cases
// worth telling apart are "there is no session" (the user has to sign in)
// and "the server could not be reached" (the cached codes are still good).
function classifyError(stderr) {
  var text = String(stderr || "").toLowerCase()
  if (text === "") return "error"
  if (text.indexOf("no accounts") !== -1 ||
      text.indexOf("not signed in") !== -1 ||
      text.indexOf("no session") !== -1 ||
      text.indexOf("account login") !== -1) return "signed-out"
  if (text.indexOf("connection") !== -1 ||
      text.indexOf("network") !== -1 ||
      text.indexOf("timeout") !== -1 ||
      text.indexOf("no such host") !== -1 ||
      text.indexOf("offline") !== -1 ||
      text.indexOf("dial") !== -1) return "offline"
  return "error"
}

// ---- json ----------------------------------------------------------------

function parseJson(raw) {
  try {
    var parsed = JSON.parse(String(raw || "").trim())
    return parsed && typeof parsed === "object" ? parsed : null
  } catch (e) {
    return null
  }
}

// The CLI's list is a JSON array; a wrapper object is accepted too, so a
// future shape does not empty the panel.
function parseAccountList(raw) {
  var parsed = parseJson(raw)
  if (!parsed) return []
  if (Array.isArray(parsed)) return parsed
  if (Array.isArray(parsed.items)) return parsed.items
  if (Array.isArray(parsed.codes)) return parsed.codes
  if (Array.isArray(parsed.accounts)) return parsed.accounts
  return []
}

// The code view answers with an object carrying the value and its expiry.
function parseCode(raw) {
  var parsed = parseJson(raw)
  if (!parsed) return null
  var otp = cleanOtp(parsed.otp !== undefined ? parsed.otp : parsed.code)
  if (otp === "") return null
  return {
    otp: otp,
    validUntil: parseTimestamp(parsed.validUntil !== undefined ? parsed.validUntil : parsed.expiresAt)
  }
}
