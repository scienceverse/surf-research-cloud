## app.R --------------------------------------------------------------------
## metacheck paper report app -- SURF Research Cloud edition.
##
## Based on the Shiny Server edition of the metacheck report app
## (scienceverse/metacheck, inst/app/shiny_app, branch dev, commit 532a84d,
## version 0.3.3.8). Differences from that app, all switched on by environment
## variables that the SURF Research Cloud component writes to ~/.Renviron of
## the shiny user, so without them the app behaves exactly like the original:
##   * BIBR_API_URL / BIBR_API_KEY (/ BIBR_REMOTE): "Use bibr on this server",
##     or the collaboration's bibr server on the SRC private network, is offered first
##     and preselected; PDFs are converted by the workspace's own bibr through
##     bibr_client.R.
##   * OLLAMA_BASE_URL / METACHECK_LLM_MODEL: "This server (local model)" is
##     offered first, and preselected, for the optional LLM power check
##     (reached through metacheck's "vllm" route; metacheck #494, fixed in
##     pull request #496, made the "ollama" route fail). With METACHECK_LLM_NAME
##     the model is on another server, which the app names instead, and
##     METACHECK_LLM_MAX_TOKENS sets the longest answer.
##   * METACHECK_LLM_FIRST_URL / _MODELS / _KEY / _NAME: with that model, the
##     power check first tries these models on another server (such as TU/e's
##     SPIKE-1), and falls back to that model (llm_first.R).
##   * GROBID_LOCAL_URL / METACHECK_LOCAL: set by the metacheck Docker image
##     (scienceverse/metacheck_platform_docker), which runs this app on the
##     user's own computer: the GROBID in that image is offered first, and
##     preselected; the shared-server capacity notes and the wait between
##     reports are left out; Ollama on the computer is checked before a report.
## Two further changes apply everywhere: report jobs switch metacheck's LLM
## answer cache off (nothing is kept on disk), and unticking "Query Data
## Repositories" also skips prereg_check, which contacts the OSF (#495).
## To update from metacheck, compare inst/app/shiny_app at the commit above
## with its current version and carry the changes over.
##
## Each report runs in its own R process (see background_job.R), so a long
## report does not freeze the app for other visitors; progress is shown step
## by step (see shiny_progress.R). Reports render with Quarto (render_report.R).

suppressPackageStartupMessages({
  library(shiny)
  library(shinyjs)
  library(shinydashboard)
  library(metacheck)
})

source("render_report.R")
source("background_job.R")
source("api_keys.R")

# Load server-provided API keys (MISTRAL_API_KEY, GROQ_API_KEY) from a
# .Renviron in this app directory. Shiny Server does not reliably read a
# working-directory .Renviron at R startup, so we load it explicitly here.
# This file is kept on the server only and out of git (see .gitignore).
local({
  renv <- file.path(getwd(), ".Renviron")
  if (file.exists(renv)) readRenviron(renv)
})

MAX_UPLOAD_MB <- 50
options(shiny.maxRequestSize = MAX_UPLOAD_MB * 1024^2,
        scipen = 10,
        digits = 4)

# TRUE when the app runs on the user's own computer (the metacheck Docker
# image, scienceverse/metacheck_platform_docker): no shared-server capacity
# notes, no wait between reports, and "this computer" instead of "this server".
METACHECK_LOCAL <- identical(tolower(Sys.getenv("METACHECK_LOCAL")), "true")
HERE <- if (METACHECK_LOCAL) "this computer" else "this server"

## --- usage statistics -------------------------------------------------------
#
# ANONYMOUS USAGE STATISTICS. These numbers are kept so that continued
# development of metacheck can be justified in future grant applications,
# which is what pays for the work. Please keep this in place.
#
# What is recorded, and nothing else: the date, whether a session was started
# or a report finished, how many reports were produced, and how many check
# modules were run to produce them.
#
# There is NO identifier of any kind: no name, no file name, no DOI, no
# content from the paper, no token, no address of the person using the app,
# and no way to link two rows to the same visitor. A row records that
# something happened, never who did it or what they checked. "Sessions"
# therefore counts visits rather than people, and overcounts anyone who comes
# back; it is reported that way rather than being dressed up as a user count.
# The file stays on the machine running the app and is never sent anywhere.
#
# Nothing is recorded when the app runs locally: only the hosted app counts,
# so development and testing do not inflate the figures.
#
# This is the same record report_app.R and osf_app.R keep, written to its own
# file in the same folder, so the three can be reported together.
# Where the file goes. On a Shiny Server the app runs as the `shiny` user,
# whose home directory may not be writable (or set at all), and
# rappdirs::user_data_dir() resolves to ~/.local/share/metacheck there. So the
# location can be set explicitly with the METACHECK_USAGE_DIR environment
# variable in the app's Renviron, and the default is only used when it can
# actually be written to. Returns "" when there is nowhere to write, and
# usage_record() then does nothing.
usage_file <- function(filename = "shiny_app_usage.csv") {
  dir <- Sys.getenv("METACHECK_USAGE_DIR")
  if (!nzchar(dir)) {
    dir <- rappdirs::user_data_dir("metacheck", "scienceverse")
  }
  ok <- tryCatch({
    dir.create(dir, showWarnings = FALSE, recursive = TRUE)
    dir.exists(dir) && file.access(dir, mode = 2) == 0
  }, error = function(e) FALSE, warning = function(w) FALSE)
  if (!isTRUE(ok)) return("")
  file.path(dir, filename)
}

usage_record <- function(event, reports = 0L, modules = 0L) {
  # Only count real use of the hosted app. Running it locally is development
  # and testing, which would inflate the figures the grant application rests
  # on. SHINY_PORT is set by Shiny Server and empty everywhere else.
  if (Sys.getenv("SHINY_PORT") == "") return(invisible(NULL))
  # Recording usage must never interfere with using the app, so any failure
  # here (an unwritable folder, a locked file) is swallowed deliberately.
  tryCatch({
    path <- usage_file()
    if (!nzchar(path)) return(invisible(NULL))   # nowhere writable
    row <- data.frame(
      date    = format(Sys.Date()),          # date only, never a timestamp
      event   = event,                       # "session" or "report"
      reports = as.integer(reports),
      modules = as.integer(modules)
    )
    utils::write.table(row, path, sep = ",", row.names = FALSE,
                       col.names = !file.exists(path), append = file.exists(path))
  }, error = function(e) NULL, warning = function(w) NULL)
  invisible(NULL)
}

#' Read the anonymous usage statistics this app has recorded
#'
#' Returns one row per day with the number of sessions, the number of reports
#' produced, and the number of check modules run. See the note above for
#' exactly what is and is not recorded.
usage_summary <- function() {
  path <- usage_file()
  if (!nzchar(path) || !file.exists(path)) {
    return(data.frame(date = character(0), sessions = integer(0),
                      reports = integer(0), modules = integer(0)))
  }
  x <- utils::read.csv(path)
  dates <- sort(unique(x$date))
  data.frame(
    date     = dates,
    sessions = vapply(dates, function(d) sum(x$date == d & x$event == "session"), 0L),
    reports  = vapply(dates, function(d) sum(x$reports[x$date == d]), 0L),
    modules  = vapply(dates, function(d) sum(x$modules[x$date == d]), 0L),
    row.names = NULL
  )
}

