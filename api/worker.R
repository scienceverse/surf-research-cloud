# worker.R ---------------------------------------------------------------------
# Runs ONE job of the metacheck web interface, in its own R process (started
# by api.R with callr). A job lives in its own folder:
#   job.json      what to do: kind (report | check | convert | repocheck),
#                 modules, report, name (the uploaded file's name)
#   input.pdf / input.json / input.zip   the upload (deleted once it has been read)
#   input.url     for a repository check of a link: the link (also in job.json)
#   repo/, cache/ a folder check's unpacked files (deleted when it ends)
#   progress.txt  a folder check's progress, written by metacheck's progress code
#   status.json   written here: status, step, timestamps, error
#   result.html / result.json   the result (deleted later by api.R)
#   files.zip     for a check with keep_files: the downloaded files the checks need, and the files the code made (deleted with the result)
#   rocrate.zip   for a check with rocrate: the RO-Crate of the paper's files (deleted with the result)
#
# Uses metacheck's API helper code (metacheck-plumber/utils) and the app's
# bibr client, like the rest of the interface. A folder check (repocheck) uses
# the code of metacheck's repository check app (metacheck-repocheck/, from
# inst/app/shiny_app_repocheck), so it gives that app's report.

suppressPackageStartupMessages(library(metacheck))
source(file.path("metacheck-plumber", "utils", "validators.R"))
source(file.path("metacheck-plumber", "utils", "helpers.R"))
source("bibr_client.R")
# what kind of file a paper is, and whether an address is public (also api.R's)
source("paper_input.R")
# only the checks in LLM_MODULES (the power check) use the model, and those a
# job asks for with `llm_checks`
source("llm_modules.R")
# models tried before this server's own (metacheck_llm_first_*)
source("llm_first.R")

.now <- function() format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")

# This interface's folder (worker.R is sourced from it), for the child process
# that builds the report (.render_in_time())
WORKER_DIR <- getwd()

# The longest the report may take to build, and the margin kept before the
# job's own limit (api.R stops the job at METACHECK_JOB_TOTAL_MINUTES after
# its start). Building the report (pandoc turning metacheck's report source
# into HTML) once took over an hour, for a deposit with 1,190 data files whose
# report had 2,398 tables (81 MB of markdown, 18 November 2026): the job was
# stopped and returned nothing, also not the results of its checks. 23 of 29
# PsyArXiv preprints that failed by 12 November had failed in this step.
REPORT_MAX_MINUTES <- 15
REPORT_MARGIN_MINUTES <- 2

# Seconds the report may take: REPORT_MAX_MINUTES, or less when the job's own
# limit comes sooner (minus REPORT_MARGIN_MINUTES).
.report_seconds <- function(job_dir) {
  total <- suppressWarnings(as.numeric(Sys.getenv("METACHECK_JOB_TOTAL_MINUTES")))
  most <- REPORT_MAX_MINUTES * 60
  if (is.na(total)) return(most)
  started <- tryCatch(jsonlite::read_json(file.path(job_dir, "status.json"))$started,
                      error = function(e) NULL)
  start <- if (is.null(started)) NA else as.POSIXct(started, format = "%Y-%m-%dT%H:%M:%S%z")
  if (is.na(start)) return(most)
  left <- as.numeric(difftime(start + (total - REPORT_MARGIN_MINUTES) * 60, Sys.time(), units = "secs"))
  max(0, min(most, left))
}

# The minutes metacheck may take to download the files of one repository,
# and to read the data files of one paper (its options
# metacheck.max_download_time and metacheck.max_read_time, metacheck 0.6.0.30
# and later; an older metacheck does not read them): a fifth of the job's
# limit each, and no more than metacheck's own 15 minutes. That is 6 minutes
# for a job without a code run (limit 30 minutes) and 14 for one with (70).
# metacheck's 15 and 15 would use up a job of 30 minutes, which is then
# stopped and returns nothing; with these the checks go on with the files
# they have, and the report names the files left out. NULL without a limit
# (metacheck then keeps its own). A job with `database` (limit 150 minutes,
# api.R) is not held to the 15 minutes: it gets its fifth, 30 minutes, since
# its longer limit is there for deposits whose files take long to download
# (23 to 93 minutes in the Psychological Science run, metacheck #908), and
# its crate should describe them all.
CHECK_TIME_SHARE <- 1 / 5
CHECK_TIME_MAX_MINUTES <- 15
.check_minutes <- function(database = FALSE) {
  total <- suppressWarnings(as.numeric(Sys.getenv("METACHECK_JOB_TOTAL_MINUTES")))
  if (is.na(total) || total <= 0) return(NULL)
  if (isTRUE(database)) total * CHECK_TIME_SHARE else min(CHECK_TIME_MAX_MINUTES, total * CHECK_TIME_SHARE)
}
.check_time_options <- function(database = FALSE) {
  minutes <- .check_minutes(database)
  if (is.null(minutes)) return(invisible(NULL))
  options(metacheck.max_download_time = minutes, metacheck.max_read_time = minutes)
  invisible(minutes)
}

# What the child process printed when the report was not built: the lines
# that say why (render_report_html() in metacheck's helpers.R and
# render_checklist_html() catch the error and only print it), else its last
# lines; at most 2,000 characters, the end kept. Every file path is cut to
# the file's name (/tmp/RtmpAb12/file3c4.qmd becomes file3c4.qmd), because
# the message is stored with the result, which the PsyArXiv site publishes,
# and the server's folders are no one else's business; web addresses are
# left whole.
.report_build_error <- function(log, fallback = "") {
  lines <- tryCatch(readLines(log, warn = FALSE), error = function(e) character(0))
  lines <- trimws(lines[nzchar(trimws(lines))])
  why <- grep("render failed|not rendered|not produced|error", lines, ignore.case = TRUE, value = TRUE)
  msg <- paste(c(fallback[nzchar(fallback)], if (length(why)) why else utils::tail(lines, 10)),
               collapse = "\n")
  msg <- gsub("file://", "", msg, fixed = TRUE)
  msg <- gsub("(?<![\\w:/.~-])~?(?:[A-Za-z]:)?[\\\\/](?:[^\\\\/\\s'\"`]+[\\\\/])+([^\\\\/\\s'\"`]+)",
              "\\1", msg, perl = TRUE)
  if (!nzchar(msg)) msg <- "The report was not built, and nothing was printed about why."
  if (nchar(msg) > 2000) msg <- paste0("…", substr(msg, nchar(msg) - 1999, nchar(msg)))
  msg
}

# The report's HTML, built in a child process that is stopped, with pandoc
# and anything else it started, when .report_seconds() are up. Returns
# list(html, timed_out, build): html is "" when the report could not be
# built; build says how long it was allowed and took, in seconds, and, when
# no report came out before the time was up, why (.report_build_error()). The
# child's printed output goes to a file, not to a pipe no one reads (callr's
# default), so a child that prints much is not held up waiting for a reader.
.render_in_time <- function(full, paper, report_type, job_dir) {
  secs <- .report_seconds(job_dir)
  build <- list(seconds_allowed = round(secs), seconds_taken = 0, timed_out = FALSE)
  if (secs < 30) {
    build$timed_out <- TRUE
    build$error <- "Less than 30 seconds of the job's time were left for the report."
    return(list(html = "", timed_out = TRUE, build = build))
  }
  log <- tempfile("report_build_", fileext = ".log")
  on.exit(unlink(log), add = TRUE)
  start <- Sys.time()
  p <- callr::r_bg(function(dir, full, paper, report_type) {
    setwd(dir)
    source("worker.R")
    if (identical(report_type, "checklist")) render_checklist_html(full, paper)
    else render_report_html(full, paper)
  }, args = list(dir = WORKER_DIR, full = full, paper = paper, report_type = report_type),
  stdout = log, stderr = "2>&1", supervise = TRUE)
  p$wait(timeout = secs * 1000)
  timed_out <- p$is_alive()
  if (timed_out) p$kill_tree()
  build$seconds_taken <- round(as.numeric(difftime(Sys.time(), start, units = "secs")))
  build$timed_out <- timed_out
  if (timed_out) return(list(html = "", timed_out = TRUE, build = build))
  failed <- ""
  html <- tryCatch(p$get_result(), error = function(e) {
    failed <<- conditionMessage(e)
    message("report not rendered: ", failed)
    ""
  })
  html <- if (is.character(html) && length(html) == 1 && !is.na(html)) html else ""
  if (!nzchar(html)) build$error <- .report_build_error(log, failed)
  list(html = html, timed_out = FALSE, build = build)
}

# Atomic status update: other processes (api.R) read status.json at any time.
.set_status <- function(job_dir, ...) {
  path <- file.path(job_dir, "status.json")
  st <- if (file.exists(path)) jsonlite::read_json(path) else list()
  new <- list(...)
  st[names(new)] <- new
  tmp <- tempfile(tmpdir = job_dir)
  jsonlite::write_json(st, tmp, auto_unbox = TRUE, null = "null")
  file.rename(tmp, path)
  invisible(st)
}

# The time by which a job's code must be done (reproducibility_check's
# total_timeout as a clock time, metacheck 0.4.1.5 and later): the job's time
# limit (api.R gives it as METACHECK_JOB_LIMIT_MINUTES) from its start, minus
# CODE_REPORT_MINUTES for the checks after the code and the report, so a job
# whose code runs long still returns its report (metacheck #523). NULL without
# a limit or with an older metacheck, which then keeps its own default.
CODE_REPORT_MINUTES <- 10
.code_deadline <- function(job_dir) {
  limit <- suppressWarnings(as.numeric(Sys.getenv("METACHECK_JOB_LIMIT_MINUTES")))
  if (is.na(limit) || utils::packageVersion("metacheck") < "0.4.1.5") return(NULL)
  started <- tryCatch(jsonlite::read_json(file.path(job_dir, "status.json"))$started,
                      error = function(e) NULL)
  start <- if (is.null(started)) NA else as.POSIXct(started, format = "%Y-%m-%dT%H:%M:%S%z")
  if (is.na(start)) start <- Sys.time()
  start + (limit - CODE_REPORT_MINUTES) * 60
}

# TRUE in the metacheck Docker image (scienceverse/metacheck_platform_docker),
# which runs this interface on the user's own computer.
.local <- function() identical(tolower(Sys.getenv("METACHECK_LOCAL")), "true")

# On the user's own computer, Ollama is a program they start themselves: TRUE
# when it answers and has the model (as ollama_problem() in app/app.R).
.ollama_ready <- function() {
  tags <- tryCatch(
    httr2::request(Sys.getenv("OLLAMA_BASE_URL")) |> httr2::req_url_path_append("api", "tags") |>
      httr2::req_timeout(3) |> httr2::req_perform() |> httr2::resp_body_json(),
    error = function(e) NULL)
  names <- vapply(tags$models, function(m) m$name %||% "", character(1))
  Sys.getenv("METACHECK_LLM_MODEL") %in% c(names, sub(":latest$", "", names))
}

