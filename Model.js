// Pure helpers for the Bitwarden widget.
//
// Everything the vault hands over comes from a server and is treated as
// untrusted: names are length-limited and stripped of control characters
// before they reach a Text, and identifiers are checked before they are used
// as arguments. Nothing here talks to the shell; the QML side owns the
// process calls.

var MAX_NAME = 200
var MAX_ACCOUNT_NAME = 200
var MAX_NOTES = 5000
var MAX_SECRET = 128

// A base32 secret, as the QR codes and the forms carry it: upper case, no
// spaces, padded with "=" at the end.
function cleanSecret(value) {
  var secret = String(value === undefined || value === null ? "" : value)
  secret = secret.replace(/\s+/g, "").toUpperCase()
  if (!/^[A-Z2-7]+=*$/.test(secret)) return ""
  return secret.length > MAX_SECRET ? "" : secret
}

// Strips control characters and clips the length. A name that arrives from
// the vault ends up in a label, so a newline or a bidi control in it would
// be able to move text around on screen.
function cleanText(value, maxLength) {
  var text = String(value === undefined || value === null ? "" : value)
  // eslint-disable-next-line no-control-regex
  text = text.replace(/[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]/g, "")
  var limit = maxLength || MAX_NAME
  return text.length > limit ? text.substring(0, limit) : text
}

// ---- accounts ------------------------------------------------------------

// The panel's search: a case-insensitive match over the name and the
// account of a login.
function filterAccounts(accounts, query) {
  var list = Array.isArray(accounts) ? accounts : []
  var needle = String(query === undefined || query === null ? "" : query).trim().toLowerCase()
  if (needle === "") return list
  var result = []
  for (var i = 0; i < list.length; i++) {
    var account = list[i]
    if (!account) continue
    var haystack = [account.name, account.username, account.id].join(" ").toLowerCase()
    if (haystack.indexOf(needle) !== -1) result.push(account)
  }
  return result
}

// ---- otpauth links -------------------------------------------------------

// Reads an otpauth:// link into the fields of the form:
//   otpauth://totp/Issuer:Account?secret=...&issuer=...&algorithm=...&digits=6&period=30
// The issuer may come from the label ("Issuer:Account") or from the query.
function parseOtpAuthUri(uri) {
  var text = String(uri === undefined || uri === null ? "" : uri).trim()
  if (text.indexOf("otpauth://") !== 0) return null

  var rest = text.substring("otpauth://".length)
  var question = rest.indexOf("?")
  var label = question === -1 ? rest : rest.substring(0, question)
  var query = question === -1 ? "" : rest.substring(question + 1)

  var type = "totp"
  var slash = label.indexOf("/")
  if (slash !== -1) {
    type = label.substring(0, slash).toLowerCase()
    label = label.substring(slash + 1)
  }
  if (type !== "totp" && type !== "hotp" && type !== "steam") type = "totp"
  label = decodeURIComponent(label.replace(/\+/g, " "))

  var params = {}
  var pairs = query.split("&")
  for (var i = 0; i < pairs.length; i++) {
    var eq = pairs[i].indexOf("=")
    if (eq === -1) continue
    var key = decodeURIComponent(pairs[i].substring(0, eq)).toLowerCase()
    var value = decodeURIComponent(pairs[i].substring(eq + 1).replace(/\+/g, " "))
    params[key] = value
  }

  var issuer = params.issuer || ""
  var account = ""
  var colon = label.indexOf(":")
  if (colon !== -1) {
    if (issuer === "") issuer = label.substring(0, colon)
    account = label.substring(colon + 1)
  } else {
    account = label
  }

  var secret = cleanSecret(params.secret || "")
  if (secret === "") return null

  return {
    type: type,
    issuer: cleanText(issuer, MAX_NAME),
    account: cleanText(account, MAX_ACCOUNT_NAME),
    secret: secret,
    algorithm: cleanText(params.algorithm || "SHA1", 8).toUpperCase(),
    digits: cleanText(params.digits || "6", 2),
    period: cleanText(params.period || "30", 4)
  }
}

// Builds the link an import would use.
function buildOtpAuthUri(fields) {
  var issuer = cleanText(fields.issuer, MAX_NAME)
  var account = cleanText(fields.account, MAX_ACCOUNT_NAME)
  var secret = cleanSecret(fields.secret || "")
  if (secret === "") return ""

  var label = issuer
  if (account !== "") label = issuer !== "" ? issuer + ":" + account : account

  var params = ["secret=" + encodeURIComponent(secret)]
  if (issuer !== "") params.push("issuer=" + encodeURIComponent(issuer))
  if (fields.type === "totp") {
    params.push("algorithm=" + encodeURIComponent(fields.algorithm || "SHA1"))
    params.push("digits=" + encodeURIComponent(fields.digits || "6"))
    params.push("period=" + encodeURIComponent(fields.period || "30"))
  }

  return "otpauth://" + (fields.type || "totp") + "/" + encodeURIComponent(label) + "?" + params.join("&")
}