## --- Error message translation --------------------------------------------
## metacheck's low-level errors (GROBID HTTP status, connection failures, etc.)
## are cryptic for end users. Translate the common ones into plain, actionable
## guidance. (Note: the network steps have no enforceable timeout -- a blocking
## socket can't be interrupted from R -- so a hung remote service is bounded
## only by the 600s stale-slot reclaim, not a per-request timeout.)
explain_error <- function(msg) {
  msg <- paste(msg, collapse = " ")
  if (!nzchar(msg) || is.na(msg)) {
    return(paste0("The report could not be generated (the process was ",
      "interrupted or timed out). Please try again in a few minutes."))
  }
  m <- tolower(msg)
  if (grepl("reached.*time limit|timeout|timed out", m)) {
    return(paste0("The server took too long and stopped this report. This ",
      "usually means a very large PDF or a slow external service. Please try ",
      "again in a few minutes, or with a smaller PDF."))
  }
  if (grepl("entity too large|payload too large|413|maximum upload", m)) {
    return(sprintf(paste0("Your PDF is too large to process (the limit is %d MB). ",
      "Please upload a smaller PDF -- for example, remove large embedded images, ",
      "or upload only the manuscript text."), MAX_UPLOAD_MB))
  }
  if (grepl("connection to the grobid server failed|could not resolve|connection refused|connection (timed out|reset)", m)) {
    return(paste0("The PDF-conversion server could not be reached right now. ",
      "Please try again in a few minutes, or switch the conversion server in ",
      "the Options tab."))
  }
  # the worker's own message for a PDF without text (.pdf_no_text()) already says what to do
  if (grepl("the pdf has no text layer", m)) return(msg)
  # the worker's message for a Word or XML file metacheck could not read
  # (.read_paper()) gives metacheck's own reason, which may hold numbers
  # such as "[76]" that the rules below would take for a server's error code
  if (grepl("metacheck could not read", m, fixed = TRUE)) return(msg)
  if (grepl("internal server error|500|bad request|400|unprocessable", m)) {
    return(paste0("Your PDF could not be converted. It may be scanned (image-only, ",
      "with no selectable text), password-protected, corrupted, or not a real ",
      "PDF. Please upload a text-based PDF of the manuscript."))
  }
  if (grepl("no pdf.*detected|does not exist|no json or xml", m)) {
    return(paste0("No readable PDF was found in your upload. Please make sure ",
      "you selected a valid .pdf file and try again."))
  }
  if (grepl("api[_ ]?key|unauthor|401|403", m)) {
    return(paste0("The optional LLM for the power, ethics and non-significant p-value checks could not authenticate with the ",
      "provider. Please switch the LLM off in the Options tab, or try ",
      "the other provider."))
  }
  # default: show the original, but framed
  paste0("Something went wrong while generating your report: ", msg)
}

## --- Concurrency control ---------------------------------------------------
## Each report runs in its own R process (see background_job.R), for its whole
## duration (GROBID + modules + Quarto). To avoid overload we cap how many
## reports run AT ONCE across the whole server, using an on-disk slot directory
## as a cross-process semaphore. A running report refreshes its slot (see
## bg_watch()), so only a slot left behind by a crashed run goes stale.
MAX_CONCURRENT_REPORTS <- 4L                 # global cap across all sessions (= core count)
REPORT_COOLDOWN_SECONDS <- if (METACHECK_LOCAL) 0 else 20  # per-session wait between reports
SLOT_STALE_SECONDS      <- 600               # reclaim slots from crashed runs
# A FIXED shared path (not tempdir(), which is per-process) so the semaphore is
# global even if Shiny Server runs the app as several R processes. Use a stable
# system temp path; fall back to the app dir if that is not writable.
SLOT_DIR <- local({
  cand <- file.path("/tmp", "metacheck_report_slots")
  ok <- tryCatch(dir.create(cand, showWarnings = FALSE, recursive = TRUE) ||
                   dir.exists(cand), error = function(e) FALSE)
  if (!ok || file.access(cand, 2) != 0) {
    cand <- file.path(getwd(), ".report_slots")
    dir.create(cand, showWarnings = FALSE, recursive = TRUE)
  }
  cand
})

# Count currently-held slots, reclaiming any stale ones (from a process that
# died mid-render without releasing). Returns the live slot count.
report_slots_in_use <- function() {
  slots <- list.files(SLOT_DIR, full.names = TRUE)
  if (length(slots)) {
    ages <- as.numeric(Sys.time()) -
      vapply(slots, function(f) as.numeric(file.info(f)$mtime), numeric(1))
    stale <- slots[is.na(ages) | ages > SLOT_STALE_SECONDS]
    if (length(stale)) unlink(stale, recursive = TRUE)
    slots <- setdiff(slots, stale)
  }
  length(slots)
}

# Try to atomically claim a slot. dir.create() is atomic, so this is race-safe
# even across processes. Returns the slot path on success, or "" if full.
report_slot_acquire <- function() {
  if (report_slots_in_use() >= MAX_CONCURRENT_REPORTS) return("")
  slot <- file.path(SLOT_DIR,
                    paste0(Sys.getpid(), "-", as.integer(Sys.time()), "-",
                           sample.int(1e6, 1)))
  ok <- dir.create(slot, showWarnings = FALSE)
  # Re-check after creating: if we just tipped over the cap due to a race,
  # release and report full. (dir.create can't overshoot by more than the
  # number of racing processes, which is small.)
  if (!ok) return("")
  if (report_slots_in_use() > MAX_CONCURRENT_REPORTS) {
    unlink(slot, recursive = TRUE); return("")
  }
  slot
}

report_slot_release <- function(slot) {
  if (nzchar(slot)) unlink(slot, recursive = TRUE)
}

# Modules that are validated AND can run on a server (no local-file modules by
# default; repo_check/code_check/data_check/codebook_check still run against
# online repositories, since local_path is never set here).
# ethics_check last: it reads the results of power, stat_p_exact, stat_check,
# repo_check, data_check and prereg_check (metacheck #695, point 18)
VALIDATED_MODULES <- c(
  "power", "marginal", "prereg_check",
  "ref_pubpeer", "ref_retraction", "ref_replication",
  "stat_check", "stat_p_exact", "stat_p_nonsig", "stat_effect_size",
  "repo_check", "code_check", "data_check", "codebook_check",
  # the scales in the shared data, and advice on making scales and tasks
  # findable, when the installed metacheck has the module; it runs after
  # codebook_check, which then finds the scales in its own run
  # (metacheck's report_module_run(), from 0.6.1.2)
  if (isTRUE(tryCatch("scale_check" %in% metacheck::module_list()$name, error = function(e) FALSE))) "scale_check",
  "ethics_check"
)

# The services whose keys a visitor can enter (see api_keys.R): those the
# repository modules read
KEY_SERVICES <- c("github", "osf", "dryad", "researchbox", "gitlab")

