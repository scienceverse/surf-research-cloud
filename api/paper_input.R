# paper_input.R --------------------------------------------------------------
# What the web interface (api.R) and its worker (worker.R) both need to take
# in a paper: what kind of file it is, from its bytes, and whether an address
# is on the public internet. api.R uses them for an upload and to check a
# link when it is sent; worker.R to check each address again when it fetches
# a paper from a link (.fetch_paper_link()), redirects included.

# The kind of a file, from its bytes (not its name): "pdf", "docx" (a Word
# file, a zip archive with the parts [Content_Types].xml and
# word/document.xml), "zip" (any other zip archive), "doc" (an old Word file:
# a Microsoft compound file with a stream named "WordDocument", in UTF-16; an
# Excel or PowerPoint file has none), "html" (a web page), "xml" (anything
# else that starts with "<", after a byte order mark and white space, if any)
# or "json" (starts with "{" or "["); NA for anything else.
.paper_kind <- function(raw) {
  head4 <- if (length(raw) >= 4) raw[1:4] else raw
  head8 <- if (length(raw) >= 8) raw[1:8] else raw
  is_zip <- identical(head4, as.raw(c(0x50, 0x4b, 0x03, 0x04))) ||
            identical(head4, as.raw(c(0x50, 0x4b, 0x05, 0x06)))
  is_doc <- identical(head8, as.raw(c(0xd0, 0xcf, 0x11, 0xe0, 0xa1, 0xb1, 0x1a, 0xe1))) &&
            length(grepRaw(iconv("WordDocument", "UTF-8", "UTF-16LE", toRaw = TRUE)[[1]],
                           raw, fixed = TRUE))
  start <- raw[seq_len(min(length(raw), 1024))]
  if (length(start) >= 3 && identical(start[1:3], as.raw(c(0xef, 0xbb, 0xbf)))) start <- start[-(1:3)]
  space <- start %in% as.raw(c(0x20, 0x09, 0x0a, 0x0d))
  start <- start[cumsum(!space) > 0]   # without the white space before the first character
  is_markup <- length(start) > 0 && identical(start[1], charToRaw("<"))
  # bytes that are not valid text (a file in another encoding) count as
  # not a web page
  first <- if (is_markup) tryCatch(tolower(rawToChar(start[start != as.raw(0)])),
                                   error = function(e) "") else ""
  is_html <- is_markup && grepl("^<!doctype html|<html[ >]", first, useBytes = TRUE)
  if (identical(head4, charToRaw("%PDF"))) "pdf"
  else if (is_zip && length(grepRaw("[Content_Types].xml", raw, fixed = TRUE)) &&
           length(grepRaw("word/document.xml", raw, fixed = TRUE))) "docx"
  else if (is_zip) "zip"
  else if (is_doc) "doc"
  else if (is_html) "html"
  else if (is_markup) "xml"
  else if (length(raw) && rawToChar(raw[1]) %in% c("{", "[")) "json"
  else NA_character_
}

# An IP address on a private network or this server itself (IPv4 or IPv6):
# a link must not make this server fetch from itself or from SURF's private
# network (the bibr server, Ollama).
.private_ip <- function(ip) {
  if (grepl(":", ip, fixed = TRUE)) {               # IPv6
    ip <- tolower(ip)
    return(ip %in% c("::", "::1") || grepl("^(fc|fd|fe8|fe9|fea|feb)", ip) ||
             grepl("^::ffff:", ip))
  }
  o <- suppressWarnings(as.integer(strsplit(ip, ".", fixed = TRUE)[[1]]))
  if (length(o) != 4 || anyNA(o)) return(TRUE)
  o[1] %in% c(0, 10, 127) || o[1] >= 224 ||
    (o[1] == 100 && o[2] >= 64 && o[2] <= 127) ||
    (o[1] == 169 && o[2] == 254) ||
    (o[1] == 172 && o[2] >= 16 && o[2] <= 31) ||
    (o[1] == 192 && o[2] == 168) ||
    (o[1] == 192 && o[2] == 0 && o[3] %in% c(0, 2)) ||
    (o[1] == 198 && o[2] %in% c(18, 19))
}

# The addresses of a host, all on the public internet; an error when it has
# none or any of them is private.
.public_ips <- function(host) {
  ips <- curl::nslookup(host, multiple = TRUE, error = FALSE)
  if (is.null(ips) || !length(ips)) stop("The address ", host, " could not be found.", call. = FALSE)
  if (any(vapply(ips, .private_ip, logical(1)))) {
    stop("Links to ", host, " are not accepted: it is not on the public internet.", call. = FALSE)
  }
  ips
}