# How the code of a repository is run: in the Docker sandbox of this server
# (METACHECK_SANDBOX=on), or, in the metacheck Docker image
# (METACHECK_SANDBOX=process), as a process inside that container, which is
# then the boundary: metacheck's sandbox = "process".
.code_sandbox <- function() {
  if (identical(Sys.getenv("METACHECK_SANDBOX"), "process")) "process" else "docker"
}

# extra: the checks that may use the model besides the power check: all of
# LLM_EXTRA_MODULES (llm_modules.R) for every job. A job's field `llm_checks`,
# which the preprint sites send, is still accepted and no longer needed.
.setup_llm <- function(extra = LLM_EXTRA_MODULES) {
  llm_cache(FALSE)
  if (nzchar(Sys.getenv("OLLAMA_BASE_URL")) && nzchar(Sys.getenv("METACHECK_LLM_MODEL")) &&
      (!.local() || .ollama_ready())) {
    options(metacheck.llm.vllm.base_url = paste0(Sys.getenv("OLLAMA_BASE_URL"), "/v1"))
    if (!nzchar(Sys.getenv("VLLM_API_KEY"))) Sys.setenv(VLLM_API_KEY = "ollama")
    llm_only_for_listed_modules(TRUE, extra)
    llm_model(paste0("vllm/", Sys.getenv("METACHECK_LLM_MODEL")))
    llm_max_calls(200L)
    # a model that reasons before it answers needs longer answers
    # (metacheck_llm_max_tokens)
    max_tokens <- suppressWarnings(as.integer(Sys.getenv("METACHECK_LLM_MAX_TOKENS")))
    if (!is.na(max_tokens) && max_tokens > 0) llm_max_tokens(max_tokens)
    # the power check tries the models of metacheck_llm_first_models first,
    # with this model as the fallback (llm_first.R)
    llm_first_wrap("web", extra)
  } else if (.local() && !nzchar(Sys.getenv("OLLAMA_BASE_URL")) &&
             nzchar(Sys.getenv("MISTRAL_API_KEY"))) {
    # On the user's own computer, without Ollama set up: Mistral with the
    # user's own key, given when installing (the model the paper report app
    # offers). Not when Ollama is set up but does not run, as the website then
    # says the paragraphs stay on the computer. Only on the user's computer:
    # on a server, a key in the environment is for the app alone.
    llm_only_for_listed_modules(TRUE)
    llm_model("mistral/mistral-medium-latest")
    llm_max_calls(200L)
  } else {
    llm_only_for_listed_modules(FALSE)
  }
}

# The PDF (or .docx) as bibr JSON: from bibr, or, when bibr fails, from the
# GROBID server in METACHECK_GROBID_URL (metacheck_grobid_url; TU/e's by
# default), through metacheck's own convert(). GROBID reads PDFs only and
# gives a less complete conversion, so the job records which one was used. A
# Word file is first made into a PDF by LibreOffice on this server
# (METACHECK_DOCX_URL; metacheck_docx_converter = local), when there is one.
# Returns list(json = <path>, converter = "bibr" | "grobid" | "word+grobid").
.convert_paper <- function(input, job_dir, ext, crossref, file_name) {
  bibr_error <- NULL
  if (!nzchar(Sys.getenv("BIBR_API_URL"))) {
    bibr_error <- "This server has no bibr server."
  } else if (!bibr_ready()) {
    # asked first (5 s), so a bibr that is switched off does not keep the
    # job waiting for the connection to time out
    bibr_error <- "The bibr server does not answer."
  } else {
    json <- tryCatch(bibr_convert(input, job_dir, crossref = crossref, file_name = file_name),
                     error = function(e) { bibr_error <<- conditionMessage(e); NULL })
    if (!is.null(json)) return(list(json = json, converter = "bibr"))
  }
  grobid <- Sys.getenv("METACHECK_GROBID_URL")
  if (!nzchar(grobid)) stop(bibr_error, call. = FALSE)
  from_word <- ext != ".pdf"
  if (from_word) {
    docx <- Sys.getenv("METACHECK_DOCX_URL")
    if (!nzchar(docx)) {
      stop(bibr_error, " GROBID reads only PDF files, and this is a Word file.", call. = FALSE)
    }
    .set_status(job_dir, step = "converting the Word file to PDF with LibreOffice")
    input <- tryCatch(.word_to_pdf(input, docx, job_dir),
                      error = function(e) stop(bibr_error, " ", conditionMessage(e), call. = FALSE))
    on.exit(unlink(input), add = TRUE)
  }
  .set_status(job_dir, step = paste0(
    "converting the PDF with GROBID",
    if (crossref) " and looking up the references at Crossref" else "",
    if (nzchar(Sys.getenv("BIBR_API_URL"))) " (bibr could not convert it)" else ""))
  # With crossref (asked for by the visitor, and always by the PsyArXiv
  # reports), metacheck completes the reference list at Crossref, as bibr
  # does; when that lookup fails, the PDF is converted again without it.
  grobid_convert <- function(lookup) {
    metacheck::convert(input, job_dir, method = "grobid", api_url = grobid,
                       keep_xml = FALSE, crossref_lookup = lookup)
  }
  # On the user's own computer (the metacheck Docker installation, no bibr),
  # GROBID is the only converter: say which GROBID failed and what to do.
  grobid_failed <- function(detail = "") {
    if (.local() && !nzchar(Sys.getenv("BIBR_API_URL"))) {
      remote <- !identical(grobid, Sys.getenv("GROBID_LOCAL_URL"))
      stop("The GROBID server at ", grobid, " could not convert the PDF", detail, ".",
           if (remote) paste(" It may be unavailable for a while: try again later, or switch on",
                             "GROBID on this computer (see the README of",
                             "scienceverse/metacheck_platform_docker).")
           else " If Metacheck has just started, wait a minute (GROBID starts more slowly) and try again.",
           call. = FALSE)
    }
    stop(bibr_error, " The GROBID server could not convert it either", detail, ".", call. = FALSE)
  }
  grobid_error <- NULL
  json <- tryCatch(
    if (crossref) tryCatch(grobid_convert(TRUE), error = function(e) grobid_convert(FALSE))
    else grobid_convert(FALSE),
    error = function(e) { grobid_error <<- paste0(" (", conditionMessage(e), ")"); NULL })
  if (length(json) == 1 && !is.na(json) && file.exists(json)) {
    return(list(json = json, converter = if (from_word) "word+grobid" else "grobid"))
  }
  # A PDF without a text layer cannot be converted by any GROBID: say so, rather
  # than pass on GROBID's "Internal Server Error"
  if (!from_word && .pdf_no_text(input)) {
    stop("The PDF has no text layer: no page holds text that can be selected, as in a ",
         "scan saved as images, or a PDF printed with its text as shapes. GROBID cannot ",
         "read it. Send a PDF with selectable text, or run text recognition (OCR) on it first.",
         call. = FALSE)
  }
  # The backup when an external GROBID fails (METACHECK_CONVERT_BACKUP=surf,
  # set by the metacheck Docker installation): metacheck's server on SURF
  # Research Cloud, through metacheck's own convert_bibr(). Not when the
  # GROBID is the installation's own, which the user chose to keep PDFs on
  # their computer.
  if (identical(Sys.getenv("METACHECK_CONVERT_BACKUP"), "surf") && !from_word &&
      !identical(grobid, Sys.getenv("GROBID_LOCAL_URL"))) {
    .set_status(job_dir, step = "converting the PDF on metacheck's server on SURF Research Cloud (the GROBID server did not answer)")
    json <- tryCatch(metacheck::convert_bibr(input, job_dir, backend = "surf"),
                     error = function(e) { grobid_error <<- paste0(grobid_error,
                       "; metacheck's server on SURF Research Cloud could not convert it either (",
                       conditionMessage(e), ")"); NULL })
    if (length(json) == 1 && !is.na(json) && file.exists(json)) {
      return(list(json = json, converter = "surf"))
    }
  }
  grobid_failed(grobid_error %||% "")
}

# Whether a PDF has no text layer: pdftools finds no letter on any page, as in a
# scan saved as images, or a PDF printed with its text drawn as shapes
# ("Microsoft: Print To PDF"). GROBID answers such a PDF with "Internal Server
# Error" (PsyArXiv 4nt6p_v2 and EdArXiv 3wzuq_v1, 2026-12-12: no letter on 31 and
# 22 pages; ordinary preprints have thousands). Asked only after GROBID failed.
# FALSE when pdftools is not installed or cannot read the file.
.pdf_no_text <- function(path) {
  if (!requireNamespace("pdftools", quietly = TRUE)) return(FALSE)
  txt <- tryCatch(pdftools::pdf_text(path), error = function(e) NULL)
  length(txt) > 0 && !any(grepl("[[:alpha:]]", txt))
}

# A Word file as a PDF, made by LibreOffice on this server (Gotenberg's
# /forms/libreoffice/convert, at METACHECK_DOCX_URL); returns the PDF's path.
.word_to_pdf <- function(input, docx_url, job_dir) {
  pdf <- file.path(job_dir, "input-from-word.pdf")
  resp <- tryCatch(
    httr2::request(paste0(sub("/+$", "", docx_url), "/forms/libreoffice/convert")) |>
      httr2::req_body_multipart(files = curl::form_file(input)) |>
      httr2::req_timeout(300) |>
      httr2::req_error(is_error = function(r) FALSE) |>
      httr2::req_perform(path = pdf),
    error = function(e) {
      stop("LibreOffice could not make a PDF of the Word file (", conditionMessage(e), ").", call. = FALSE)
    })
  if (httr2::resp_status(resp) != 200 || !identical(readBin(pdf, "raw", 4), charToRaw("%PDF"))) {
    unlink(pdf)
    stop("LibreOffice could not make a PDF of the Word file (HTTP ", httr2::resp_status(resp), ").",
         call. = FALSE)
  }
  pdf
}