# GROBID servers offered. GROBID on this server (a SURF Research Cloud
# workspace with metacheck_grobid_url = local, which sets GROBID_LOCAL_URL, or
# the metacheck Docker image) is offered first, and preselected when there is
# no bibr.
GROBID_LOCAL_URL <- Sys.getenv("GROBID_LOCAL_URL")
GROBID_SERVERS <- c(
  if (nzchar(GROBID_LOCAL_URL)) list(local_grobid = GROBID_LOCAL_URL),
  list(
    metacheck   = "https://grobid.hti.ieis.tue.nl",
    huggingface = "https://grobidOrg-grobid.hf.space"
  )
)

# PDF converters offered, as arguments for metacheck::convert(). A bibr server
# running next to this app (for example on a SURF Research Cloud workspace) is
# offered first, and preselected, when BIBR_API_URL is set; the report process
# inherits BIBR_API_KEY, which convert_bibr() sends as the bearer token.
BIBR_URL <- Sys.getenv("BIBR_API_URL")
# TRUE when bibr runs on another workspace of the SRC private network.
BIBR_REMOTE <- identical(tolower(Sys.getenv("BIBR_REMOTE")), "true")
BIBR_LABEL <- if (BIBR_REMOTE) {
  "Use the bibr server of this research collaboration (SURF Research Cloud, private network)"
} else {
  "Use bibr on this server (the PDF is converted here)"
}
CONVERTERS <- c(
  if (nzchar(BIBR_URL)) {
    list(bibr = list(method = "bibr", backend = "selfhosted", api_url = BIBR_URL))
  },
  lapply(GROBID_SERVERS, function(url) list(method = "grobid", api_url = url))
)
# On the user's own computer (the metacheck Docker installation), metacheck's
# server on SURF Research Cloud is offered too, after TU/e's GROBID: a choice
# when that server does not answer (through metacheck's convert_bibr()).
if (METACHECK_LOCAL) {
  CONVERTERS <- append(CONVERTERS, list(surf = list(method = "surf")),
                       after = match("metacheck", names(CONVERTERS)))
}
CONVERTER_LABELS <- c(
  bibr         = BIBR_LABEL,
  local_grobid = if (METACHECK_LOCAL) "Use GROBID on this computer (the PDF does not leave your computer)"
                 else "Use GROBID on this server (the PDF is converted here)",
  metacheck    = "Use GDPR compliant GROBID server at Eindhoven University of Technology",
  surf         = "Use metacheck's server on SURF Research Cloud (the Netherlands)",
  huggingface  = "Use Full GROBID via HuggingFace (USA)"
)
DEFAULT_CONVERTER <- if (nzchar(BIBR_URL)) "bibr" else
  if (nzchar(GROBID_LOCAL_URL)) "local_grobid" else "metacheck"

# One report, run in its own R process (see background_job.R): it starts with
# nothing loaded, so it loads metacheck and the helper files itself. Errors are
# raised as usual and shown to the user through explain_error(). Returns
# list(htmlpath, crossref_skipped).
paper_job <- function(pdf_path, tmp, convert_args, use_crossref, modules,
                      use_llm, llm_model, htmlpath, pdf_name = basename(pdf_path)) {
  suppressPackageStartupMessages(library(metacheck))
  source("render_report.R")
  source("shiny_progress.R")
  source("llm_modules.R")
  source("llm_first.R")
  use_shiny_progress()

  # This process's own LLM setting; the API keys come from the app's process
  # environment, which this process inherits. Only the checks in LLM_MODULES
  # (the power check) and LLM_EXTRA_MODULES use the model; see llm_modules.R.
  llm_only_for_listed_modules(use_llm)
  # metacheck caches model answers, including the paragraphs sent, on disk in
  # the working directory (this app's folder). The app promises not to store
  # manuscript text, so the cache is off for report jobs.
  if (exists("llm_cache", envir = asNamespace("metacheck"))) {
    metacheck::llm_cache(FALSE)
  }
  if (use_llm && startsWith(llm_model, "vllm/")) {
    # the local model: Ollama's OpenAI-compatible address on this server
    options(metacheck.llm.vllm.base_url =
              paste0(Sys.getenv("OLLAMA_BASE_URL"), "/v1"))
    if (!nzchar(Sys.getenv("VLLM_API_KEY"))) Sys.setenv(VLLM_API_KEY = "ollama")
    # a model that reasons before it answers needs longer answers
    max_tokens <- suppressWarnings(as.integer(Sys.getenv("METACHECK_LLM_MAX_TOKENS")))
    if (!is.na(max_tokens) && max_tokens > 0) metacheck::llm_max_tokens(max_tokens)
  }
  if (use_llm) metacheck::llm_model(llm_model)
  # with this server's model, the power check tries the models of
  # metacheck_llm_first_models first, with this one as the fallback (llm_first.R)
  if (use_llm && startsWith(llm_model, "vllm/")) llm_first_wrap("app")

  progress_step(0.05, "Converting PDF...")
  # convert_args: method and api_url (and backend) of the chosen converter.
  # The local bibr is called by this app's own client (bibr_client.R).
  if (identical(convert_args$method, "bibr")) {
    source("bibr_client.R")
    # bibr completes the references through Crossref only when the visitor
    # ticked "Query CrossRef" (which sends the reference list to Crossref).
    # pdf_name: the uploaded file's own name (Shiny saves it as 0.pdf)
    json <- bibr_convert(pdf_path, tmp, api_url = convert_args$api_url,
                         crossref = isTRUE(use_crossref), file_name = pdf_name)
  } else if (identical(convert_args$method, "surf")) {
    # metacheck's server on SURF Research Cloud (offered on the user's own
    # computer), which returns bibr JSON
    json <- metacheck::convert_bibr(pdf_path, tmp, backend = "surf")
  } else {
    json <- do.call(metacheck::convert,
                    c(list(pdf_path, tmp, crossref_lookup = FALSE), convert_args))
  }

  # convert() may "succeed" but return NA / no usable file for a corrupt,
  # scanned, or empty PDF. Catch that before we try to read it.
  if (length(json) == 0 || all(is.na(json)) ||
      !any(file.exists(stats::na.omit(as.character(json))))) {
    stop("Your PDF could not be converted. It may be scanned (image-only), ",
         "password-protected, corrupted, or not a real PDF. Please upload a ",
         "text-based PDF of the manuscript.", call. = FALSE)
  }

  progress_step(0.15, "Reading paper...")
  paper <- if (identical(convert_args$method, "bibr")) {
    bibr_read(json)   # bibr_client.R: read(), with a fallback for older metacheck
  } else {
    metacheck::read(json)
  }
  # A missing title (NA) makes metacheck's report() replace its whole header
  # with "NA": no styling, not self-contained (metacheck #497). Until that is
  # fixed, give the report a visible placeholder instead.
  ttl <- tryCatch(paper$info$title, error = function(e) NULL)
  if (is.null(ttl) || length(ttl) == 0 || is.na(ttl[1]) || !nzchar(trimws(ttl[1]))) {
    paper$info$title <- "(no title found in the PDF)"
  }

  # An empty/near-empty conversion reads OK but yields no usable text, so
  # the report would be blank. The extracted body lives in paper$text
  # (a data frame of text segments); warn rather than show an empty report.
  txt <- tryCatch(paper$text, error = function(e) NULL)
  n_text <- if (is.data.frame(txt)) nrow(txt) else length(txt)
  if (is.null(n_text) || n_text < 1) {
    stop("No readable text could be extracted from your PDF. It is likely ",
         "scanned (image-only) or has no selectable text layer. Please ",
         "upload a text-based PDF.", call. = FALSE)
  }

  crossref_skipped <- FALSE
  if (use_crossref) {
    progress_step(0.2, "Querying CrossRef (this can take a while)...")
    # Reference matching is non-essential: a CrossRef hiccup must NOT kill
    # an otherwise-good report. Degrade gracefully.
    paper <- tryCatch(metacheck::add_bib_match(paper), error = function(e) {
      crossref_skipped <<- TRUE
      paper
    })
  }

  # The modules fill the bar from 30% to 90%, with a line under it for every
  # step metacheck reports (see shiny_progress.R), labelled by module title.
  labels <- vapply(modules, function(m) {
    tryCatch(metacheck::module_info(m)$title, error = function(e) m) %||% m
  }, character(1))
  shiny_progress_modules(stats::setNames(labels, modules), from = 0.3, to = 0.9)
  render_report_no_quarto(paper, modules, htmlpath)

  progress_step(0.95, "Securing report...")
  list(htmlpath = htmlpath, crossref_skipped = crossref_skipped)
}