# A Word file (.docx) or an XML file (JATS, such as a publisher's or Quarto's
# `format: jats`; Elsevier, Wiley and the other XML formats metacheck knows),
# read by metacheck itself (metacheck::read(), from metacheck 0.5.1 on for
# .docx), without bibr or GROBID: it reads the document's own structure and
# its citation manager's references, which a PDF made of it would lose. With
# `crossref`, the reference list is matched at Crossref (add_bib_match()), as
# GROBID's conversion does (metacheck's grobid_to_bibr()); when that lookup
# fails, the paper is used without it. Returns the paper.
.read_paper <- function(input, job_dir, input_kind, name, crossref) {
  what <- if (identical(input_kind, "docx")) "the Word file" else "the XML file"
  .set_status(job_dir, step = paste("reading", what, "with metacheck"))
  # read() does not stop on a file it cannot read: it warns ("Could not read
  # input.docx: <reason>") and returns an empty list of papers, which then
  # failed later at paper_write() with a message about the paper's format;
  # the reason is kept from the warning and given here
  reasons <- character(0)
  paper <- withCallingHandlers(
    tryCatch(metacheck::read(input), error = function(e) {
      stop("metacheck could not read ", what, " (", conditionMessage(e), ").", call. = FALSE)
    }),
    warning = function(w) {
      m <- conditionMessage(w)
      if (startsWith(m, "Could not read ")) reasons <<- c(reasons, sub("^Could not read [^:]*: ", "", m))
    })
  if (!inherits(paper, "scivrs_paper")) {
    stop("metacheck could not read ", what, " (",
         if (length(reasons)) paste(reasons, collapse = "; ") else "no paper was found in it",
         ").", call. = FALSE)
  }
  # the upload is saved as input.docx or input.xml; the paper is named after
  # the uploaded file, as bibr names it (job$name is its name without extension)
  if (nzchar(name %||% "")) {
    paper$paper_id <- name
    if (!is.null(paper$info$file_name)) paper$info$file_name <- paste0(name, ".", input_kind)
  }
  if (crossref) {
    .set_status(job_dir, step = "looking up the references at Crossref")
    paper <- tryCatch(metacheck::add_bib_match(paper), error = function(e) paper)
  }
  paper
}

# A line at the top of an HTML report saying what converted the PDF; none
# when metacheck read a Word or XML file itself (converter "metacheck").
.add_converter_note <- function(html, converter) {
  if (is.null(converter) || identical(converter, "metacheck") || !nzchar(html)) return(html)
  note <- if (identical(converter, "word+grobid")) {
    paste("The Word file was made into a PDF by LibreOffice, and the PDF was converted by GROBID.",
          "GROBID's conversion is less complete than bibr's, so some checks may find less.")
  } else if (identical(converter, "grobid") && !nzchar(Sys.getenv("BIBR_API_URL"))) {
    paste("The PDF was converted by GROBID.",
          "GROBID's conversion is less complete than bibr's, so some checks may find less.")
  } else if (identical(converter, "grobid")) {
    paste("The PDF was converted by a GROBID server, because bibr could not convert it.",
          "GROBID's conversion is less complete than bibr's, so some checks may find less.")
  } else if (identical(converter, "surf")) {
    paste("The PDF was converted by metacheck's server on SURF Research Cloud (the Netherlands),",
          "because the GROBID server at", Sys.getenv("METACHECK_GROBID_URL"), "could not convert it.")
  } else {
    "The PDF was converted by bibr."
  }
  div <- paste0('<div class="metacheck-converter" style="margin:8px auto;max-width:1200px;',
                'padding:6px 12px;font-size:0.9em;border-left:4px solid ',
                if (converter %in% c("grobid", "word+grobid")) "#c77700" else "#999", ';">', note, '</div>')
  sub("(<body[^>]*>)", paste0("\\1", div), html)
}

# What one job's code may use in the Docker sandbox (metacheck_sandbox_cpus and
# metacheck_sandbox_memory, which the playbook writes into the web interface's
# service); the guard holds the same limits and never allows more.
.sandbox_limits <- function() {
  num <- function(var, default) {
    x <- suppressWarnings(as.numeric(Sys.getenv(var)))
    if (is.na(x) || x <= 0) default else x
  }
  list(cpus = num("METACHECK_SANDBOX_CPUS", 4),
       memory_gb = num("METACHECK_SANDBOX_MEMORY_MB", 16384) / 1024)
}

# metacheck's settings for the Docker sandbox, for every job that runs code
# (do_repocheck() twice, .run_paper_code()). Set in one place: a place that
# missed the user made every container of the PsyArXiv reports be refused.
# The guard runs every container as 1000:1000 and refuses another user;
# metacheck (0.4.3.7 and later) otherwise asks for the user running R on
# Linux, here shiny. The packages go in a folder, not a Docker volume: the
# guard refuses `docker volume` and mounts its own folder for the job instead.
# tests/guard/capture.R takes this function from this file.
.sandbox_options <- function() {
  options(metacheck.docker_resource_limits = .sandbox_limits(),
          metacheck.docker_user = "1000:1000", metacheck.docker_lib_volume = FALSE)
}

# The repository check app's code, in its own environment: its report and
# progress files, plus the limits, module list and .zip helpers defined in its
# app.R (taken by name, without running the app itself).
.repocheck_env <- function() {
  dir <- "metacheck-repocheck"
  env <- new.env(parent = globalenv())
  for (f in c("render_report.R", "brief_report.R", "shiny_progress.R")) {
    sys.source(file.path(dir, f), envir = env)
  }
  wanted <- c("MAX_UPLOAD_MB", "MAX_EXTRACTED_MB", "MAX_ZIP_FILES", "MAX_FILE_MB",
              "MAX_DOWNLOAD_MB", "MODULES", "MODULE_LABELS", "check_zip", "extract_zip",
              "explain_error", "normalise_repo_url", "download_args")
  for (e in parse(file.path(dir, "app.R"), keep.source = FALSE)) {
    if (is.call(e) && identical(e[[1]], as.name("<-")) && is.name(e[[2]]) &&
        as.character(e[[2]]) %in% wanted) {
      eval(e, env)
    }
  }
  missing <- setdiff(wanted, ls(env))
  if (length(missing)) stop("The repository check app no longer defines: ", paste(missing, collapse = ", "))
  env
}

# Strip query parameters, fragments, and control characters from a URL before
# placing it in display titles/subtitles so view-only tokens never leak into
# saved or shared reports while the full URL is retained for fetching.
.clean_display_url <- function(url) {
  sub("[?#].*$", "", gsub("[[:cntrl:]]+", "", as.character(url %||% "")))
}

# Stage a repocheck job's input (URL, intact zip for tue_datamanager_check, or
# unpacked directory) and return the paper, module args, repo_dir, and whether
# the caller's working directory was changed to `repo`.
.stage_repocheck_input <- function(job_dir, job, input, repo, rc,
                                   set_status = .set_status) {
  if (identical(job$input_kind, "url")) {
    # A link to an online repository: metacheck fetches the public files
    # itself (as the repository check app does), at most MAX_FILE_MB per file
    # and MAX_DOWNLOAD_MB per repository, into this job's cache folder.
    url <- rc$normalise_repo_url(job$url)
    paper <- metacheck::test_paper(text = url, url = url)
    paper$info$title <- .clean_display_url(url)
    fetch <- rc$download_args
    args <- list(code_check = fetch, data_check = fetch)
    if (tryCatch("check_ownership" %in% names(metacheck::module_info("repo_check")$arg_defaults),
                 error = function(e) FALSE)) {
      args$repo_check <- list(check_ownership = FALSE)
    }
    return(list(
      paper = paper, args = args,
      code_place = c(list(local_only = FALSE), fetch),
      repo_dir = NULL, chdir = FALSE
    ))
  }
  if (length(job$modules) && identical(job$modules[[1]], "tue_datamanager_check") &&
      identical(job$input_source, "zip")) {
    # A .zip chosen directly by the user for tue_datamanager_check: validate
    # zip safety limits first, then stage a copy of the .zip so the module
    # sees pkg$zipped = TRUE and outer junk (e.g. __MACOSX) while keeping
    # `input` intact until job completion so .restart_job() can recover if
    # the worker dies mid-run.
    set_status(job_dir, step = "checking the .zip file")
    rc$check_zip(input)
    title <- if (nzchar(job$name %||% "")) job$name else "data and code folder"
    zip_base <- sub("\\.zip$", "", title, ignore.case = TRUE)
    zip_base <- gsub("[/\\\\[:cntrl:]]", "_", zip_base)
    if (zip_base %in% c("", ".", "..")) zip_base <- "package"
    if (identical(zip_base, "modules")) zip_base <- "modules_folder"
    zip_name <- paste0(zip_base, ".zip")
    dir.create(repo)
    if (!file.copy(input, file.path(repo, zip_name), overwrite = TRUE)) {
      stop("Could not stage the uploaded .zip file.", call. = FALSE)
    }
    paper <- metacheck::test_paper()
    paper$info$title <- title
    return(list(
      paper = paper,
      args = list(repo_check = list(local_path = zip_name, local_only = TRUE)),
      code_place = list(local_path = zip_name, local_only = TRUE),
      repo_dir = zip_name, chdir = TRUE
    ))
  }
  # A .zip of a folder: checked, unpacked, and checked from inside repo/.
  set_status(job_dir, step = "checking the .zip file")
  rc$check_zip(input)
  set_status(job_dir, step = "unpacking the .zip file")
  title <- if (nzchar(job$name %||% "")) job$name else "data and code folder"
  unpacked <- rc$extract_zip(input, file.path(job_dir, "unpacked"))
  unlink(input)
  # The report names the folder by the path it is given, so the check runs
  # from inside repo/ on a folder named after the upload (or after the
  # folder the .zip wraps everything in), not on the full server path.
  folder <- if (normalizePath(unpacked) == normalizePath(file.path(job_dir, "unpacked"))) title else basename(unpacked)
  folder <- gsub("[/[:cntrl:]]", "_", folder)
  if (folder %in% c("", ".", "..")) folder <- "folder"
  # metacheck looks for a module in ./modules/ before the installed ones
  # (module_find()), and the check runs from inside repo/: an upload named
  # modules.zip holding tue_datamanager_check.R would run its own code
  # outside the sandbox. So the folder is never called "modules".
  if (identical(folder, "modules")) folder <- "modules_folder"
  dir.create(repo)
  file.rename(unpacked, file.path(repo, folder))
  unlink(file.path(job_dir, "unpacked"), recursive = TRUE)
  paper <- metacheck::test_paper()
  paper$info$title <- title
  list(
    paper = paper,
    args = list(repo_check = list(local_path = folder, local_only = TRUE)),
    code_place = list(local_path = folder, local_only = TRUE),
    repo_dir = folder, chdir = TRUE
  )
}