# LLM providers offered for the optional power check. Each entry defines the
# ellmer "provider/model" string, the env var holding the API key, the place to
# get a key, and a short region/privacy note. Mistral (France, EU) is the
# default so the LLM step does not route to the USA; Groq (USA) is offered too.
# Both are cheap (a fraction of a US cent per paper) and have free tiers.
LLM_PROVIDERS <- list(
  mistral = list(
    # mistral-medium: notably stronger extraction/reasoning than small, still
    # well under a US cent per paper. Returns clean fenced JSON for this task.
    label    = "Mistral (France, EU)",
    model    = "mistral/mistral-medium-latest",
    key_env  = "MISTRAL_API_KEY",
    keys_url = "https://console.mistral.ai/api-keys",
    region   = "EU (France)",
    privacy  = paste0(
      "Mistral AI is a French company and acts as a GDPR data processor for ",
      "API requests, governed by French law. Data is processed within the EU ",
      "or transferred only under EU-recognised safeguards (adequacy decisions ",
      "or Standard Contractual Clauses). This deployment has opted out of ",
      "model training, so your text is not used to train Mistral's models, ",
      "and is retained only transiently to process the request. This is the ",
      "most GDPR-friendly option."
    )
  ),
  groq = list(
    label    = "Groq (USA)",
    model    = "groq/openai/gpt-oss-20b",
    key_env  = "GROQ_API_KEY",
    keys_url = "https://console.groq.com/keys",
    region   = "USA",
    privacy  = paste0(
      "Groq is a US company; your text is processed in the United States ",
      "under Groq's Data Processing Addendum, with contractual safeguards ",
      "(Standard Contractual Clauses) for the international transfer. This ",
      "deployment has opted out of model training, so your text is not used ",
      "to train models. Choose this only if you are comfortable with US ",
      "processing of your manuscript text."
    )
  )
)
LLM_DEFAULT_PROVIDER <- "mistral"

# A model served by Ollama on this server (for example on a SURF Research Cloud
# workspace) is offered first, and preselected, when OLLAMA_BASE_URL and
# METACHECK_LLM_MODEL are set. No text leaves the server for this step, unless
# METACHECK_LLM_NAME names another server that the model runs on.
LLM_SERVER_NAME <- Sys.getenv("METACHECK_LLM_NAME")
# The server of the models tried before this one (metacheck_llm_first_*,
# llm_first.R), and those models; "" when there are none.
LLM_FIRST_MODELS <- gsub("\\s*,\\s*", ", ", trimws(Sys.getenv("METACHECK_LLM_FIRST_MODELS")))
LLM_FIRST_SERVER <- if (nzchar(Sys.getenv("METACHECK_LLM_FIRST_URL")) && nzchar(LLM_FIRST_MODELS))
  Sys.getenv("METACHECK_LLM_FIRST_NAME", "another server") else ""
# The GPU workspace asked before that server (metacheck_llm_gpu_*,
# llm_first.R) goes into the same two texts: "A, or else B" and the models of
# both.
LLM_GPU_MODELS <- gsub("\\s*,\\s*", ", ", trimws(Sys.getenv("METACHECK_LLM_GPU_MODELS")))
if (nzchar(Sys.getenv("METACHECK_LLM_GPU_URL")) && nzchar(LLM_GPU_MODELS)) {
  LLM_GPU_SERVER <- Sys.getenv("METACHECK_LLM_GPU_NAME", "the GPU workspace")
  LLM_FIRST_MODELS <- if (nzchar(LLM_FIRST_SERVER))
    paste0(LLM_GPU_MODELS, " on the first, ", LLM_FIRST_MODELS, " on the second") else LLM_GPU_MODELS
  LLM_FIRST_SERVER <- if (nzchar(LLM_FIRST_SERVER))
    paste0(LLM_GPU_SERVER, ", or else ", LLM_FIRST_SERVER) else LLM_GPU_SERVER
}
if (nzchar(Sys.getenv("OLLAMA_BASE_URL")) &&
    nzchar(Sys.getenv("METACHECK_LLM_MODEL"))) {
  LLM_PROVIDERS <- c(list(local = list(
    label    = if (identical(Sys.getenv("METACHECK_LLM_SHARED"), "true"))
      "The bibr server's model (SURF private network)"
      else if (nzchar(LLM_SERVER_NAME)) LLM_SERVER_NAME
      else if (METACHECK_LOCAL) "Ollama on this computer (start Ollama first)"
      else "This server (local model)",
    # Through metacheck's OpenAI-compatible ("vllm") route to Ollama's /v1
    # address: only that route switches off Qwen's reasoning step for
    # structured calls. Via "ollama/..." every power extraction ran out of
    # tokens (metacheck issue, see README). paper_job() sets the address.
    model    = paste0("vllm/", Sys.getenv("METACHECK_LLM_MODEL")),
    key_env  = "OLLAMA_BASE_URL",
    keys_url = "",
    # "server": another server, chosen by this server's administrators
    region   = if (nzchar(LLM_SERVER_NAME) &&
                   !identical(Sys.getenv("METACHECK_LLM_SHARED"), "true")) "server" else "local",
    privacy  = if (identical(Sys.getenv("METACHECK_LLM_SHARED"), "true")) paste0(
      "The model runs on the bibr server in the same SURF project, reached over ",
      "SURF's private network, so the paragraphs are not sent to an external provider."
    ) else if (nzchar(LLM_SERVER_NAME)) paste0(
      "The model runs on ", LLM_SERVER_NAME, ", a server chosen by the ",
      "administrators of this server; the paragraphs are sent there to be analysed."
    ) else paste0(
      "The model runs on ", HERE, ", so the paragraphs are not sent to an ",
      "external provider."
    )
  )), LLM_PROVIDERS)
  LLM_DEFAULT_PROVIDER <- "local"
  # models tried before this one (metacheck_llm_first_*, llm_first.R)
  if (nzchar(LLM_FIRST_SERVER)) {
    base <- LLM_PROVIDERS$local
    LLM_PROVIDERS$local$label <- paste0(LLM_FIRST_SERVER, ", otherwise ",
                                        sub("^This", "this", base$label))
    LLM_PROVIDERS$local$privacy <- paste0(
      "The model runs on ", LLM_FIRST_SERVER, " (", LLM_FIRST_MODELS, "), a server chosen ",
      "by the administrators of this server, when a model runs there; the paragraphs ",
      "are then sent there to be analysed. Otherwise: ", base$privacy)
  }
}