do_repocheck <- function(job_dir, job) {
  rc <- .repocheck_env()
  input <- file.path(job_dir, job$input_file)
  repo <- file.path(job_dir, "repo")
  on.exit(unlink(c(input, repo, file.path(job_dir, c("unpacked", "cache", "progress.txt"))),
                 recursive = TRUE), add = TRUE)
  tryCatch({
    staged <- .stage_repocheck_input(job_dir, job, input, repo, rc)
    if (isTRUE(staged$chdir)) {
      old_wd <- setwd(repo)
      on.exit(setwd(old_wd), add = TRUE, after = FALSE)
    }
    paper <- staged$paper
    args <- staged$args
    code_place <- staged$code_place
    repo_dir <- staged$repo_dir
    rc$ensure_quarto()
    # metacheck's progress messages go to progress.txt, which api.R shows as
    # the job's step.
    options(shiny_progress_file = file.path(job_dir, "progress.txt"),
            metacheck.repo_cache.dir = file.path(job_dir, "cache"))
    # no language model: only the power check may use it (llm_modules.R)
    llm_only_for_listed_modules(FALSE)
    if (length(job$modules)) {
      # An installed module (api.R allows only those: INSTALLED_MODULES), such
      # as tue_datamanager_check: run on the unpacked folder or the link, with
      # its own full report. It runs the metacheck modules it needs itself.
      # No language model, also not for the module's own calls: only the
      # power check may use it (llm_modules.R). metacheck's default model is
      # the local Ollama, which tue_datamanager_check would use, so the model
      # is cleared too.
      llm_cache(FALSE)
      llm_model(NULL)
      if (.local()) {
        # tue_datamanager_check converts documents with TU/e's GROBID, and with
        # the SURF server when that fails. On the user's own computer, with
        # the installation's GROBID; the SURF server only with an external
        # GROBID and the SURF backup set (METACHECK_CONVERT_BACKUP=surf), so
        # nothing leaves the computer when the user chose their own GROBID.
        grobid <- Sys.getenv("METACHECK_GROBID_URL")
        options(tdc.grobid_url = grobid,
                tdc.bibr_fallback = identical(Sys.getenv("METACHECK_CONVERT_BACKUP"), "surf") &&
                  !identical(grobid, Sys.getenv("GROBID_LOCAL_URL")))
      }
      m <- job$modules[[1]]
      # an unpacked .zip, or a link (checked by api.R: public addresses only),
      # whose files the module fetches itself (100 MB per file, 500 MB in all)
      margs <- list(local_path = if (identical(job$input_kind, "url")) job$url else repo_dir,
                    readme_revised_dir = job_dir)
      if (is.logical(job$human_participants) && length(job$human_participants) == 1 &&
          !is.na(job$human_participants)) {
        margs$human_participants <- job$human_participants
      }
      if (isTRUE(job$run_code)) {
        # the module runs the code with metacheck's reproducibility check, as
        # for a repository check: in the Docker sandbox, installing missing
        # CRAN and PyPI packages first, at most 5 minutes per script (see below)
        margs$run_code <- TRUE
        margs$run_args <- list(sandbox = .code_sandbox(), install_missing = TRUE,
                               docker_use_declared_version = FALSE, timeout = 300)
        deadline <- .code_deadline(job_dir)
        if (!is.null(deadline)) margs$run_args$total_timeout <- deadline
        .sandbox_options()
        Sys.umask("000")   # see below: the sandbox's user writes into these folders
      }
      rc$use_shiny_progress()
      .set_status(job_dir, step = sprintf("running %s", m))
      # the checklist report: what to fix and to improve first, with what was
      # found and what to do on separate lines (metacheck 0.4.0.6)
      metacheck::report(paper, modules = m, output_file = file.path(job_dir, "result.html"),
                        report_type = "checklist",
                        args = stats::setNames(list(margs), m))
      unlink(file.path(job_dir, "progress.txt"))
      .set_status(job_dir, status = "done", step = "done", finished = .now(),
                  result_type = "text/html; charset=utf-8")
      return(invisible())
    }
    modules <- rc$MODULES
    labels <- rc$MODULE_LABELS[rc$MODULES]
    if (isTRUE(job$run_code)) {
      # metacheck's reproducibility check, running the code: always in the
      # Docker sandbox (api.R gave this process the guard's `docker` and a
      # temporary folder on the sandbox file system), installing missing CRAN
      # and PyPI packages first (the guard's install container is the only one
      # with the network; the code runs without it), at most 5 minutes per script.
      modules <- c(modules, "reproducibility_check")
      labels <- c(labels, reproducibility_check = "Running the R and Python code in the sandbox")
      args$reproducibility_check <- c(list(
        execute = TRUE, sandbox = .code_sandbox(), install_missing = TRUE,
        docker_use_declared_version = FALSE, timeout = 300), code_place)
      deadline <- .code_deadline(job_dir)
      if (!is.null(deadline)) args$reproducibility_check$total_timeout <- deadline
      .sandbox_options()
      # The sandbox's user (an unused id on this server) must be able to write
      # into the folders metacheck makes for it; they lie inside this job's
      # own folder on the sandbox file system, which only this server's
      # shiny user and root can reach.
      Sys.umask("000")
    }
    rc$use_shiny_progress()
    rc$shiny_progress_modules(labels, from = 0.1, to = 0.9)
    if (identical(job$report_type, "checklist")) {
      # metacheck's checklist report (what to fix and to improve first), as the
      # ResearchBox page asks for, instead of the app's brief report
      metacheck::report(paper, modules = modules, output_file = file.path(job_dir, "result.html"),
                        report_type = "checklist", args = args)
    } else {
      rc$render_brief_report(paper, modules, file.path(job_dir, "result.html"), args = args)
    }
  }, error = function(e) stop(rc$explain_error(conditionMessage(e)), call. = FALSE))
  unlink(file.path(job_dir, "progress.txt"))
  .set_status(job_dir, status = "done", step = "done", finished = .now(),
              result_type = "text/html; charset=utf-8")
}

# A paper with "run the code" ticked: the chosen modules, then the paper's
# repository through the links in the paper (repo_check, code_check,
# data_check) and metacheck's reproducibility check, which runs the code in the
# Docker sandbox (as for a repository check) and compares the statistics it
# prints with those in the paper. Run as one chain (report_module_run), so
# each module gets the results of the ones before it; progress through
# metacheck's progress code, as in the repository check.
#
# `keep_files`: also keep the files the modules downloaded and the folders the
# code ran in, as files.zip (.zip_job_files()); the sandbox folder they are in
# is deleted when the job ends (api.R, .sandbox_cleanup()).
#
# codebook_check, when it is asked for, runs in the chain after data_check and
# code_check, whose results it uses. (Before, it ran ahead of them with the
# other modules and so ran data_check itself: the data were read twice.)
#
# scale_check (metacheck 0.6.0.1 and later), when it is asked for, runs after
# codebook_check and reports the scales codebook_check found: codebook_check
# then runs with extract_scales, and leaves the scales out of its own report
# (scale_report = FALSE).
#
# `rocrate`: also describe the paper's files in an RO-Crate, from the results
# of the chain (.write_rocrate()). The crate holds the scales in the data, so
# codebook_check then runs with extract_scales (and scale_report = FALSE, so
# its report stays as it is), also when it was not asked for; its result is
# then left out of the job's results. `name` is the crate's name.
#
# `run = FALSE` (a job with rocrate but without run_code, issue #63): the same
# chain without reproducibility_check, so the paper's repositories are
# downloaded and checked and the crate is written, but no code runs and the
# sandbox is not used; files.zip then holds only downloaded/. The corpus runs
# for the Scienceverse Database work this way: running the code is slow, and
# the crate does not need it.
.run_paper_code <- function(paper, modules, job_dir, keep_files = FALSE, rocrate = FALSE, name = NULL,
                            run = TRUE) {
  rc <- .repocheck_env()
  codebook_asked <- "codebook_check" %in% modules
  scales_asked <- "scale_check" %in% modules
  with_scales <- scales_asked || isTRUE(rocrate)
  chain <- c("repo_check", "code_check", "data_check",
             if (codebook_asked || with_scales) "codebook_check",
             if (scales_asked) "scale_check", if (run) "reproducibility_check")
  modules <- c(setdiff(modules, chain), chain)
  fetch <- rc$download_args
  args <- list(code_check = fetch, data_check = fetch)
  if (run) {
    args$reproducibility_check <- c(list(
      execute = TRUE, sandbox = .code_sandbox(), install_missing = TRUE,
      docker_use_declared_version = FALSE, timeout = 300, local_only = FALSE,
      keep_sandbox = isTRUE(keep_files)), fetch)
  }
  if (with_scales) {
    args$codebook_check <- list(extract_scales = TRUE)
    # (an older metacheck's codebook_check reports the scales itself)
    if ("scale_report" %in% names(metacheck::module_info("codebook_check")$arg_defaults))
      args$codebook_check$scale_report <- FALSE
  }
  # (the files the code made, from the result of the reproducibility check)
  full <- NULL
  if (isTRUE(keep_files))
    on.exit(.zip_job_files(job_dir, full[["reproducibility_check"]][["artifacts"]]), add = TRUE)
  if (run) {
    deadline <- .code_deadline(job_dir)
    if (!is.null(deadline)) args$reproducibility_check$total_timeout <- deadline
  }
  progress <- file.path(job_dir, "progress.txt")
  on.exit(unlink(c(progress, file.path(job_dir, "cache")), recursive = TRUE), add = TRUE)
  options(shiny_progress_file = progress,
          metacheck.repo_cache.dir = file.path(job_dir, "cache"))
  if (run) {
    .sandbox_options()
    Sys.umask("000")   # see do_repocheck(): the sandbox's user writes into these folders
  }
  labels <- vapply(modules, function(m) {
    tryCatch(metacheck::module_info(m)$title, error = function(e) m) %||% m
  }, character(1))
  if (run) labels["reproducibility_check"] <- "Running the code of the paper's repository in the sandbox"
  rc$use_shiny_progress()
  rc$shiny_progress_modules(stats::setNames(labels, modules), from = 0.1, to = 0.9)
  full <- metacheck::report_module_run(paper, modules, args)
  # before the files are moved into files.zip (.zip_job_files(), on exit)
  if (isTRUE(rocrate)) .write_rocrate(full, paper, job_dir, name)
  if (with_scales && !codebook_asked) full[["codebook_check"]] <- NULL
  full
}