# On the user's own computer (the metacheck Docker image), the user's own API
# keys are used, so only the providers set up when installing are offered
# (Ollama, or a provider whose key is set), and the privacy notes say nothing
# about this server's agreements with the providers. METACHECK_SETTINGS_FILE
# names the file where a key can be added later.
if (METACHECK_LOCAL) {
  LLM_PROVIDERS <- Filter(function(p) nzchar(Sys.getenv(p$key_env)), LLM_PROVIDERS)
  for (p in intersect(c("mistral", "groq"), names(LLM_PROVIDERS))) {
    LLM_PROVIDERS[[p]]$privacy <- sub(" This deployment has opted out of model training[^.]*\\.", paste0(
      " Whether your text may be used to train the provider's models depends on ",
      "the settings of your own account with the provider."), LLM_PROVIDERS[[p]]$privacy)
  }
  LLM_DEFAULT_PROVIDER <- names(LLM_PROVIDERS)[1]   # NA when there is none
}
LLM_SETTINGS_FILE <- Sys.getenv("METACHECK_SETTINGS_FILE", "the file .env in Metacheck's folder")

# On the user's own computer, Ollama is a program they start themselves, so
# check that it answers and has the model before a report starts. Without
# this, a stopped Ollama is reported as an unreachable PDF-conversion server
# (explain_error() matches "connection refused"). Returns "" when all is well.
ollama_problem <- function() {
  url   <- Sys.getenv("OLLAMA_BASE_URL")
  model <- Sys.getenv("METACHECK_LLM_MODEL")
  tags <- tryCatch(
    httr2::request(url) |> httr2::req_url_path_append("api", "tags") |>
      httr2::req_timeout(3) |> httr2::req_perform() |> httr2::resp_body_json(),
    error = function(e) NULL)
  if (is.null(tags)) {
    return(sprintf(paste0("Ollama could not be reached at %s. Start Ollama on ",
      "this computer, or switch the LLM off in the Options tab."), url))
  }
  names <- vapply(tags$models, function(m) m$name %||% "", character(1))
  if (!model %in% c(names, sub(":latest$", "", names))) {
    return(sprintf(paste0("Ollama on this computer does not have the model %s. ",
      "Download it with the command: ollama pull %s"), model, model))
  }
  ""
}


## UI -----------------------------------------------------------------------
report_tab <- tabItem(
  tabName = "report_tab",
  h2("Generate a Metacheck Report"),
  tags$p(
    "This shiny app provides easy access to ",
    tags$a("Metacheck", href = "https://www.scienceverse.org/metacheck/",
           target = "_blank"),
    ". Metacheck is open source software to check manuscripts for best ",
    "practices developed by Lisa DeBruine and Daniel Lakens."
  ),
  tags$p(
    "See the ",
    tags$a("Metacheck Manual",
           href = "https://www.scienceverse.org/metacheck_book",
           target = "_blank"),
    " for a detailed explanation of the software. You can report ",
    tags$a("bugs", href = "https://github.com/scienceverse/metacheck/issues",
           target = "_blank"),
    "."
  ),
  tags$p(
    "Select a PDF file below. The report will be generated automatically. ",
    "Three modules that can take a lot of time (reference accuracy, data ",
    "check, and codebook check) are turned off by default. You can include ",
    "these checks by updating the options (but be patient when running the ",
    "checks). When it is ready, a ",
    tags$b("View Report"), " button will appear — click it to open the report ",
    "in a new browser tab."
  ),
  if (!METACHECK_LOCAL) tags$div(class = "capacity-note capacity-warn",
    icon("triangle-exclamation"),
    tags$b(" Busy server? Please try again in a few minutes. "),
    "This is a shared research server with limited capacity. Each report takes ",
    "up to a minute or two, and only a few can run at the same time. If the ",
    "server is at capacity when you upload, you'll see a message asking you to ",
    "try again shortly — just wait a few minutes and upload again. Your request ",
    "is never lost silently. Thank you for your patience."
  ),
  if (!METACHECK_LOCAL) uiOutput("busy_banner"),
  uiOutput("api_key_notice"),
  tags$div(class = "pdf-upload",
    fileInput("upload_pdf", NULL, multiple = FALSE, accept = ".pdf",
              width = "100%",
              buttonLabel = tagList(icon("upload"), "Upload PDF"),
              placeholder = "No file selected")
  ),
  tags$p(class = "upload-hint",
    sprintf("Please upload a text-based PDF of a single manuscript (max %d MB). ",
            MAX_UPLOAD_MB),
    "Scanned (image-only) or password-protected PDFs cannot be processed."),
  box(title = "Privacy", collapsible = TRUE, width = 12,
    tags$p("Change the settings in the 'Options' tab to enable or disable ",
           "checks that use external servers."),
    uiOutput("gdpr_privacy_ui"),
    actionButton("options_update", "Update Options",
                 icon = icon("arrow-right"), class = "btn-options-done")
  ),
  uiOutput("report_status_ui")
)

report_view_tab <- tabItem(
  tabName = "report_view_tab",
  h2("Your Metacheck Report"),
  uiOutput("report_view_ui")
)

options_tab <- tabItem(
  tabName = "options_tab",
  h2("Options"),
  tags$p(
    "These settings control what metacheck sends to, or retrieves from, ",
    "external servers when generating a report. You can leave them at their ",
    "defaults, or adjust them here before uploading a PDF."
  ),
  box(title = NULL, collapsible = FALSE, width = 12,

    radioButtons(
      "grobid_server_choice", "PDF Conversion Server:",
      choiceNames = unname(as.list(CONVERTER_LABELS[names(CONVERTERS)])),
      choiceValues = as.list(names(CONVERTERS)),
      selected = DEFAULT_CONVERTER
    ),

    tags$div(class = "report-checks",
      checkboxInput("query_crossref",
                    "Query CrossRef and run reference accuracy check",
                    value = FALSE),
      tags$span("Send full references to CrossRef API (can take a while)"),
      checkboxInput("query_pubpeer", "Query PubPeer", value = TRUE),
      tags$span("Send reference DOIs to PubPeer API"),
      checkboxInput("query_repos", "Query Data Repositories", value = TRUE),
      tags$span("Use API to query repositories such as GitHub, Zenodo, and the OSF"),
      checkboxInput("query_data_codebook",
                    "Run data check and codebook check",
                    value = FALSE),
      tags$span("Checks the data files and codebook in linked repositories (can take several minutes)")
    ),

    tags$hr(),

    ## --- Optional LLM power check ----------------------------------------
    tags$h4("Optional: LLM for the power, ethics and non-significant p-value checks"),
    tags$p(
      "The power, ethics and non-significant p-value checks can optionally use a ",
      "large language model: to check whether power analyses report the required ",
      "information, whether a paper needs an ethics statement and has one, and ",
      "whether non-significant p-values are misinterpreted. The ethics and ",
      "non-significant p-value checks use it only when the model is gpt-oss:120b, ",
      "the model they were validated with. ",
      if (METACHECK_LOCAL) {
        "It uses the model that was set up when Metacheck was installed."
      } else {
        "The LLM is provided for you — no API key needed; just pick a provider."
      }
    ),
    # On the user's own computer without a model set up: how to add one.
    if (METACHECK_LOCAL && !length(LLM_PROVIDERS)) tags$p(class = "llm-key-panel",
      "No language model is set up. To use one, add your Mistral API key to ",
      tags$code(LLM_SETTINGS_FILE), " as a line ", tags$code("MISTRAL_API_KEY=..."),
      " and start Metacheck again. You can get a key on ",
      tags$a("Mistral's website", href = "https://console.mistral.ai/api-keys",
             target = "_blank"), "."
    ),
    if (length(LLM_PROVIDERS)) checkboxInput("use_llm", tags$b("Use the LLM for the power, ethics and non-significant p-value checks"), value = FALSE),
    if (length(LLM_PROVIDERS)) conditionalPanel(
      condition = "input.use_llm == true",
      tags$div(class = "llm-key-panel",
        radioButtons(
          "llm_provider", "LLM provider:",
          choiceNames  = unname(lapply(LLM_PROVIDERS, `[[`, "label")),
          choiceValues = unname(names(LLM_PROVIDERS)),
          selected     = LLM_DEFAULT_PROVIDER
        ),
        uiOutput("llm_cost_note")
      )
    ),

    tags$br(),
    actionButton("options_done", "Done — back to Create Report",
                 icon = icon("arrow-left"), class = "btn-options-done")
  ),
  api_keys_box(KEY_SERVICES)
)

ui <- dashboardPage(
  skin = "black",
  dashboardHeader(title = "metacheck"),
  dashboardSidebar(
    sidebarMenu(
      id = "tabs",
      menuItem("Create Report", tabName = "report_tab",
               icon = icon("file-pdf"), selected = TRUE),
      menuItem("Report", tabName = "report_view_tab", icon = icon("eye")),
      menuItem("Options", tabName = "options_tab", icon = icon("sliders"))
    ),
    HTML("<img src='images/logo.png' alt='Logo' style='width: 85%; margin: 1em;' />")
  ),
  dashboardBody(
    shinyjs::useShinyjs(),
    tags$head(
      tags$link(rel = "stylesheet", type = "text/css", href = "custom.css"),
      tags$script(src = "custom.js")
    ),
    tabItems(report_tab, report_view_tab, options_tab)
  )
)