# rocrate.zip for a check with `rocrate` (.run_paper_code()): the RO-Crate that
# describes the files of the paper's repositories (ro-crate-metadata.json:
# every file with its size and hash, the variables of the data files, the
# scales, the licence, the paper), each scale in the OpenScales format
# (openscales/<code>/<code>.osd), and parts.rds, the parts the crate was
# written from, with which metacheck writes it again later without the files
# (metacheck::repo_file_metadata(parts = , checks = FALSE)). Written from the
# results of the checks that have just run (`full`), so nothing is read or
# checked a second time; the files' hashes are taken from metacheck's session
# folder of downloads, which is why this comes before .zip_job_files(). The
# crate also describes the experimental tasks in the trial-level files
# (metacheck's `tasks`, metacheck 0.6.1.2 and later; an older metacheck writes
# the crate without them). The result goes in status.json as `rocrate`:
# "kept" (with its size, the numbers of files, scales and tasks the crate
# describes, and `files_listed`, the number of files the repositories list),
# "none" (the paper links to no files) or "failed". Never stops the job: the
# report does not depend on it.
ROCRATE_ZIP_SECONDS <- 60
.write_rocrate <- function(full, paper, job_dir, name = NULL) {
  out <- file.path(job_dir, "rocrate.zip")
  stage <- file.path(tempdir(), "rocrate")
  on.exit(unlink(stage, recursive = TRUE), add = TRUE)
  info <- tryCatch({
    .set_status(job_dir, step = "describing the files in an RO-Crate")
    listed <- full[["repo_check"]]$table
    if (!"results" %in% names(formals(metacheck::repo_file_metadata))) {
      list(status = "failed", error = "the installed metacheck cannot write an RO-Crate from results (needs 0.6.0.1 or later)")
    } else if (!is.data.frame(listed) || !nrow(listed)) {
      list(status = "none")
    } else {
      session <- getOption("metacheck.repo_cache.session_dir", file.path(tempdir(), "metacheck-repo-files"))
      dir.create(session, recursive = TRUE, showWarnings = FALSE)
      meta_args <- list(session, stage, paper = paper, results = full,
                        name = if (nzchar(name %||% "")) name,
                        parts = file.path(stage, "parts.rds"), quiet = TRUE)
      if ("tasks" %in% names(formals(metacheck::repo_file_metadata))) meta_args$tasks <- TRUE
      crate <- do.call(metacheck::repo_file_metadata, meta_args)
      # the downloaded files the crate describes: not the scales' .osd files,
      # which are files of the crate itself, nor the files the repositories
      # list that were not downloaded (described from the list alone)
      graph <- jsonlite::read_json(crate)[["@graph"]]
      described <- sum(vapply(graph, function(e) "File" %in% unlist(e[["@type"]]) &&
                                !startsWith(as.character(e[["@id"]] %||% ""), "openscales/") &&
                                !isFALSE(e[["metacheck:downloaded"]]), logical(1)))
      z <- processx::run("zip", c("-r", "-q", out, "."), wd = stage, error_on_status = FALSE,
                         timeout = ROCRATE_ZIP_SECONDS)
      if (z$status != 0 || !file.exists(out)) {
        unlink(out)
        list(status = "failed", error = trimws(paste(z$stderr, z$stdout)))
      } else {
        list(status = "kept", size = file.size(out), files = described, files_listed = nrow(listed),
             scales = length(full[["codebook_check"]]$scales_osd),
             tasks = sum(vapply(graph, function(e) "metacheck:Task" %in% unlist(e[["@type"]]), logical(1))))
      }
    }
  }, error = function(e) {
    unlink(out)
    list(status = "failed", error = conditionMessage(e))
  })
  .set_status(job_dir, rocrate = info)
  invisible(info)
}

# The files.zip of an earlier check (api.R: the upload field `downloaded`,
# saved as input.downloaded.zip): the files in its downloaded/ folder go into
# metacheck's session folder of downloads, which has the same layout
# (<repository>/<path in the repository>). metacheck uses a file it finds
# there instead of fetching it again (repo_download_files(): `already`), and
# fetches the files that are not there as usual. The run/ folders are left
# out. Unpacked on the sandbox file system (R's temporary folder, like the
# session folder), only names inside downloaded/, with the repository check's
# limits on the number of files and on safe paths, and at most
# 3 * MAX_KEEP_FILES_MB unpacked (what a files.zip can hold). Never stops the
# job: anything wrong, and the files are fetched as without it. Returns what
# was done, for the result: "used" (with the number of files), "empty" or
# "failed" (with the reason).
.use_downloaded <- function(job_dir) {
  zip <- file.path(job_dir, "input.downloaded.zip")
  if (!file.exists(zip)) return(NULL)
  on.exit(unlink(zip), add = TRUE)
  stage <- file.path(tempdir(), "earlier_downloads")
  on.exit(unlink(stage, recursive = TRUE), add = TRUE)
  tryCatch({
    .set_status(job_dir, step = "unpacking the earlier downloaded files")
    listing <- utils::unzip(zip, list = TRUE)
    files <- listing$Name[startsWith(listing$Name, "downloaded/") & !grepl("/$", listing$Name)]
    if (!length(files)) return(list(status = "empty"))
    if (length(files) > 20000) stop(sprintf("%d files; at most 20000 are used", length(files)), call. = FALSE)
    if (any(grepl("(^|[/\\\\])\\.\\.([/\\\\]|$)", files) | grepl("^([/\\\\]|[A-Za-z]:)", files))) {
      stop("unsafe file paths", call. = FALSE)
    }
    mb <- sum(listing$Length[listing$Name %in% files], na.rm = TRUE) / 1024^2
    if (mb > 3 * MAX_KEEP_FILES_MB) stop(sprintf("%.0f MB unpacked; at most %d MB are used", mb, 3 * MAX_KEEP_FILES_MB), call. = FALSE)
    utils::unzip(zip, files = files, exdir = stage)
    session <- getOption("metacheck.repo_cache.session_dir", file.path(tempdir(), "metacheck-repo-files"))
    dir.create(session, recursive = TRUE, showWarnings = FALSE)
    options(metacheck.repo_cache.session_dir = session)
    # one folder per repository; both on the sandbox file system, so moved
    for (r in list.files(file.path(stage, "downloaded"), full.names = TRUE)) {
      to <- file.path(session, basename(r))
      if (!file.exists(to)) file.rename(r, to)
    }
    list(status = "used", files = length(files))
  }, error = function(e) {
    message("earlier downloaded files not used: ", conditionMessage(e))
    list(status = "failed", error = conditionMessage(e))
  })
}

# files.zip for a check with `keep_files` (.run_paper_code()): what the modules
# downloaded from the paper's repositories, as downloaded/<repository>/...
# (metacheck's session folder of downloads, and the lasting cache when a module
# used it), and each folder the reproducibility check ran the code in, as
# run/<n>/... (its repro_sandbox_ folders, kept with keep_sandbox), without the
# packages installed for the run (_lib, _pylib, _pylib2). The folders are moved
# into one folder first (all in R's temporary folder, on the sandbox file
# system), not linked: zip stores a link the code made as a link (-y), so it
# cannot pull in files from elsewhere on the server. Files the code made
# unreadable are left out.
#
# Only what is needed to run the checks again is kept (.keep_needed_files()):
# of downloaded/, the files metacheck::repo_files_to_store() chooses (no
# images, sound, video or documents the code does not read, which come with a
# repository downloaded as one archive; no archive stored twice, as an archive
# and unpacked), and of run/, the files the code made or changed, by the
# `artifacts` of the reproducibility check (stage after_run, status new or
# changed): the rest of run/ is copies of the downloaded files, which held 57 of
# the 179 GB of files.zip on pCloud in December 2026. Without `artifacts` (no
# code ran, the check failed) run/ is kept whole, and with a metacheck before
# 0.6.1.13 downloaded/ is.
#
# The result goes in status.json as `files`: "kept" (with its size and
# `left_out`, the number of files left out), "none", "too large" or "failed".
# Never stops the job: the report does not depend on it.
MAX_KEEP_FILES_MB <- 1024   # the zip, and the files before zipping at most 3 times that
# zipping comes after the code, within the 10 minutes the job keeps for its
# report (CODE_REPORT_MINUTES), so it may take at most 4 of them
KEEP_FILES_ZIP_SECONDS <- 240
.zip_job_files <- function(job_dir, artifacts = NULL) {
  out <- file.path(job_dir, "files.zip")
  info <- tryCatch({
    .set_status(job_dir, step = "keeping the downloaded files")
    stage <- file.path(tempdir(), "keep_files")
    dir.create(file.path(stage, "run"), recursive = TRUE, showWarnings = FALSE)
    dl <- getOption("metacheck.repo_cache.session_dir", file.path(tempdir(), "metacheck-repo-files"))
    if (dir.exists(dl)) file.rename(dl, file.path(stage, "downloaded"))
    cache <- file.path(job_dir, "cache")
    if (length(list.files(cache))) {
      dir.create(file.path(stage, "downloaded"), showWarnings = FALSE)
      file.copy(list.files(cache, full.names = TRUE), file.path(stage, "downloaded"),
                recursive = TRUE)
    }
    runs <- list.files(tempdir(), pattern = "^repro_sandbox_", full.names = TRUE)
    for (i in seq_along(runs)) file.rename(runs[i], file.path(stage, "run", i))
    left_out <- .keep_needed_files(stage, artifacts)
    # find and du do not follow links (list.files() would)
    excl <- c("-path", "./run/*/_lib", "-o", "-path", "./run/*/_pylib", "-o", "-path", "./run/*/_pylib2")
    any_file <- processx::run("find", c(".", "(", excl, ")", "-prune", "-o", "-type", "f", "-print", "-quit"),
                              wd = stage, error_on_status = FALSE)$stdout
    # (a size estimate: du leaves out any folder with these names)
    du <- processx::run("du", c("-s", "-b", "--exclude=_lib", "--exclude=_pylib", "--exclude=_pylib2", "."),
                        wd = stage, error_on_status = FALSE)$stdout
    bytes <- suppressWarnings(as.numeric(sub("\\s.*", "", du)))
    if (is.na(bytes)) bytes <- 0
    if (!nzchar(trimws(any_file))) {
      list(status = "none")
    } else if (bytes > 3 * MAX_KEEP_FILES_MB * 1024^2) {
      list(status = "too large")
    } else {
      # exit status 18: some files could not be read (left out)
      z <- processx::run("zip", c("-r", "-q", "-y", out, ".",
                                  "-x", "run/*/_lib/*", "run/*/_pylib/*", "run/*/_pylib2/*"),
                         wd = stage, error_on_status = FALSE, timeout = KEEP_FILES_ZIP_SECONDS)
      if (!z$status %in% c(0, 18) || !file.exists(out)) {
        unlink(out)
        list(status = "failed", error = trimws(paste(z$stderr, z$stdout)))
      } else if (file.size(out) > MAX_KEEP_FILES_MB * 1024^2) {
        unlink(out)
        list(status = "too large")
      } else {
        list(status = "kept", size = file.size(out), left_out = left_out, unreadable_left_out = z$status == 18)
      }
    }
  }, error = function(e) {
    unlink(out)
    list(status = "failed", error = conditionMessage(e))
  })
  .set_status(job_dir, files = info)
  invisible(info)
}

# Removes from the folder `stage` of .zip_job_files() what is not needed to run
# the checks again (see there); returns the number of files removed. Only
# files and links that find lists are removed: find does not follow links, so a
# link the code or an unpacked archive made never leads to a file outside
# `stage`, and removing a link removes the link, not the file it points to.
.keep_needed_files <- function(stage, artifacts = NULL) {
  files_in <- function(dir) {
    if (!dir.exists(dir)) return(character(0))
    f <- processx::run("find", c(".", "(", "-type", "f", "-o", "-type", "l", ")"), wd = dir,
                       error_on_status = FALSE)$stdout
    f <- strsplit(f, "\n", fixed = TRUE)[[1]]
    sub("^\\./", "", f[nzchar(f)])
  }
  gone <- character(0)
  dl <- file.path(stage, "downloaded")
  if (dir.exists(dl) && "repo_files_to_store" %in% getNamespaceExports("metacheck")) {
    x <- tryCatch(metacheck::repo_files_to_store(dl), error = function(e) NULL)
    if (is.data.frame(x)) gone <- file.path(dl, intersect(x$path[!x$store], files_in(dl)))
  }
  made <- if (is.data.frame(artifacts) && all(c("stage", "status", "path", "size") %in% names(artifacts)))
    artifacts[artifacts$stage %in% "after_run" & artifacts$status %in% c("new", "changed"), , drop = FALSE]
  if (!is.null(made)) {
    for (run in list.dirs(file.path(stage, "run"), recursive = FALSE)) {
      f <- files_in(run)
      f <- f[!grepl("^_(lib|pylib2?)/", f)]   # (left out of the zip anyway)
      size <- file.size(file.path(run, f))
      keep <- paste(f, size, sep = "\r") %in% paste(made$path, made$size, sep = "\r")
      gone <- c(gone, file.path(run, f[!keep]))
    }
  }
  if (length(gone)) suppressWarnings(file.remove(gone))
  length(gone)
}