## server -------------------------------------------------------------------
server <- function(input, output, session) {
  # One row per visit. See the note above: this counts visits, not people.
  usage_record("session")

  # The rendered report is held in memory (raw bytes), never left on disk and
  # never exposed as a static file. report_url is a session-scoped, unguessable
  # endpoint that streams those bytes; it is only valid for this session.
  report_html     <- reactiveVal(NULL)       # raw vector of the HTML, or NULL
  report_url      <- reactiveVal("")         # in-memory serving URL for this run
  report_running  <- reactiveVal(FALSE)
  report_error    <- reactiveVal("")
  report_filename <- reactiveVal("")
  last_finished   <- reactiveVal(0)          # time the last report finished (cooldown)

  observeEvent(input$options_done,   updateTabItems(session, "tabs", "report_tab"))
  observeEvent(input$options_update, updateTabItems(session, "tabs", "options_tab"))

  ### Live server-capacity banner --------------------------------------------
  # Polls the shared slot count so users see whether the server is at capacity
  # BEFORE they upload, rather than being surprised by a busy message.
  output$busy_banner <- renderUI({
    invalidateLater(5000, session)           # refresh every 5s
    inuse <- report_slots_in_use()
    if (inuse >= MAX_CONCURRENT_REPORTS) {
      tags$div(class = "busy-banner busy-full",
        icon("hourglass-half"),
        sprintf(" The server is at capacity (%d of %d reports running). ",
                inuse, MAX_CONCURRENT_REPORTS),
        "You can still upload, but you may be asked to wait a moment.")
    } else if (inuse > 0) {
      tags$div(class = "busy-banner busy-some",
        icon("spinner", class = "fa-spin"),
        sprintf(" %d of %d report slots in use. Capacity available.",
                inuse, MAX_CONCURRENT_REPORTS))
    } else NULL
  })

  output$api_key_notice <- renderUI(
    api_key_notice(KEY_SERVICES, session, where = "in the Options tab"))

  # The currently selected LLM provider definition (defaults to the default).
  llm_provider <- reactive({
    if (!length(LLM_PROVIDERS)) return(NULL)   # none set up on the user's own computer
    p <- input$llm_provider %||% LLM_DEFAULT_PROVIDER
    LLM_PROVIDERS[[p]] %||% LLM_PROVIDERS[[LLM_DEFAULT_PROVIDER]]
  })

  # Is the LLM power check requested for this run? (just the toggle now -- the
  # API key is provided by the server, not the user.)
  llm_requested <- reactive(isTRUE(input$use_llm))

  ### LLM provider: cost + privacy/GDPR note --------------------------------
  output$llm_cost_note <- renderUI({
    prov <- llm_provider()
    tags$div(class = "llm-cost-note",
      tags$p(
        icon("circle-info"),
        " This uses the ", tags$code(sub("^[^/]+/", "", prov$model)),
        " model on ", tags$b(prov$label), ".",
        if (identical(prov$region, "local")) {
          paste0(" It runs on ", HERE, ", so there is no cost to you.")
        } else if (identical(prov$region, "server")) {
          " This server provides it, so there is no cost to you."
        } else if (METACHECK_LOCAL) {
          " It uses your own API key, so it counts towards your plan with the provider."
        } else {
          " The API key is provided by this server, so there is no cost to you."
        }
      ),
      tags$p(
        tags$b("Privacy & GDPR. "),
        "When enabled, only the paragraphs of your manuscript that mention ",
        "statistical power are sent to the provider's API to be analysed — the ",
        "rest of your paper is not sent. This app never stores your manuscript ",
        "text or the report; both exist only in memory for your session. ",
        prov$privacy
      )
    )
  })

  ### Privacy panel ----------------------------------------------------------
  output$gdpr_privacy_ui <- renderUI({
    use_crossref <- isTRUE(input$query_crossref)
    use_pubpeer  <- isTRUE(input$query_pubpeer)
    use_repos    <- isTRUE(input$query_repos)
    use_llm      <- llm_requested()
    grobid       <- input$grobid_server_choice %||% DEFAULT_CONVERTER

    grobid_use_text <- switch(grobid,
      "bibr"        = if (BIBR_REMOTE) {
        "\U0001F512 The PDF file is converted with bibr on another server of this research collaboration, over SURF Research Cloud's private network. Reference lists are looked up in CrossRef."
      } else {
        "\U0001F512 The PDF file is converted on this server with bibr. Reference lists are looked up in CrossRef."
      },
      "local_grobid" = paste0("\U0001F512 The PDF file is converted on ", HERE,
                              " with GROBID; it is not sent to another server."),
      "metacheck"   = "\U0001F6E1️ The PDF file is converted using a GDPR compliant server at Eindhoven University of Technology.",
      "surf"        = "\U0001F6E1️ The PDF file is converted on metacheck's server on SURF Research Cloud (the Netherlands), which deletes it after the conversion.",
      "huggingface" = "\U0001F310 The PDF file is converted using an external server (HuggingFace, USA).",
      "The PDF file is converted using an external server."
    )

    if (use_crossref || use_pubpeer) {
      apis <- "CrossRef and PubPeer"
      if (!use_crossref) apis <- "PubPeer, but not CrossRef,"
      if (!use_pubpeer)  apis <- "CrossRef, but not PubPeer,"
      doi_use_text <- sprintf("\U0001F310 DOIs are sent to %s to retrieve information about references.", apis)
    } else {
      doi_use_text <- "\U0001F512 DOIs are not sent to CrossRef or PubPeer to retrieve information about references."
    }

    repo_use_text <- if (use_repos) {
      "\U0001F310 APIs are used to retrieve information from online data repositories about linked URLs."
    } else {
      "\U0001F512 We will not retrieve information from online data repositories about linked URLs."
    }

    llm_use_text <- if (use_llm && identical(llm_provider()$model, LLM_PROVIDERS$local$model) &&
                        nzchar(LLM_FIRST_SERVER)) {
      sprintf("\U0001F310 An LLM is enabled on %s (model %s) when a model runs there, otherwise on %s: model %s. The paragraphs about power analyses are used, and, when the model is gpt-oss:120b, also the sentences with non-significant p-values and the text that the ethics check reads; they are sent there.",
              LLM_FIRST_SERVER, LLM_FIRST_MODELS,
              if (identical(llm_provider()$region, "server")) LLM_SERVER_NAME else HERE,
              sub("^[^/]+/", "", llm_provider()$model))
    } else if (use_llm && identical(llm_provider()$region, "local")) {
      sprintf("\U0001F512 An LLM is enabled on %s: model %s. The paragraphs about power analyses are used, and, when the model is gpt-oss:120b, also the sentences with non-significant p-values and the text that the ethics check reads; they are not sent to an external provider.",
              HERE, sub("^[^/]+/", "", llm_provider()$model))
    } else if (use_llm && identical(llm_provider()$region, "server")) {
      sprintf("\U0001F310 An LLM is enabled on %s: model %s. The paragraphs about power analyses are used, and, when the model is gpt-oss:120b, also the sentences with non-significant p-values and the text that the ethics check reads; they are sent there.",
              llm_provider()$label, sub("^[^/]+/", "", llm_provider()$model))
    } else if (use_llm) {
      prov <- llm_provider()
      lock <- if (identical(prov$region, "EU (France)")) "\U0001F6E1️" else "\U0001F310"
      detail <- if (identical(prov$region, "EU (France)")) {
        "Mistral acts as a GDPR data processor (French law; EU adequacy/SCC safeguards)."
      } else {
        "Processed in the USA under Groq's Data Processing Addendum (SCC safeguards)."
      }
      # with the user's own key (their own computer), training depends on their account
      training <- if (METACHECK_LOCAL) {
        "Whether your text may be used to train models depends on your own account with the provider."
      } else {
        "This deployment has opted out of model training, so your text is not used to train models."
      }
      sprintf("%s An LLM is enabled via %s: model %s. Only the power-related paragraphs are sent. %s %s",
              lock, prov$label, sub("^[^/]+/", "", prov$model), detail, training)
    } else {
      "\U0001F512 No LLM is used (the LLM for the power, ethics and non-significant p-value checks is off)."
    }

    tags$ul(
      tags$li(grobid_use_text),
      tags$li(doi_use_text),
      tags$li(repo_use_text),
      tags$li(llm_use_text)
    )
  })

  ### Generate report on upload ---------------------------------------------
  # Stops this session's running report, if any (set below).
  stop_job <- NULL

  observeEvent(input$upload_pdf, {
    req(input$upload_pdf)

    # Gate 1: per-session guards. One report at a time per browser, and a short
    # cooldown after the previous one so a single user can't hammer the server.
    if (isTRUE(report_running())) {
      showNotification("A report is already being generated in this session. ",
                       "Please wait for it to finish.", type = "warning")
      return(invisible())
    }
    wait <- REPORT_COOLDOWN_SECONDS - (as.numeric(Sys.time()) - last_finished())
    if (wait > 0) {
      showNotification(sprintf("Please wait %d more second%s before generating another report.",
                               ceiling(wait), if (ceiling(wait) == 1) "" else "s"),
                       type = "warning")
      return(invisible())
    }

    # Gate 2: global capacity. Atomically claim one of the limited slots shared
    # across all sessions/processes. If the server is at capacity, tell the user
    # clearly instead of silently queuing (which leads to timeouts/disconnects).
    slot <- report_slot_acquire()
    if (!nzchar(slot)) {
      report_error(sprintf(
        "The server is busy generating other reports right now (limit %d at a time). Please try again in a minute.",
        MAX_CONCURRENT_REPORTS))
      report_running(FALSE)
      return(invisible())
    }

    report_html(NULL); report_url("")
    report_error(""); report_running(TRUE); report_filename("")

    files <- input$upload_pdf
    report_filename(files$name)
    htmlpath <- tempfile(fileext = ".html")
    tmp <- tempfile(); dir.create(tmp, showWarnings = FALSE)

    # Runs once, when the report ends in any way (done, failed, or the
    # visitor left).
    cleanup <- function() {
      # Release the global capacity slot and start this session's cooldown.
      report_slot_release(slot)
      last_finished(as.numeric(Sys.time()))
      report_running(FALSE)
      # Delete the uploaded PDF and ALL render intermediates (qmd, figures,
      # any stray html) right now -- not just at session end.
      unlink(tmp, recursive = TRUE)
      if (!is.null(files$datapath)) unlink(files$datapath)
      if (file.exists(htmlpath)) unlink(htmlpath)
      stop_job <<- NULL
    }

    # Decide LLM use for this run. The provider's API key is supplied by the
    # server (loaded from .Renviron into the process env), not by the user.
    prov     <- llm_provider()
    use_llm  <- isTRUE(input$use_llm)
    if (use_llm && !nzchar(Sys.getenv(prov$key_env))) {
      report_error(explain_error(paste0(
        sprintf("The LLM is enabled for %s, but this server ", prov$label),
        sprintf("has no %s configured. Choose another provider or ", prov$key_env),
        "switch the LLM off.")))
      cleanup()
      return(invisible())
    }
    if (use_llm && METACHECK_LOCAL &&
        identical(input$llm_provider %||% LLM_DEFAULT_PROVIDER, "local")) {
      problem <- ollama_problem()
      if (nzchar(problem)) {
        report_error(problem)
        cleanup()
        return(invisible())
      }
    }

    use_crossref <- isTRUE(input$query_crossref)
    modules <- VALIDATED_MODULES
    if (!isTRUE(input$query_pubpeer)) modules <- setdiff(modules, "ref_pubpeer")
    # prereg_check also contacts the OSF and AsPredicted, so it goes too
    # (metacheck #495; the checkbox description names the OSF).
    if (!isTRUE(input$query_repos))
      modules <- setdiff(modules, c("repo_check", "code_check",
                                    "data_check", "codebook_check",
                                    "scale_check", "prereg_check"))
    # data_check/codebook_check are the slowest modules (can take several
    # minutes), so they are opt-in even when repositories are queried.
    # (scale_check reports what codebook_check finds in the data, and would
    # run codebook_check itself without it)
    if (!isTRUE(input$query_data_codebook))
      modules <- setdiff(modules, c("data_check", "codebook_check", "scale_check"))

    # The report itself is made in its own R process (paper_job(), via
    # background_job.R), so this app stays responsive for other visitors.
    job <- bg_start(paper_job, list(
      pdf_path = files$datapath, pdf_name = files$name, tmp = tmp,
      convert_args = CONVERTERS[[input$grobid_server_choice %||% DEFAULT_CONVERTER]],
      use_crossref = use_crossref, modules = modules,
      use_llm = use_llm, llm_model = prov$model %||% "", htmlpath = htmlpath
    ), keys = api_keys_entered(input, KEY_SERVICES))
    stop_watch <- bg_watch(job, session, "Generating report",
      heartbeat = slot, max_minutes = 30,
      on_done = function(result) {
        if (isTRUE(result$crossref_skipped)) {
          showNotification(
            "Reference lookup (CrossRef) was skipped (slow or unavailable); the rest of the report was still generated.",
            type = "warning", duration = 8)
        }
        # Read the self-contained HTML into memory, then delete it from disk
        # immediately so no report file lingers and nothing is served as a
        # static file. (Quarto must write a file to render; we don't keep it.)
        report_html(readBin(result$htmlpath, "raw",
                            n = file.info(result$htmlpath)$size))
        unlink(result$htmlpath)

        # Anonymous usage statistics: one finished report, and how many check
        # modules produced it. Recorded here, after the render succeeded, so a
        # failed attempt is not counted as a report. Nothing about the paper
        # itself is recorded.
        usage_record("report", 1L, length(modules))

        # Register a session-scoped, in-memory endpoint that streams the bytes.
        # The URL is unguessable and only valid for this Shiny session; nothing
        # touches disk. We re-register on each run to get a fresh URL.
        url <- session$registerDataObj(
          name = "metacheck_report",
          data = report_html(),
          filter = function(data, req) {
            shiny::httpResponse(
              200, "text/html; charset=utf-8", data
            )
          }
        )
        report_url(url)
        # Show the report automatically, the way the local desktop app does --
        # but WITHOUT window.open(). A new browser tab opened after an async
        # render (not a direct click) is killed by popup blockers. Instead we
        # switch to an in-app "Report" tab that holds an iframe pointing at the
        # in-memory endpoint; that needs no popup and no user gesture, so it
        # "just appears".
        updateTabItems(session, "tabs", "report_view_tab")
        cleanup()
      },
      on_error = function(msg) {
        report_error(explain_error(msg))
        cleanup()
      }
    )
    stop_job <<- function() {
      stop_watch()
      cleanup()
    }
  }, ignoreNULL = TRUE)

  ### Report status ----------------------------------------------------------
  output$report_status_ui <- renderUI({
    running <- report_running(); err <- report_error()
    have    <- !is.null(report_html()) && nzchar(report_url())
    if (running) {
      shiny::p(icon("spinner", class = "fa-spin"),
               " Generating report, please wait...")
    } else if (nzchar(err)) {
      shiny::p(style = "color: #c0392b;", icon("circle-xmark"), " Error: ", err)
    } else if (have) {
      tagList(
        shiny::p(style = "color: #27ae60;", icon("circle-check"),
                 " Report generated successfully. It has opened in the ",
                 tags$b("Report"), " tab. Use ", tags$b("View Report"),
                 " to return to it, or ", tags$b("Open in new tab"),
                 " for a full-screen view."),
        actionButton("report_view", "View Report", icon = icon("eye")),
        uiOutput("report_open_tab_ui", inline = TRUE),
        downloadButton("report_dl", "Download HTML"),
        tags$div(class = "report-save-note",
          icon("triangle-exclamation"),
          tags$b(" Save your report to keep it. "),
          "To protect your privacy, this report is ",
          tags$b("not stored on the server"), " — it only lives in this browser ",
          "session's memory (RAM) and is gone for good when you close or reload ",
          "this tab, or after a period of inactivity. This is deliberate: it ",
          "means your paper and its report are never written to disk where ",
          "others could access them. Use ", tags$b("Download HTML"),
          " to save a permanent copy now. The viewed tab is a temporary, ",
          "session-only view; opening it later will not work."
        )
      )
    } else NULL
  })

  # "View Report" simply returns the user to the in-app Report tab (no popup).
  observeEvent(input$report_view, {
    if (!nzchar(report_url())) return(NULL)
    updateTabItems(session, "tabs", "report_view_tab")
  })

  ### In-app Report tab ------------------------------------------------------
  # The report is shown automatically here in a full-width/tall iframe pointing
  # at the session-scoped in-memory endpoint. No window.open(), so nothing is
  # blocked by popup blockers; nothing extra touches disk.
  output$report_view_ui <- renderUI({
    url <- report_url()
    if (is.null(report_html()) || !nzchar(url)) {
      return(shiny::p(class = "report-empty",
        icon("circle-info"),
        " No report yet. Upload a PDF on the ", tags$b("Create Report"),
        " tab; your report will appear here automatically when it's ready."))
    }
    tagList(
      tags$div(class = "report-view-actions",
        tags$a(href = url, target = "_blank", class = "btn btn-default",
               icon("up-right-from-square"), " Open in new tab"),
        downloadButton("report_dl2", "Download HTML")
      ),
      tags$iframe(src = url, class = "report-frame")
    )
  })

  # Real <a> link (a direct user-gesture navigation), offered as a full-screen
  # fallback. Unlike a server-round-trip window.open(), this is not popup-blocked.
  output$report_open_tab_ui <- renderUI({
    url <- report_url()
    if (!nzchar(url)) return(NULL)
    tags$a(href = url, target = "_blank", class = "btn btn-default",
           icon("up-right-from-square"), " Open in new tab")
  })

  report_download <- downloadHandler(
    filename = function() "metacheck_report.html",
    content  = function(file) {
      bytes <- report_html()
      if (!is.null(bytes)) writeBin(bytes, file)
    }
  )
  output$report_dl  <- report_download   # on Create Report tab
  output$report_dl2 <- report_download   # on Report tab

  # A visitor who leaves mid-report frees the server: the report's process is
  # stopped and its slot and files are released.
  session$onSessionEnded(function() {
    if (!is.null(stop_job)) stop_job()
  })
}

shinyApp(ui, server)