# A PsyArXiv preprint (field `psyarxiv`, an id checked by api.R): its record
# from PsyArXiv's API, and its current PDF saved as <job_dir>/input.pdf. The
# addresses are built here from PSYARXIV_API (the id is the only input), and a
# file comes only from PsyArXiv itself or, when PsyArXiv has only that link,
# from the OSF. PsyArXiv's files send no CORS header, which is why a web page
# cannot fetch the PDF and send it on itself.
.fetch_psyarxiv <- function(id, job_dir) {
  api <- Sys.getenv("PSYARXIV_API", "https://next.psyarxiv.org/api/v1")
  site <- sub("/api(/.*)?$", "", api)
  ua <- "metacheck SURF Research Cloud server (scienceverse/surf-research-cloud)"
  resp <- httr2::request(paste0(api, "/preprints/", id)) |>
    httr2::req_headers(`User-Agent` = ua) |>
    httr2::req_timeout(60) |>
    httr2::req_retry(max_tries = 3) |>
    httr2::req_error(is_error = function(r) FALSE) |>
    httr2::req_perform()
  if (httr2::resp_status(resp) == 404) stop("PsyArXiv has no preprint with the id '", id, "'.", call. = FALSE)
  if (httr2::resp_status(resp) >= 400) {
    stop("PsyArXiv did not answer (HTTP ", httr2::resp_status(resp), "); try again later.", call. = FALSE)
  }
  rec <- httr2::resp_body_json(resp, simplifyVector = FALSE)
  if (identical(rec$state, "withdrawn")) stop("This preprint was withdrawn from PsyArXiv; it has no file to check.", call. = FALSE)
  v <- if (length(rec$versions)) rec$versions[[1]] else list()
  # fileUrl is normally relative to PsyArXiv's site; an absolute one is
  # accepted only on that site (seen once in a batch on 22 October 2026)
  src <- rec$fileUrl %||% v$fileUrl
  src <- if (is.null(src)) NULL
         else if (startsWith(src, "/")) paste0(site, src)
         else if (startsWith(src, paste0(site, "/"))) src
         else NULL
  if (is.null(src) && is.character(v$osfFileUrl) && startsWith(v$osfFileUrl, "https://osf.io/")) src <- v$osfFileUrl
  if (is.null(src)) stop("This preprint has no file to check on PsyArXiv.", call. = FALSE)
  # About one in four PsyArXiv preprints is a Word file (.docx, uploaded to
  # the OSF as such). metacheck reads .docx itself (.read_paper()), from the
  # document's structure, so it is used as it is.
  type <- tolower(v$contentType %||% "application/pdf")
  ext <- if (identical(type, "application/pdf")) ".pdf"
         else if (identical(type, "application/vnd.openxmlformats-officedocument.wordprocessingml.document")) ".docx"
         else stop("This preprint's file is a ", v$contentType, " file; metacheck reads PDF and Word (.docx) files.", call. = FALSE)
  dest <- file.path(job_dir, paste0("input", ext))
  httr2::request(src) |>
    httr2::req_headers(`User-Agent` = ua) |>
    httr2::req_timeout(300) |>
    httr2::req_retry(max_tries = 3) |>
    httr2::req_perform(path = dest)
  if (file.size(dest) > 50 * 1024^2) stop("The preprint's file is larger than 50 MB.", call. = FALSE)
  head4 <- readBin(dest, "raw", 4)
  ok <- if (ext == ".pdf") identical(head4, charToRaw("%PDF"))
        else identical(head4, as.raw(c(0x50, 0x4b, 0x03, 0x04)))   # a .docx is a zip
  if (!ok) stop("The file PsyArXiv sent is not the ", sub("^.", "", ext), " file it says it is.", call. = FALSE)
  list(path = dest, ext = ext, title = rec$title %||% "", version = rec$version %||% NA)
}

# A paper fetched from a link (job$paper_url, checked by api.R's
# .check_paper_url()): the file itself, a PDF, Word (.docx or .doc) or XML
# file, or bibr JSON, at most 50 MB. Each address is checked before it is
# asked for, redirects included (at most 5), and the connection goes to the
# very address that was checked (curl's `resolve`), so a link cannot make
# this server fetch from itself or from SURF's private network, also not
# through a redirect or a name that gives another address when it is looked
# up again. A web page (a publisher's page about the paper) is refused with
# advice. `limit`: the largest file, in bytes. Returns list(path, ext, kind).
.fetch_paper_link <- function(url, job_dir, limit = 50 * 1024^2) {
  dest <- file.path(job_dir, "input-from-link")
  ua <- "metacheck SURF Research Cloud server (scienceverse/surf-research-cloud)"
  accept <- paste("application/pdf, application/xml, text/xml,",
                  "application/vnd.openxmlformats-officedocument.wordprocessingml.document,",
                  "application/msword, */*;q=0.5")
  for (hop in 0:5) {
    u <- httr2::url_parse(url)
    scheme <- tolower(u$scheme %||% "")
    if (!scheme %in% c("http", "https") || !nzchar(u$hostname %||% "")) {
      stop("The link leads to an address that is not a web address (http or https): ", url, call. = FALSE)
    }
    host <- tolower(u$hostname)
    ips <- .public_ips(host)
    ip <- c(ips[!grepl(":", ips, fixed = TRUE)], ips)[[1]]   # IPv4 when there is one
    port <- if (nzchar(u$port %||% "")) as.integer(u$port) else if (scheme == "https") 443L else 80L
    pin <- sprintf("%s:%d:%s", host, port, if (grepl(":", ip, fixed = TRUE)) paste0("[", ip, "]") else ip)
    # The R curl package calls the progress function with two pairs of
    # numbers, c(total, so far) for the download and for the upload; FALSE
    # stops the download, which R then reports as an interruption (as for
    # Ctrl+C), not as an error.
    too_large <- FALSE
    resp <- tryCatch(
      httr2::request(url) |>
        httr2::req_headers(`User-Agent` = ua, Accept = accept) |>
        httr2::req_options(followlocation = 0L, resolve = pin, noprogress = 0L,
                           xferinfofunction = function(down, up) {
                             if (down[2] > limit) too_large <<- TRUE
                             !too_large
                           }) |>
        httr2::req_timeout(180) |>
        httr2::req_error(is_error = function(r) FALSE) |>
        httr2::req_perform(path = dest),
      interrupt = function(e) {
        unlink(dest)
        if (!too_large) stop("The download from ", host, " was interrupted.", call. = FALSE)
        stop("The file at the link is larger than ", round(limit / 1024^2), " MB.", call. = FALSE)
      },
      error = function(e) {
        unlink(dest)
        if (too_large) stop("The file at the link is larger than ", round(limit / 1024^2), " MB.", call. = FALSE)
        stop("The file could not be downloaded from ", host, " (", conditionMessage(e), ").", call. = FALSE)
      })
    status <- httr2::resp_status(resp)
    if (status %in% c(301, 302, 303, 307, 308)) {
      loc <- httr2::resp_header(resp, "location")
      if (is.null(loc) || !nzchar(loc)) stop("The link redirects without saying where to.", call. = FALSE)
      url <- xml2::url_absolute(loc, url)
      next
    }
    if (status != 200) {
      unlink(dest)
      stop("The link gave an error (HTTP ", status, ")",
           if (status %in% c(401, 403)) paste(": the file is not public, or the website refuses automated",
                                              "downloads. Download the file yourself and upload it instead.")
           else ".", call. = FALSE)
    }
    raw <- readBin(dest, "raw", file.size(dest))
    kind <- .paper_kind(raw)
    rm(raw)
    if (is.na(kind) || kind %in% c("html", "zip")) {
      unlink(dest)
      stop(if (identical(kind, "html")) {
             paste("The link leads to a web page, not to the paper's file. Paste the link of the file itself",
                   "(for example the \"Download PDF\" link), or download the file and upload it.")
           } else if (identical(kind, "zip")) {
             "The link leads to a .zip file; a folder with data and code is checked as a repository."
           } else "The file at the link is not a PDF, Word (.docx or .doc) or XML file.",
           call. = FALSE)
    }
    path <- file.path(job_dir, paste0("input.", kind))
    file.rename(dest, path)
    return(list(path = path, ext = paste0(".", kind), kind = kind))
  }
  unlink(dest)
  stop("The link redirects more than 5 times.", call. = FALSE)
}

# reproducibility_check's run_results as the JSON result keeps them: one row
# per run script with its outcome and how long it ran, when it started and
# ended and its exit status (for a TRO; metacheck's R/provenance.R). Left out:
# the console output (stdout, stderr), the script's text (script_lines) and the
# R objects of its results (captures), which can be large and are not JSON.
# NULL without run_results.
run_results_kept <- function(rr) {
  if (!is.data.frame(rr) || !nrow(rr)) return(NULL)
  keep <- intersect(c("file_name", "outcome", "error_type", "checked", "reason", "elapsed",
                      "started_at", "ended_at", "exit_status"), names(rr))
  rr[, keep, drop = FALSE]
}

# metacheck's checklist report (report_type = "checklist") from module results
# that already ran: as metacheck::report() renders it (rmarkdown, with the
# pandoc Quarto ships), without running the modules a second time. Returns the
# HTML, or "" when it could not be rendered.
render_checklist_html <- function(module_output, paper) {
  tryCatch({
    prev <- metacheck::report_type()
    metacheck::report_type("checklist")
    on.exit(metacheck::report_type(prev), add = TRUE)
    rmd <- tempfile(fileext = ".Rmd")
    html <- sub("Rmd$", "html", rmd)
    on.exit(unlink(c(rmd, html)), add = TRUE)
    writeLines(metacheck::report_qmd(module_output, paper), rmd, useBytes = TRUE)
    pandoc <- tryCatch(metacheck:::.report_pandoc_dir(), error = function(e) NULL)
    if (is.null(pandoc)) {
      # on Linux, Quarto keeps pandoc one folder deeper, in tools/<arch>/,
      # where metacheck's .report_pandoc_dir() does not look
      q <- tryCatch(quarto::quarto_path(), error = function(e) NULL)
      hits <- if (length(q) && nzchar(q)) Sys.glob(file.path(dirname(q), "tools", "*", "pandoc")) else character(0)
      if (length(hits)) pandoc <- dirname(hits[1])
    }
    if (!is.null(pandoc)) {
      old <- Sys.getenv("RSTUDIO_PANDOC", unset = NA)
      Sys.setenv(RSTUDIO_PANDOC = pandoc)
      on.exit(if (is.na(old)) Sys.unsetenv("RSTUDIO_PANDOC") else Sys.setenv(RSTUDIO_PANDOC = old), add = TRUE)
    }
    rmarkdown::render(rmd, output_file = basename(html), output_dir = dirname(html),
                      quiet = TRUE, envir = new.env(parent = globalenv()))
    paste(readLines(html, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  }, error = function(e) {
    message("checklist report not rendered: ", conditionMessage(e))
    ""
  })
}

# `keys`: the sender's own API keys (api.R, .parse_keys()), used for this job
# only, in place of the server's keys
# The result of a check as JSON text (result.json, and results.json.gz of a job
# with `database`).
.result_json <- function(out) {
  jsonlite::toJSON(out, auto_unbox = TRUE, null = "null", na = "null", digits = NA,
                   json_verbatim = TRUE)
}

# ---- Storing a job in the Scienceverse Database (database=true, issue #63) ----
# A job sent with database=true (api.R: only by whoever runs a corpus through
# this server; off by default) puts what it made in
# PCLOUD_ROOT/<database_site>/<database_id>/ on pCloud, the folder the
# Scienceverse Database's nightly build reads (scienceverse/scienceverse-
# database, scripts/build_index.py), in the layout the report sites' own
# uploads have (psyarxiv_metacheck, scripts/update.py):
#   results.json.gz         the job's result as JSON, without the report page
#   report.html             the report page, when the job built one (kind=report,
#                           or kind=check with report=true)
#   files.zip               the downloaded files the checks need (downloaded/),
#                           and the files the code made (run/) when it ran
#   code.jsonl.gz           the code files of downloaded/, written by
#                           scienceverse-database's scripts/extract_code.py,
#                           which the playbook installs beside this file
#   parts.rds, openscales/  unpacked from rocrate.zip
#   ro-crate-metadata.json  last, so a folder with a crate is a whole study
# A file pCloud already has is replaced (pCloud keeps the old one as a
# revision); the openscales/ folder of an earlier crate is first removed (to
# pCloud's trash), because the build reads every scale in it, also scales the
# new crate no longer has. With the server secrets PCLOUD_TOKEN and
# PCLOUD_HOST (metacheck_pcloud_token, metacheck_pcloud_host); without them
# nothing is stored. The token is sent in the address, which is never written
# anywhere. The result goes in status.json as `database`: "stored" (with the
# files stored, and `code_error` when code.jsonl.gz could not be written),
# "failed" (with the error) or "skipped" (no credentials), each with the
# folder. Never stops the job: the result does not depend on it.
PCLOUD_ROOT <- "/metacheck_downloads"
PCLOUD_UPLOAD_SECONDS <- 1800       # one file; files.zip can be 1 GB
EXTRACT_CODE_SECONDS <- 600
.pcloud_on <- function() nzchar(Sys.getenv("PCLOUD_TOKEN")) && nzchar(Sys.getenv("PCLOUD_HOST"))

# One call of pCloud's API; its answer, or an error with pCloud's code and
# message ("<method>: pCloud answered 2005 Directory does not exist."). With
# `file`, the file is sent as uploadfile reads it, under the name `name`.
.pcloud_call <- function(method, params = list(), file = NULL, name = NULL, timeout = 120) {
  token <- Sys.getenv("PCLOUD_TOKEN")
  hide <- function(x) gsub(token, "<token>", x, fixed = TRUE)
  req <- httr2::request(paste0("https://", Sys.getenv("PCLOUD_HOST"), "/", method)) |>
    httr2::req_url_query(!!!params, access_token = token) |>
    httr2::req_headers(`User-Agent` = "metacheck SURF Research Cloud server (scienceverse/surf-research-cloud)") |>
    httr2::req_timeout(timeout) |>
    httr2::req_error(is_error = function(resp) FALSE)
  if (!is.null(file)) {
    req <- httr2::req_body_multipart(req, file = curl::form_file(file, type = "application/octet-stream",
                                                                 name = name %||% basename(file)))
  }
  resp <- tryCatch(httr2::req_perform(req),
                   error = function(e) stop(method, ": ", hide(conditionMessage(e)), call. = FALSE))
  res <- tryCatch(httr2::resp_body_json(resp), error = function(e) NULL)
  if (is.null(res)) stop(method, ": pCloud answered HTTP ", httr2::resp_status(resp), call. = FALSE)
  if (!identical(as.integer(res$result %||% -1L), 0L)) {
    stop(method, ": pCloud answered ", res$result, " ", hide(res$error %||% ""), call. = FALSE)
  }
  res
}

# A folder and the folders above it under PCLOUD_ROOT (createfolderifnotexists
# makes one level at a time).
.pcloud_folder <- function(path) {
  parts <- strsplit(sub("^/", "", path), "/", fixed = TRUE)[[1]]
  for (i in seq_along(parts)) {
    .pcloud_call("createfolderifnotexists", list(path = paste0("/", paste(parts[1:i], collapse = "/"))))
  }
  invisible(path)
}

.store_in_database <- function(job_dir, job, out) {
  folder <- paste0(PCLOUD_ROOT, "/", job$database_site, "/", job$database_id)
  stage <- file.path(tempdir(), "database")
  on.exit(unlink(stage, recursive = TRUE), add = TRUE)
  info <- if (!.pcloud_on()) {
    list(status = "skipped", folder = folder, error = "no pCloud credentials")
  } else tryCatch({
    .set_status(job_dir, step = "storing the results in the Scienceverse Database")
    dir.create(stage, showWarnings = FALSE)
    # the result, without the report page
    res <- out
    res$report_html <- NULL
    results <- file.path(stage, "results.json.gz")
    con <- gzfile(results, "w", encoding = "UTF-8")
    writeLines(.result_json(res), con, useBytes = TRUE)
    close(con)
    # the report page, as the job returns it
    report <- file.path(stage, "report.html")
    if (nzchar(out$report_html %||% "")) writeLines(out$report_html, report, useBytes = TRUE)
    # the crate, unpacked
    crate <- file.path(stage, "crate")
    rocrate <- file.path(job_dir, "rocrate.zip")
    if (file.exists(rocrate)) utils::unzip(rocrate, exdir = crate)
    # the code of the downloaded files
    files_zip <- file.path(job_dir, "files.zip")
    code <- file.path(stage, "code.jsonl.gz")
    code_error <- NULL
    if (file.exists(files_zip)) {
      script <- Sys.getenv("METACHECK_EXTRACT_CODE", "extract_code.py")
      if (!file.exists(script)) {
        code_error <- "extract_code.py is not installed on this server"
      } else {
        r <- processx::run("python3", c("-I", script, "--zip", files_zip, "--out", code, "--prefix", "downloaded/"),
                           error_on_status = FALSE, timeout = EXTRACT_CODE_SECONDS)
        if (r$status != 0 || !file.exists(code)) {
          code_error <- utils::tail(c("extract_code.py failed", strsplit(trimws(r$stderr), "\n")[[1]]), 1)
          unlink(code)
        }
      }
    }
    osd <- if (dir.exists(file.path(crate, "openscales"))) {
      list.files(file.path(crate, "openscales"), recursive = TRUE)
    } else character(0)
    crate_files <- intersect(c("parts.rds", "ro-crate-metadata.json"), list.files(crate))
    # three tries, 30 seconds apart, as the report sites' uploads
    stored <- NULL
    for (attempt in 1:3) {
      done <- tryCatch({
        stored <- character(0)
        up <- function(path, to = folder, name = basename(path)) {
          .pcloud_call("uploadfile", list(path = to, nopartial = 1), file = path, name = name,
                       timeout = PCLOUD_UPLOAD_SECONDS)
          stored <<- c(stored, sub(paste0("^", folder, "/?"), "", paste0(to, "/", name)))
        }
        .pcloud_folder(folder)
        up(results)
        if (file.exists(report)) up(report)
        if (file.exists(files_zip)) up(files_zip)
        if (file.exists(code)) up(code)
        if ("parts.rds" %in% crate_files) up(file.path(crate, "parts.rds"))
        if ("ro-crate-metadata.json" %in% crate_files) {
          tryCatch(.pcloud_call("deletefolderrecursive", list(path = paste0(folder, "/openscales"))),
                   error = function(e) if (!grepl("answered 2005 ", conditionMessage(e))) stop(e))
          for (f in osd) {
            to <- paste0(folder, "/openscales", if (dirname(f) != ".") paste0("/", dirname(f)))
            .pcloud_folder(to)
            up(file.path(crate, "openscales", f), to = to)
          }
          up(file.path(crate, "ro-crate-metadata.json"))
        }
        TRUE
      }, error = function(e) {
        if (attempt == 3) stop(e)
        message("storing in the database, try ", attempt, ": ", conditionMessage(e))
        Sys.sleep(30)
        FALSE
      })
      if (done) break
    }
    Filter(Negate(is.null), list(status = "stored", folder = folder, files = as.list(stored), code_error = code_error))
  }, error = function(e) list(status = "failed", folder = folder, error = conditionMessage(e)))
  .set_status(job_dir, database = info)
  invisible(info)
}

do_job <- function(job_dir, keys = list()) {
  if (exists("api_keys_use", envir = asNamespace("metacheck"))) {
    metacheck::api_keys_use(keys, shared = !.local())
  }
  job <- jsonlite::read_json(file.path(job_dir, "job.json"), simplifyVector = TRUE)
  input <- file.path(job_dir, job$input_file)
  .set_status(job_dir, status = "running", step = "starting", started = .now())
  .check_time_options(database = isTRUE(job$database))
  tryCatch({
    if (job$kind == "repocheck") return(do_repocheck(job_dir, job))
    .setup_llm()
    if ("reg_check" %in% unlist(job$modules)) regcheck_on_gpu()

    # 0. a PsyArXiv preprint: fetch its file (PDF, or a Word .docx), then go
    # on as for an uploaded file of that kind
    ext <- switch(job$input_kind, docx = ".docx", doc = ".doc", xml = ".xml", ".pdf")
    if (identical(job$input_kind, "psyarxiv")) {
      .set_status(job_dir, step = "fetching the preprint from PsyArXiv")
      pp <- .fetch_psyarxiv(job$psyarxiv, job_dir)
      unlink(input)
      input <- pp$path
      ext <- pp$ext
      job$input_kind <- if (identical(ext, ".docx")) "docx" else "pdf"
    }
    # a link to a paper's file: download it, then go on as for an uploaded
    # file of that kind
    if (identical(job$input_kind, "link")) {
      .set_status(job_dir, step = paste("downloading the paper from",
                                        sub("^https?://([^/:]+).*$", "\\1", job$paper_url, ignore.case = TRUE)))
      pl <- .fetch_paper_link(job$paper_url, job_dir)
      unlink(input)
      input <- pl$path
      ext <- pl$ext
      job$input_kind <- pl$kind
    }

    # 1. the paper: a .docx or XML file read by metacheck itself; or bibr
    # JSON, from the PDF (or the .doc, made into a PDF), or the uploaded JSON
    converter <- NULL
    paper <- NULL
    json <- NULL
    if (job$input_kind %in% c("docx", "xml")) {
      paper <- .read_paper(input, job_dir, job$input_kind, job$name, crossref = isTRUE(job$crossref))
      converter <- "metacheck"
      .set_status(job_dir, converter = converter)
    } else if (job$input_kind %in% c("pdf", "doc")) {
      .set_status(job_dir, step = if (ext == ".pdf") "converting the PDF with bibr" else "converting the Word file with bibr")
      # bibr uses Crossref only when asked (it sends the reference list there)
      # writes <job_dir>/input.json, with the upload's own name in it (the
      # upload is saved as input.pdf; job$name is its name without extension);
      # GROBID when bibr fails (.convert_paper())
      conv <- .convert_paper(input, job_dir, ext, crossref = isTRUE(job$crossref),
                             file_name = if (nzchar(job$name %||% "")) paste0(job$name, ext) else NULL)
      json <- conv$json
      converter <- conv$converter
      .set_status(job_dir, converter = converter)
    } else {
      json <- input
    }
    # the uploaded file is no longer needed
    if (job$input_kind %in% c("pdf", "doc", "docx", "xml")) unlink(input)

    if (job$kind == "convert") {
      if (!is.null(paper)) {
        # as bibr JSON (export schema 12.x), as bibr and GROBID's conversion give it
        metacheck::paper_write(paper, "result", job_dir, schema_version = "12.0")
      } else {
        file.rename(json, file.path(job_dir, "result.json"))
      }
      .set_status(job_dir, status = "done", step = "done", finished = .now(),
                  result_type = "application/json")
      return(invisible())
    }

    # 2. the paper
    want_paper_json <- isTRUE(job$paper) && job$kind == "check"
    if (is.null(paper)) {
      .set_status(job_dir, step = "reading the paper")
      paper <- tryCatch(bibr_read(json), error = function(e) {
        stop("The file could not be read as bibr JSON (", conditionMessage(e), ").", call. = FALSE)
      })
    } else if (want_paper_json) {
      # a paper metacheck read itself, written as bibr JSON for the result
      json <- metacheck::paper_write(paper, "paper", job_dir, schema_version = "12.0")
    }
    # the paper as converted, for a check that asks for it (`paper`): the file
    # itself, byte for byte, put into the result unchanged
    paper_json <- if (want_paper_json) {
      x <- readChar(json, file.size(json), useBytes = TRUE)
      Encoding(x) <- "UTF-8"
      x
    }
    if (!is.null(json)) unlink(json)                  # the upload/conversion is read
    # read() accepts any JSON; a file without a paper gives one without an id,
    # on which every module fails with an unclear message.
    if (!length(paper$paper_id) || !nrow(paper$text)) {
      stop("The file contains no paper text. Send a PDF, Word or XML file, or the JSON that bibr returns for one.",
           call. = FALSE)
    }
    ttl <- paper$info$title
    if (is.null(ttl) || length(ttl) == 0 || is.na(ttl[1]) || !nzchar(trimws(ttl[1]))) {
      paper$info$title <- "(no title found in the file)"  # metacheck #497
    }

    # 3. the modules, one by one, with progress; first the files an earlier
    # check downloaded, when the job brought them (`downloaded`)
    downloaded <- .use_downloaded(job_dir)
    modules <- unlist(job$modules)
    full <- list()
    # the RO-Crate is written from the chain of repository checks: with
    # run_code the chain also runs the code; without it (rocrate alone) it
    # stops before reproducibility_check
    if (isTRUE(job$run_code) || isTRUE(job$rocrate)) {
      full <- .run_paper_code(paper, modules, job_dir, keep_files = isTRUE(job$keep_files),
                              rocrate = isTRUE(job$rocrate), name = job$rocrate_name %||% job$name,
                              run = isTRUE(job$run_code))
      modules <- character(0)          # all ran in the chain above
    }
    if (length(modules)) {
      # metacheck's progress messages go to progress.txt, which api.R shows as
      # the step, as in .run_paper_code(): the bar ticks before and after each
      # module (as report_module_run() does), so a module's own progress, such
      # as the power check's language-model calls ("Extracting data (...)
      # 1/2"), shows under its title and number
      rc <- .repocheck_env()
      options(shiny_progress_file = file.path(job_dir, "progress.txt"))
      labels <- vapply(modules, function(m) {
        tryCatch(metacheck::module_info(m)$title, error = function(e) m) %||% m
      }, character(1))
      rc$use_shiny_progress()
      rc$shiny_progress_modules(stats::setNames(labels, modules), from = 0.1, to = 0.9)
      bar <- rc$shiny_pb(length(modules), ":what")
    }
    for (i in seq_along(modules)) {
      m <- modules[[i]]
      .set_status(job_dir, step = sprintf("running module %d of %d: %s", i, length(modules), m))
      bar$tick(0, tokens = list(what = m))
      full[[m]] <- tryCatch(module_run(paper, m), error = function(e) {
        structure(list(module = m, title = m, table = NULL, summary_table = NULL,
                       summary_text = "Error running module",
                       report = paste0("Error running module '", m, "': ", conditionMessage(e)),
                       traffic_light = "fail", section = "general"),
                  class = "metacheck_module_output")
      })
      bar$tick(1, tokens = list(what = m))
    }

    # 4. the result
    want_report <- job$kind == "report" || isTRUE(job$report)
    html <- ""
    report_timed_out <- FALSE
    report_build <- NULL
    if (want_report) {
      .set_status(job_dir, step = "rendering the report")
      built <- .render_in_time(full, paper, job$report_type, job_dir)
      html <- built$html
      report_timed_out <- built$timed_out
      report_build <- built$build
      if (job$kind == "report" && !nzchar(html)) {
        stop(if (report_timed_out) {
          paste0("The checks finished, but the report was too large to build within ",
                 REPORT_MAX_MINUTES, " minutes. Ask for the results as JSON (kind = check) instead.")
        } else "The report could not be rendered.")
      }
      if (nzchar(html)) html <- .add_converter_note(html, converter)
    }
    # the result as JSON: the result of a check, and for a job with
    # `database` also of a report (stored as results.json.gz, without the
    # report page)
    out <- NULL
    if (job$kind != "report" || isTRUE(job$database)) {
      # each module's output, with the fields metacheck's checklist report
      # also reads (report-checklist.R: checks, checklist_section, intro, and
      # repo_check's naming_issues and useless_files for the file tree), so a
      # page can show the checklist report from this JSON; and data_check's
      # findings (one row per problem with a file, a column or a sheet) and
      # careless (the respondents flagged for careless responding), which its
      # report shows only as a table in the text; repo_check's ownership (whose
      # deposit each linked repository is: the paper's own, the authors'
      # earlier work, or other people's) and table_not_checked (the files of
      # the deposits that are not the paper's own, left out of the checks)
      # and repo_metadata (each linked repository's licence, DOI, title and
      # creators, which repo_check reads in requests it makes anyway; the
      # RO-Crates of the report sites take the licence from it);
      # code_check's version_pin (whether the code records its package
      # versions) and reproducibility_check's per_paper (its counts per
      # paper); and what a TRO declaration of the run needs (metacheck #404,
      # metacheck's R/provenance.R): reproducibility_check's run_results
      # without the console output and R objects (run_results_kept()), its
      # modifications (with each changed script's hash before and after),
      # artifacts (every file's hash at download, before and after the run)
      # and environment (the system that ran the code). Those fields only
      # when a module gives them
      results <- lapply(full, function(r) json_safe(c(
        list(module = r$module, title = r$title, traffic_light = r$traffic_light,
             summary_text = r$summary_text, table = r$table, summary_table = r$summary_table,
             section = r$section, report = r$report),
        Filter(Negate(is.null), list(
          checks = r$checks, checklist_section = r$checklist_section, intro = r$intro,
          naming_issues = r$naming_issues, useless_files = r$useless_files,
          findings = r$findings, careless = r$careless,
          ownership = r$ownership, table_not_checked = r$table_not_checked,
          repo_metadata = r$repo_metadata,
          version_pin = r$version_pin, per_paper = r$per_paper,
          run_results = run_results_kept(r$run_results), modifications = r$modifications,
          artifacts = r$artifacts, environment = r$environment)))))
      out <- list(
        metacheck_version = as.character(utils::packageVersion("metacheck")),
        # "bibr" or "grobid" for a PDF, "word+grobid" for a .doc, "metacheck"
        # for a .docx or XML file metacheck read itself; null for bibr JSON
        converter = converter,
        # title and DOI, and the authors and reference list the converter read
        paper_info = c(as.list(info_fields(paper, c("title", "doi"))[1, , drop = FALSE]),
                       list(authors = json_safe(paper$author),
                            references = json_safe(paper$bib))),
        modules = results,
        report_html = html
      )
      # the report was asked for but could not be built in time
      # (.render_in_time()); the results of the checks are complete
      if (report_timed_out) out$report_timed_out <- TRUE
      # how long the report was allowed and took, in seconds, and why it
      # was not built when it was not (.render_in_time())
      if (!is.null(report_build)) out$report_build <- report_build
      # what became of the earlier downloaded files the job brought, if any
      if (!is.null(downloaded)) out$downloaded <- downloaded
      if (!is.null(paper_json)) out$paper <- structure(paper_json, class = "json")
    }
    if (job$kind == "report") {
      writeLines(html, file.path(job_dir, "result.html"), useBytes = TRUE)
      type <- "text/html; charset=utf-8"
    } else {
      writeLines(.result_json(out), file.path(job_dir, "result.json"), useBytes = TRUE)
      type <- "application/json"
    }
    # 5. a job with `database`: the crate, the files and the result on pCloud,
    # before the job is done, so its status says what was stored
    if (isTRUE(job$database)) .store_in_database(job_dir, job, out)
    unlink(file.path(job_dir, "progress.txt"))
    .set_status(job_dir, status = "done", step = "done", finished = .now(), result_type = type)
  }, error = function(e) {
    unlink(list.files(job_dir, pattern = "^input[.]", full.names = TRUE))
    unlink(file.path(job_dir, c("repo", "unpacked", "cache", "progress.txt")), recursive = TRUE)
    .set_status(job_dir, status = "failed", step = "failed", finished = .now(),
                error = conditionMessage(e))
  })
  invisible()
}
