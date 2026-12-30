# api.R ----------------------------------------------------------------------
# metacheck web interface (SURF Research Cloud component), run by plumber.
#
# Send a paper (PDF, Word, or XML such as JATS) and get a metacheck report back,
# from any language.
#
# With a job (for websites and long papers):
#   POST /jobs                 file + kind (report | check | convert | repocheck) -> job id
#                              (instead of a file: a link to the paper's file
#                              online in the field paper_url, which the
#                              worker downloads)
#   GET  /jobs/{id}            status: queued | running | done | failed, step, position
#   GET  /jobs/{id}/result     the result once done
# In one call (waits for the result; same queue):
#   POST /report               paper or bibr JSON -> HTML report
#   POST /check                paper or bibr JSON -> module results as JSON
#   POST /convert              paper              -> bibr JSON
#   POST /repocheck            .zip of a data/code folder, or a link to an
#                              online repository (field url) -> HTML report of
#                              repo_check, code_check and data_check; or, with
#                              modules=<an installed module>,
#                              that module's report
# Other:
#   GET  /modules, GET /health; documentation at /__docs__/ (under /api/).
#
# Jobs run in separate R processes (worker.R, via callr), at most
# METACHECK_API_WORKERS at a time (default 2), so this process stays free to
# answer. Uploads are deleted once a worker has read them; results are deleted
# RESULT_KEEP_MINUTES after they are finished. The job id is a random UUID: only
# whoever submitted a job can fetch its result.
#
# A request may carry the sender's own API keys for the data repositories
# (fields key_github, key_osf, key_dryad, key_researchbox, key_gitlab,
# key_openalex), used for that job only instead of the server's keys; see
# "visitors' own API keys" below. GET /health lists the server's keys that
# were refused or reached their limit (key_problems).
#
# A paper is a PDF, a Word file (.docx or the older .doc), or an XML file
# (JATS, such as a publisher's or Quarto's `format: jats`, Elsevier, Wiley and
# the other XML formats metacheck reads). metacheck reads .docx and XML itself
# (metacheck::read()). PDFs, and .doc files made into a PDF by LibreOffice, are
# converted by the bibr server the component is connected to (BIBR_API_URL /
# BIBR_API_KEY), or, when bibr fails, by the GROBID server in
# METACHECK_GROBID_URL (see worker.R). Only the modules the paper report app
# offers can be requested.

suppressPackageStartupMessages({
  library(plumber)
  library(promises)
})

API_DIR <- getwd()
JOBS_DIR <- Sys.getenv("METACHECK_API_JOBS", "/var/lib/metacheck-api/jobs")
dir.create(JOBS_DIR, recursive = TRUE, showWarnings = FALSE, mode = "0700")
MAX_WORKERS <- as.integer(Sys.getenv("METACHECK_API_WORKERS", "2"))
MAX_WAITING <- 20L                  # queued jobs; more are refused (HTTP 503)
RESULT_KEEP_MINUTES <- as.numeric(Sys.getenv("METACHECK_API_KEEP_MINUTES", "60"))
JOB_TIMEOUT_MINUTES <- 30
# A job with database=true (a paper of a corpus run, stored in the Scienceverse
# Database, issue #63): deposits with thousands of files took 23 to 93 minutes
# in the Psychological Science run (metacheck #908).
DATABASE_TIMEOUT_MINUTES <- 150
# While this file exists, no queued job is started: new jobs are still taken
# and wait, running ones finish. metacheck-auto-update makes it before an
# update and removes it when done, so an update does not have to wait for a
# moment without any job, which a steady stream of jobs never leaves. In
# /run, which is emptied at every boot, so the service is never left drained.
DRAIN_FILE <- Sys.getenv("METACHECK_API_DRAIN_FILE", "/run/metacheck-api.drain")
# Running a repository's code (metacheck's reproducibility check) in the
# Docker sandbox set up by the playbook (tasks/sandbox.yml): only when the
# playbook found everything in place (METACHECK_SANDBOX=on).
# In the metacheck Docker image (scienceverse/metacheck_platform_docker),
# METACHECK_SANDBOX=process: the code runs as a process inside that container,
# which is then the boundary (worker.R, .code_sandbox()).
SANDBOX_PROCESS <- identical(Sys.getenv("METACHECK_SANDBOX"), "process")
SANDBOX_ON <- identical(Sys.getenv("METACHECK_SANDBOX"), "on") || SANDBOX_PROCESS
# TRUE in that image, which runs this interface on the user's own computer;
# the website then shows its texts for that computer (site/local.js).
METACHECK_LOCAL <- identical(tolower(Sys.getenv("METACHECK_LOCAL")), "true")
SANDBOX_ROOT <- "/srv/metacheck-sandbox"
SANDBOX_BIN <- Sys.getenv("METACHECK_SANDBOX_BIN", "/opt/metacheck-component/sandbox-bin")
SANDBOX_TIMEOUT_MINUTES <- 60       # a job that runs code may take longer
# A job that runs code is stopped only this long after SANDBOX_TIMEOUT_MINUTES.
# Its code must be done 10 minutes before that limit (worker.R,
# CODE_REPORT_MINUTES), so the checks after it and the report have that time and
# this margin as well: a job stopped here returns nothing at all, not even the
# report on what did run. On 12 November 2026 a medRxiv preprint with 10,658
# files in its repositories was stopped at 60 minutes, 3 minutes after its code
# check ended, before its report; 23 of the 29 PsyArXiv preprints that failed
# on the server had failed the same way.
JOB_GRACE_MINUTES <- 10
MAX_UPLOAD_BYTES <- 50 * 1024^2     # PDF or bibr JSON
MAX_ZIP_BYTES <- 500 * 1024^2       # .zip of a data/code folder (as metacheck's repocheck app)
MIN_FREE_DISK_MB <- 10000           # refuse new jobs when less is free (as the repocheck app)
# Use log: one line per finished job, in metacheck's usage folder (as the app's
# own counts). See .usage_record().
USAGE_DIR <- Sys.getenv("METACHECK_USAGE_DIR", file.path(JOBS_DIR, "..", "metacheck-usage"))

# The modules the paper report app offers (app/app.R, VALIDATED_MODULES).
# ref_accuracy is left out for now: it counted references whose DOI only
# Crossref found neither as checked nor as without a DOI, and most of its
# flags are errors in reading the PDF (metacheck NEWS, 0.4.1.5).
# ethics_check last: it reads the results of power, stat_p_exact, stat_check,
# repo_check, data_check and prereg_check (metacheck #695, point 18)
ALLOWED_MODULES <- c(
  "power", "marginal", "prereg_check",
  "ref_pubpeer", "ref_retraction", "ref_replication",
  "stat_check", "stat_p_exact", "stat_p_nonsig", "stat_effect_size",
  "repo_check", "code_check", "data_check", "codebook_check",
  # the scales in the shared data, when the installed metacheck has the
  # module (0.6.0.1 and later); it runs after codebook_check (worker.R)
  # (asked without stopping the start of the interface when metacheck's list
  # of modules cannot be read)
  if (isTRUE(tryCatch("scale_check" %in% metacheck::module_list()$name, error = function(e) FALSE))) "scale_check",
  "ethics_check"
)
# Modules a job may name in `modules`, but that are listed nowhere: not in GET
# /modules, from which the website makes its list of checks, and not in error
# messages. reg_check is not ready for visitors (Daniel Lakens, 30 December
# 2026). It needs a RegCheck server on this workspace (metacheck_regcheck) and a
# metacheck that can use it.
UNLISTED_MODULES <- c(
  if (nzchar(Sys.getenv("REGCHECK_BASE_URL")) &&
      utils::packageVersion("metacheck") >= "0.6.2.22") "reg_check"
)
# Default: the modules that need no other online service, so a report is quick.
DEFAULT_MODULES <- c(
  "power", "marginal", "stat_check", "stat_p_exact",
  "stat_p_nonsig", "stat_effect_size", "ethics_check"
)

# ---- visitors' own API keys ---------------------------------------------------
# The server's keys are environment variables (from /home/shiny/.Renviron),
# which every worker inherits. A sender's own keys (form fields key_<service>)
# take their place for that job only (metacheck::api_keys_use() in worker.R).
# They are kept in this process's memory until the job starts and handed to
# its worker; they are never written to the job's folder, which keeps the
# job's description and result for an hour. A job still waiting when this
# service restarts runs with the server's keys.
KEY_SERVICES <- c("github", "osf", "dryad", "researchbox", "gitlab", "openalex")
job_keys <- new.env()
started_keys <- new.env()      # keys of running jobs, for .restart_job()
# metacheck's messages call the server's keys "provided by metacheck", except
# on someone's own computer
options(metacheck.keys.shared = !METACHECK_LOCAL)

.parse_keys <- function(fields) {
  keys <- lapply(KEY_SERVICES, function(s) trimws(fields[[paste0("key_", s)]] %||% ""))
  names(keys) <- KEY_SERVICES
  keys[nzchar(unlist(keys))]
}

# The server's keys that were refused or reached their limit, with the
# message for the visitor (metacheck::api_key_status()); none with a
# metacheck older than that function. problem ("rejected" or "limit"),
# source ("server", or "none" for the limit without a key) and until are for
# the server watch's own message (watch.R).
.key_problems <- function() {
  if (!exists("api_key_status", envir = asNamespace("metacheck"))) return(list())
  st <- tryCatch(metacheck::api_key_status(), error = function(e) NULL)
  if (is.null(st)) return(list())
  st <- st[!is.na(st$message), , drop = FALSE]
  lapply(seq_len(nrow(st)), function(i) {
    list(service = st$service[i], label = st$label[i],
         message = st$message[i], url = st$url[i],
         problem = st$problem[i], source = st$source[i],
         until = if (is.na(st$until[i])) NULL
                 else format(st$until[i], "%Y-%m-%d %H:%M UTC", tz = "UTC"))
  })
}

.now <- function() format(Sys.time(), "%Y-%m-%dT%H:%M:%S%z")
.job_dir <- function(id) file.path(JOBS_DIR, id)
.valid_id <- function(id) grepl("^[0-9a-f-]{36}$", id) && dir.exists(.job_dir(id))
.read_status <- function(id) {
  p <- file.path(.job_dir(id), "status.json")
  tryCatch(jsonlite::read_json(p), error = function(e) list(status = "unknown"))
}
.write_status <- function(id, st) {
  tmp <- tempfile(tmpdir = .job_dir(id))
  jsonlite::write_json(st, tmp, auto_unbox = TRUE, null = "null")
  file.rename(tmp, file.path(.job_dir(id), "status.json"))
}

# ---- the queue ---------------------------------------------------------------

running <- new.env()          # job id -> callr process

.queued_ids <- function() {
  ids <- list.dirs(JOBS_DIR, full.names = FALSE, recursive = FALSE)
  if (!length(ids)) return(character(0))
  st <- vapply(ids, function(id) .read_status(id)$status %||% "", character(1))
  q <- ids[st == "queued"]
  # submission order: `seq` is the submission time with sub-second precision
  seq <- vapply(q, function(id) as.numeric(.read_status(id)$seq %||% Inf), numeric(1))
  q[order(seq)]
}

# ---- use log -----------------------------------------------------------------
# One line per finished job in api_usage.csv, with the columns of metacheck's
# own app counts (date, event, reports, modules) plus: status (done/failed),
# source (website/code) and visitor. No file names, titles or contents.
# `visitor` stands for one visitor on one day: a code made from the visitor's
# internet address and browser name and a random secret that is replaced every
# day, so the same visitor gets the same code within a day only, and once the
# day's secret is gone a code cannot be traced back to an address.
.daily_secret <- function() {
  dir.create(USAGE_DIR, showWarnings = FALSE, recursive = TRUE, mode = "0700")
  path <- file.path(USAGE_DIR, ".daily-secret")
  today <- format(Sys.Date())
  old <- tryCatch(readLines(path, warn = FALSE), error = function(e) character(0))
  if (length(old) == 2 && identical(old[1], today)) return(old[2])
  secret <- paste(sample(c(letters, LETTERS, 0:9), 40, replace = TRUE), collapse = "")
  tmp <- tempfile(tmpdir = USAGE_DIR)
  writeLines(c(today, secret), tmp)
  Sys.chmod(tmp, "0600")
  file.rename(tmp, path)
  secret
}

.visitor_code <- function(req) {
  ip <- req$HTTP_X_REAL_IP %||% req$REMOTE_ADDR %||% ""
  agent <- req$HTTP_USER_AGENT %||% ""
  substr(digest::digest(paste(.daily_secret(), ip, agent, sep = "|"),
                        algo = "sha256", serialize = FALSE), 1, 16)
}

.usage_record <- function(id, status) {
  tryCatch({
    job <- jsonlite::read_json(file.path(.job_dir(id), "job.json"))
    row <- data.frame(
      date = format(Sys.Date()), event = job$kind,
      reports = as.integer(identical(status, "done") && job$kind != "convert"),
      modules = if (job$kind == "repocheck") 3L + isTRUE(job$run_code)
                else length(unique(c(unlist(job$modules),
                                     if (isTRUE(job$run_code)) c("repo_check", "code_check", "data_check", "reproducibility_check")))),
      status = status, source = job$source %||% "code", visitor = job$visitor %||% "")
    path <- file.path(USAGE_DIR, "api_usage.csv")
    utils::write.table(row, path, sep = ",", row.names = FALSE,
                       col.names = !file.exists(path), append = file.exists(path))
  }, error = function(e) message("use log: ", conditionMessage(e)))
}

.position <- function(id) {
  p <- match(id, .queued_ids())
  if (is.na(p)) NA_integer_ else p
}

.start_worker <- function(id) {
  st <- .read_status(id)
  st$status <- "running"; st$step <- "starting"; st$started <- .now()
  .write_status(id, st)
  job <- .read_job(id)
  keys <- if (exists(id, envir = job_keys, inherits = FALSE)) get(id, envir = job_keys) else list()
  if (length(keys)) {
    rm(list = id, envir = job_keys)
    # kept until the job ends, for a restart after the server ran out of
    # memory (.restart_job())
    assign(id, keys, envir = started_keys)
  }
  env <- callr::rcmd_safe_env()
  # the job's whole limit, so the worker stops building the report in time
  # (worker.R, .report_seconds())
  env <- c(env, METACHECK_JOB_TOTAL_MINUTES = as.character(.job_timeout(id)))
  if (isTRUE(job$run_code)) {
    # The job's own folder on the sandbox file system holds everything the
    # code can see and write (R's temporary folder, so metacheck's sandbox
    # folders, are made there), and its `docker` is the guard's command.
    tmp <- file.path(SANDBOX_ROOT, id, "tmp")
    dir.create(tmp, recursive = TRUE, mode = "0700")
    # METACHECK_JOB_LIMIT_MINUTES: the worker ends the code run in time for the
    # report (worker.R, .code_deadline()); 140 for a job with database
    env <- c(env, TMPDIR = tmp, METACHECK_JOB_ID = id,
             METACHECK_JOB_LIMIT_MINUTES = .job_timeout(id) - JOB_GRACE_MINUTES,
             if (!SANDBOX_PROCESS) c(PATH = paste(SANDBOX_BIN, Sys.getenv("PATH"), sep = ":")))
  } else if (isTRUE(job$rocrate) && SANDBOX_ON) {
    # rocrate without run_code: the downloads (up to 3 GB) go on the sandbox
    # file system too, whose folder for the job is deleted when the job ends,
    # also when it was stopped (.sandbox_cleanup())
    tmp <- file.path(SANDBOX_ROOT, id, "tmp")
    dir.create(tmp, recursive = TRUE, mode = "0700")
    env <- c(env, TMPDIR = tmp)
  }
  running[[id]] <- callr::r_bg(
    function(api_dir, job_dir, keys) {
      setwd(api_dir)
      source("worker.R")
      do_job(job_dir, keys = keys)
    },
    args = list(api_dir = API_DIR, job_dir = .job_dir(id), keys = keys),
    stdout = file.path(.job_dir(id), "worker.log"),
    stderr = "2>&1",
    env = env,
    supervise = TRUE
  )
}

# Stops a job's sandbox containers and deletes its sandbox folder (as root,
# through the guard, since the code's files belong to the sandbox's user).
.sandbox_cleanup <- function(id, wait = FALSE) {
  if (SANDBOX_PROCESS) {
    # no containers and no other user: this process deletes the folder itself
    unlink(file.path(SANDBOX_ROOT, id), recursive = TRUE)
  } else if (dir.exists(file.path(SANDBOX_ROOT, id))) {
    system2("sudo", c("-n", "/usr/local/sbin/metacheck-sandbox", "cleanup", id),
            stdout = FALSE, stderr = FALSE, wait = wait)
  }
}

# A job whose R process was stopped without a crash (in practice: the server
# ran out of memory and Linux stopped the process using the most) is started
# again once, after the model on this server is told to unload, which gives
# its memory back. Not when R crashed (that would happen again), not a second
# time, and not when the input is gone (a folder check deletes its .zip once
# unpacked). The job keeps its place at the front of the queue (its `seq`),
# the sender's own keys, and says so in its step (`restarted`, the website
# shows the step). Returns TRUE when the job was put back in the queue.
.restart_job <- function(id, st) {
  dir <- .job_dir(id)
  job <- .read_job(id)
  log <- tryCatch(readLines(file.path(dir, "worker.log"), warn = FALSE), error = function(e) character(0))
  crashed <- any(grepl("caught segfault|caught illegal operation|caught bus error", log))
  has_input <- isTRUE(job$input_kind %in% c("url", "psyarxiv", "link")) ||
    (nzchar(job$input_file %||% "") && file.exists(file.path(dir, job$input_file)))
  if (isTRUE(st$restarted) || crashed || !has_input) return(FALSE)
  .unload_model()
  # the first run's sandbox folder is deleted before the new run makes its own
  .sandbox_cleanup(id, wait = TRUE)
  unlink(file.path(dir, c("progress.txt", "worker.log")))
  if (exists(id, envir = started_keys, inherits = FALSE)) {
    assign(id, get(id, envir = started_keys), envir = job_keys)
    rm(list = id, envir = started_keys)
  }
  st$status <- "queued"
  st$step <- "started again: the server ran out of memory"
  st$restarted <- TRUE
  st$started <- NULL
  .write_status(id, st)
  TRUE
}

# Tells the model on this server (Ollama, OLLAMA_BASE_URL) to unload now; it
# loads again at its next question. Nothing happens without a local model.
.unload_model <- function() {
  url <- Sys.getenv("OLLAMA_BASE_URL"); model <- Sys.getenv("METACHECK_LLM_MODEL")
  if (!nzchar(url) || !nzchar(model)) return(invisible(FALSE))
  tryCatch({
    h <- curl::new_handle(timeout = 20, customrequest = "POST",
                          postfields = jsonlite::toJSON(list(model = model, keep_alive = 0), auto_unbox = TRUE))
    curl::handle_setheaders(h, "Content-Type" = "application/json")
    curl::curl_fetch_memory(paste0(sub("/+$", "", url), "/api/generate"), handle = h)
    invisible(TRUE)
  }, error = function(e) invisible(FALSE))
}

# The error for a worker that ended without writing done or failed: the R
# process itself stopped (a crash inside a package's compiled code, or the
# server ran out of memory), so worker.R could not say why. Says what the job
# was doing (its step, or metacheck's last progress message) and whether R
# crashed (worker.log has R's "caught segfault").
.stopped_message <- function(id, st) {
  crashed <- any(grepl("caught segfault|caught illegal operation|caught bus error",
                       .job_lines(id, "worker.log")))
  paste0(
    "The check stopped unexpectedly",
    if (crashed) ": the R process that runs it crashed. This is a fault in metacheck or a package it uses, not in your files."
    else ": the process that runs it ended (perhaps the server ran out of memory).",
    .last_step_text(id, st),
    " Please report it at https://github.com/scienceverse/metacheck/issues, with the files if you can share them.")
}

# The lines of a file in the job's folder, none when it is missing.
.job_lines <- function(id, f) {
  p <- file.path(.job_dir(id), f)
  if (!file.exists(p)) return(character(0))
  tryCatch(readLines(p, warn = FALSE, encoding = "UTF-8"), error = function(e) character(0))
}

# " Its last step was: <step>." for a job that was stopped: metacheck's last
# progress message, or else the job's step; "" before the job really started.
# Also in the message of a job stopped for running too long, which named no
# step, so it could not be told which step took so long; the job's folder,
# progress.txt with it, is deleted RESULT_KEEP_MINUTES later
# (psyarxiv_metacheck#9).
.last_step_text <- function(id, st) {
  progress <- .job_lines(id, "progress.txt")
  doing <- if (length(progress) && grepl("\t", progress[[1]])) sub("^[^\t]*\t", "", progress[[1]]) else ""
  if (!nzchar(doing)) doing <- st$step %||% ""
  if (nzchar(doing) && doing != "starting") paste0(" Its last step was: ", doing, ".") else ""
}

# A job with rocrate but without run_code downloads the paper's repositories
# as one that runs code does, so it gets the same limit.
.job_timeout <- function(id) {
  job <- .read_job(id)
  if (isTRUE(job$database)) DATABASE_TIMEOUT_MINUTES
  # reg_check: its comparisons may take 30 minutes (llm_first.R, REGCHECK_MINUTES)
  else if (isTRUE(job$run_code) || isTRUE(job$rocrate) ||
           "reg_check" %in% unlist(job$modules)) SANDBOX_TIMEOUT_MINUTES + JOB_GRACE_MINUTES
  else JOB_TIMEOUT_MINUTES
}

.read_job <- function(id) {
  tryCatch(jsonlite::read_json(file.path(.job_dir(id), "job.json")), error = function(e) list())
}

.scheduler <- function() {
  tryCatch({
    # collect finished workers; stop ones that ran too long
    for (id in ls(running)) {
      p <- running[[id]]
      if (!p$is_alive()) {
        rm(list = id, envir = running)
        st <- .read_status(id)
        if (!(st$status %in% c("done", "failed")) && .restart_job(id, st)) next
        if (!(st$status %in% c("done", "failed"))) {
          st$error <- .stopped_message(id, st)
          st$status <- "failed"; st$step <- "failed"; st$finished <- .now()
          .write_status(id, st)
        }
        if (exists(id, envir = started_keys, inherits = FALSE)) rm(list = id, envir = started_keys)
        .usage_record(id, st$status)
        .sandbox_cleanup(id)
        unlink(file.path(.job_dir(id), "worker.log"))
      } else {
        started <- as.POSIXct(.read_status(id)$started %||% .now(), format = "%Y-%m-%dT%H:%M:%S%z")
        limit <- .job_timeout(id)
        if (difftime(Sys.time(), started, units = "mins") > limit) {
          p$kill()
          .sandbox_cleanup(id)
          rm(list = id, envir = running)
          if (exists(id, envir = started_keys, inherits = FALSE)) rm(list = id, envir = started_keys)
          unlink(list.files(.job_dir(id), pattern = "^input\\.", full.names = TRUE))
          st <- .read_status(id)
          # the last step is read before st$step becomes "failed"
          st$error <- paste0(sprintf("The job took longer than %d minutes and was stopped.", limit),
                             .last_step_text(id, st))
          st$status <- "failed"; st$step <- "failed"; st$finished <- .now()
          .write_status(id, st)
          .usage_record(id, "failed")
        }
      }
    }
    # start queued jobs, oldest first; none while an update drains the
    # service (DRAIN_FILE)
    free <- MAX_WORKERS - length(ls(running))
    if (free > 0 && !file.exists(DRAIN_FILE)) for (id in head(.queued_ids(), free)) .start_worker(id)
    # delete finished jobs after RESULT_KEEP_MINUTES
    for (id in list.dirs(JOBS_DIR, full.names = FALSE, recursive = FALSE)) {
      st <- .read_status(id)
      if (st$status %in% c("done", "failed", "unknown")) {
        fin <- as.POSIXct(st$finished %||% st$created %||% "1970-01-01T00:00:00+0000",
                          format = "%Y-%m-%dT%H:%M:%S%z")
        if (is.na(fin) || difftime(Sys.time(), fin, units = "mins") > RESULT_KEEP_MINUTES) {
          unlink(.job_dir(id), recursive = TRUE)
        }
      }
    }
    # keys of a job whose folder is gone (it never started)
    for (id in ls(job_keys)) {
      if (!dir.exists(.job_dir(id))) rm(list = id, envir = job_keys)
    }
  }, error = function(e) message("scheduler: ", conditionMessage(e)))
  later::later(.scheduler, 1)
}

# Jobs left "queued" or "running" by an earlier run of this service: running
# ones cannot be resumed (their worker is gone), queued ones are picked up.
for (id in list.dirs(JOBS_DIR, full.names = FALSE, recursive = FALSE)) {
  st <- .read_status(id)
  if (identical(st$status, "running")) {
    st$status <- "failed"; st$step <- "failed"; st$finished <- .now()
    st$error <- "The service restarted while the job was running."
    .write_status(id, st)
    unlink(list.files(.job_dir(id), pattern = "^input\\.", full.names = TRUE))
    .sandbox_cleanup(id)
  }
}
later::later(.scheduler, 1)

# ---- submitting --------------------------------------------------------------

# Reads the multipart upload with webutils (plumber's own parser), as
# metacheck's API helpers also do since 0.3.3.16 (parse_upload(), metacheck
# #498: mime missed uploads from .NET and PowerShell). This interface keeps its
# own reader because it needs the bytes, not a temporary file, to tell a PDF,
# a Word file, XML, bibr JSON and a .zip apart and to apply each one's size
# limit, and because it reports a broken upload instead of treating it as no
# upload.
.parse_upload <- function(req) {
  body <- req$bodyRaw
  if (is.null(body) || length(body) == 0) {
    req$rook.input$rewind()
    body <- req$rook.input$read()
  }
  if (length(body) > MAX_ZIP_BYTES + 1024^2) stop("The file is larger than 500 MB.", call. = FALSE)
  ctype <- req$CONTENT_TYPE
  if (is.null(ctype) || !grepl("^multipart/form-data", ctype)) {
    stop("Send the file as multipart/form-data, in the form field 'file'.", call. = FALSE)
  }
  parts <- webutils::parse_http(body, ctype)
  fields <- lapply(parts[setdiff(names(parts), c("file", "downloaded"))], function(p) {
    if (is.raw(p$value)) rawToChar(p$value) else as.character(p$value)
  })
  # `downloaded` (optional): the files.zip an earlier check with keep_files
  # returned; the files in its downloaded/ folder are used instead of being
  # fetched from the repositories again (worker.R, .use_downloaded()). It
  # counts toward the request's limit of 500 MB.
  d <- parts[["downloaded"]]
  downloaded <- NULL
  if (!is.null(d) && length(d$value)) {
    d4 <- if (length(d$value) >= 4) d$value[1:4] else d$value
    if (!identical(d4, as.raw(c(0x50, 0x4b, 0x03, 0x04))) &&
        !identical(d4, as.raw(c(0x50, 0x4b, 0x05, 0x06)))) {
      stop("The field 'downloaded' must be a .zip file: the files.zip of an earlier check with keep_files.", call. = FALSE)
    }
    downloaded <- d$value
  }
  f <- parts[["file"]]
  if (is.null(f) || is.null(f$value) || length(f$value) == 0) {
    # no file: a repository check of a link to an online repository
    if (nzchar(trimws(fields$url %||% ""))) {
      return(list(raw = NULL, kind = "url", name = "", fields = fields, downloaded = downloaded))
    }
    # or a PsyArXiv preprint, whose PDF the worker fetches itself
    if (nzchar(trimws(fields$psyarxiv %||% ""))) {
      return(list(raw = NULL, kind = "psyarxiv", name = "", fields = fields, downloaded = downloaded))
    }
    # or a link to a paper's file (PDF, Word or XML), which the worker downloads
    if (nzchar(trimws(fields$paper_url %||% ""))) {
      return(list(raw = NULL, kind = "link", name = "", fields = fields, downloaded = downloaded))
    }
    stop("Send exactly one file in the form field 'file' (or, for a repository check, a link in the field 'url'; for a PsyArXiv preprint, its link or id in the field 'psyarxiv'; for a paper online, a link to its file in the field 'paper_url').",
         call. = FALSE)
  }
  raw <- f$value
  # by its bytes (paper_input.R); an uploaded web page is read as XML, as metacheck reads HTML too
  kind <- .paper_kind(raw)
  if (identical(kind, "html")) kind <- "xml"
  if (is.na(kind)) {
    stop("The file is not a PDF, Word (.docx or .doc), XML (such as JATS), bibr JSON or a .zip file.",
         call. = FALSE)
  }
  if (kind == "zip" && length(raw) > MAX_ZIP_BYTES) {
    stop("The .zip file is larger than 500 MB. Leave out large data or output files that do not need checking, and try again.", call. = FALSE)
  }
  if (kind != "zip" && length(raw) > MAX_UPLOAD_BYTES) stop("The file is larger than 50 MB.", call. = FALSE)
  # the uploaded file's name without folders and extension (the report's title)
  name <- tools::file_path_sans_ext(basename(gsub("\\\\", "/", f$filename %||% "")))
  name <- substr(gsub("[[:cntrl:]]", "", name), 1, 120)
  list(raw = raw, kind = kind, name = name, fields = fields, downloaded = downloaded)
}

# Free space (MB) where the jobs are kept; NA if df gives no answer.
.disk_free_mb <- function(path = JOBS_DIR) {
  out <- tryCatch(system2("df", c("-Pk", shQuote(path)), stdout = TRUE, stderr = FALSE),
                  error = function(e) character(0), warning = function(w) character(0))
  if (length(out) < 2) return(NA_real_)
  as.numeric(strsplit(trimws(out[length(out)]), "[[:space:]]+")[[1]][4]) / 1024
}

# A link to check: written as the repository check app expects it, and only
# to a host whose addresses are all on the public internet, so a link cannot
# make this server fetch from itself or from SURF's private network (the bibr
# server, Ollama; .private_ip() and .public_ips() in paper_input.R). metacheck
# only fetches from the repository platforms it knows, but some of those
# (Dataverse, DSpace) run on any institution's server. Bare DOIs ("10.xxxx/...")
# and "doi:10.xxxx/..." are mapped to https://doi.org/... before the public-host
# check so users can paste either a full URL or a DOI.
.check_repo_url <- function(url) {
  s <- trimws(url %||% "")
  if (grepl("^doi\\s*:\\s*10\\.\\d{4,9}/\\S+$", s, ignore.case = TRUE, perl = TRUE)) {
    s <- paste0("https://doi.org/", sub("^doi\\s*:\\s*", "", s, ignore.case = TRUE, perl = TRUE))
  } else if (grepl("^10\\.\\d{4,9}/\\S+$", s, perl = TRUE)) {
    s <- paste0("https://doi.org/", s)
  }
  bad <- paste("That does not look like a link to an online repository, such as",
               "https://github.com/user/repo, https://osf.io/abcde or 10.5281/zenodo.13136174.")
  out <- .check_public_url(s, bad)
  # Match metacheck's normalise_repo_url() synchronously: reject explicit ports
  # at submission rather than letting a job fail later in worker.R.
  if (!grepl("^https?://[A-Za-z0-9.-]+\\.[A-Za-z]{2,}(/|$)", out)) {
    stop(bad, call. = FALSE)
  }
  out
}

# A link to a paper's file (a PDF, Word or XML file), which the worker
# downloads (worker.R, .fetch_paper_link(), which checks each address again,
# redirects included).
.check_paper_url <- function(url) {
  .check_public_url(url, paste("That does not look like a link to a paper's file, such as",
                               "https://example.org/paper.pdf."))
}

# A link (http or https; https:// is added when it has neither) to a host
# whose addresses are all on the public internet; `bad` is the message for
# text that is not a link.
.check_public_url <- function(url, bad) {
  url <- trimws(url %||% "")
  if (nchar(url) > 500) stop("That link is too long.", call. = FALSE)
  if (!grepl("^https?://", url, ignore.case = TRUE)) url <- paste0("https://", url)
  if (!grepl("^https?://[A-Za-z0-9.-]+\\.[A-Za-z]{2,}(:[0-9]+)?(/|$)", url)) stop(bad, call. = FALSE)
  host <- tolower(sub("^https?://([^/:]+).*$", "\\1", url, ignore.case = TRUE))
  .public_ips(host)
  url
}

.parse_flag <- function(x) tolower(trimws(x %||% "false")) %in% c("true", "1", "yes")

# database=true (issue #63): where on pCloud the job is stored, as
# <database_site>/<database_id>. The site is a source folder such as openmind
# or collabra (letters, digits and _); the id the study's folder (letters,
# digits, ".", "_" and "-", at most 100, not only dots), by default
# rocrate_name. Only for a paper (report or check). NULL without database.
.parse_database <- function(fields, kind) {
  if (!.parse_flag(fields$database)) return(NULL)
  if (!kind %in% c("report", "check")) {
    stop("database=true stores the check of a paper (kind=report or kind=check).", call. = FALSE)
  }
  site <- trimws(fields$database_site %||% "")
  if (!grepl("^[A-Za-z0-9_]{1,50}$", site)) {
    stop("database=true needs database_site: the source folder, such as openmind (letters, digits and _ only).",
         call. = FALSE)
  }
  id <- trimws(fields$database_id %||% fields$rocrate_name %||% "")
  if (!grepl("^[A-Za-z0-9._-]{1,100}$", id) || grepl("^[.]+$", id)) {
    stop("database=true needs database_id (or rocrate_name): the study's folder (letters, digits, \".\", \"_\" and \"-\", at most 100).",
         call. = FALSE)
  }
  list(site = site, id = id)
}

# The report's layout (field `report_type`): "checklist" (every check sorted
# by its result: to fix, to improve, ..., with what was found and what to do)
# or the default ("" = the brief report for a repository check, the full
# report for a paper). An installed module always gives its own checklist.
.parse_report_type <- function(x) {
  x <- tolower(trimws(x %||% ""))
  if (!x %in% c("", "checklist")) stop("report_type must be \"checklist\" (or left out).", call. = FALSE)
  x
}

# A PsyArXiv preprint id from an id, a PsyArXiv, OSF or psyarxiv.com link, or
# a PsyArXiv DOI (10.31234/osf.io/<id>, optionally with _v<n>). Only the id
# goes on: the worker builds the PsyArXiv address itself, so the field cannot
# make this server fetch from anywhere else.
.psyarxiv_id <- function(x) {
  x <- trimws(x %||% "")
  if (nchar(x) > 300) stop("That PsyArXiv link is too long.", call. = FALSE)
  x <- sub("^https?://(dx\\.)?doi\\.org/", "", x)
  x <- sub("^(doi:)?10\\.31234/osf\\.io/", "", x, ignore.case = TRUE)
  x <- sub("^https?://[^/]+/(preprints?/(psyarxiv/)?)?", "", x)
  x <- sub("[/?#].*$", "", x)
  x <- tolower(sub("_v\\d+$", "", x))
  if (!grepl("^[a-z0-9]{5,12}$", x)) {
    stop("That does not look like a PsyArXiv link, DOI or id (such as https://next.psyarxiv.org/preprint/28j7s).",
         call. = FALSE)
  }
  x
}

# Whether a .zip upload to repocheck came from a local folder packed in the
# browser ("folder") or a .zip the user chose directly ("zip"). Installed
# modules such as tue_datamanager_check use this to keep a user-submitted .zip
# intact so zipped-package checks and outer junk (__MACOSX) are preserved.
.parse_input_source <- function(x) {
  x <- tolower(trimws(x %||% ""))
  if (!x %in% c("", "folder", "zip")) stop("input_source must be \"folder\" or \"zip\" (or left out).", call. = FALSE)
  if (nzchar(x)) x else NULL
}

# "true"/"false" as TRUE/FALSE; anything else (or nothing) as NA, "not known".
.parse_answer <- function(x) {
  x <- tolower(trimws(x %||% ""))
  if (x %in% c("true", "1", "yes")) TRUE else if (x %in% c("false", "0", "no")) FALSE else NA
}

# The installed module a repository check runs (field `modules`), or none (the
# usual repository check). One module at a time, and only one installed on
# this server (INSTALLED_MODULES): nobody can install a module through the API.
.parse_installed_module <- function(param) {
  if (is.null(param) || !nzchar(trimws(param))) return(character(0))
  mods <- trimws(strsplit(param, ",")[[1]])
  mods <- mods[nzchar(mods)]
  if (length(mods) != 1) stop("A repository check runs one installed module at a time.", call. = FALSE)
  if (!mods %in% INSTALLED_MODULES$name) {
    stop(sprintf("%s is not installed on this server. Installed modules: %s", mods,
                 if (nrow(INSTALLED_MODULES)) paste(INSTALLED_MODULES$name, collapse = ", ") else "none"),
         call. = FALSE)
  }
  mods
}

.parse_modules <- function(param) {
  mods <- if (!is.null(param) && nzchar(param)) trimws(strsplit(param, ",")[[1]]) else DEFAULT_MODULES
  bad <- setdiff(mods, c(ALLOWED_MODULES, UNLISTED_MODULES))
  if (length(bad)) {
    stop(sprintf("Unknown or not allowed modules: %s. Allowed: %s",
                 paste(bad, collapse = ", "), paste(ALLOWED_MODULES, collapse = ", ")),
         call. = FALSE)
  }
  mods
}

# llm_checks: the checks that may use the language model besides the power
# check (LLM_EXTRA_MODULES, llm_modules.R), as comma-separated names. Only for a
# paper (report or check). Since 28 December 2026 these checks use the model
# for every job (worker.R, .setup_llm()), so the field changes nothing; it is
# still accepted because the preprint sites send it.
.parse_llm_checks <- function(param, kind) {
  mods <- trimws(strsplit(param %||% "", ",")[[1]])
  mods <- unique(mods[nzchar(mods)])
  if (!length(mods)) return(character(0))
  if (!kind %in% c("report", "check")) {
    stop("llm_checks is for the check of a paper (kind=report or kind=check).", call. = FALSE)
  }
  bad <- setdiff(mods, LLM_EXTRA_MODULES)
  if (length(bad)) {
    stop(sprintf("Unknown or not allowed in llm_checks: %s. Allowed: %s",
                 paste(bad, collapse = ", "), paste(LLM_EXTRA_MODULES, collapse = ", ")),
         call. = FALSE)
  }
  mods
}

# The name of a paper fetched from a link (the report's title until the paper
# gives its own): the file name in the link without its extension, else the
# host. "https://example.org/files/my-paper.pdf?dl=1" gives "my-paper";
# "https://arxiv.org/pdf/1706.03762" gives "1706.03762" (only the extension
# of a file the server takes is removed).
.link_name <- function(url) {
  path <- sub("[?#].*$", "", sub("^https?://[^/]+", "", url, ignore.case = TRUE))
  name <- sub("\\.(pdf|docx?|xml|json|html?)$", "", basename(path), ignore.case = TRUE)
  decoded <- tryCatch(utils::URLdecode(name), error = function(e) name)
  name <- if (validUTF8(decoded)) decoded else if (validUTF8(name)) name else ""
  name <- substr(gsub("[[:cntrl:]]", "", name), 1, 120)
  if (nzchar(name)) name else tolower(sub("^https?://([^/:]+).*$", "\\1", url, ignore.case = TRUE))
}

# Creates a queued job from a request; returns the job id. `kind` may come
# from the endpoint (one-call endpoints) or the form field `kind` (/jobs).
.submit <- function(req, kind = NULL) {
  up <- .parse_upload(req)
  kind <- kind %||% up$fields$kind %||% (if (up$kind %in% c("zip", "url")) "repocheck" else "report")
  if (!kind %in% c("report", "check", "convert", "repocheck")) {
    stop("kind must be report, check, convert or repocheck.", call. = FALSE)
  }
  if (kind == "convert" && !up$kind %in% c("pdf", "doc", "docx", "xml", "link")) {
    stop("convert needs a PDF, Word or XML file.", call. = FALSE)
  }
  if (kind == "repocheck" && !up$kind %in% c("zip", "url")) {
    stop("repocheck needs a .zip file of a data and code folder, or a link to an online repository (field 'url').", call. = FALSE)
  }
  if (kind != "repocheck" && up$kind == "url") {
    stop("A link can only be checked as a repository (kind=repocheck, or POST /repocheck).", call. = FALSE)
  }
  url <- if (up$kind == "url") .check_repo_url(up$fields$url) else NULL
  if (kind != "repocheck" && up$kind == "zip") {
    stop("A .zip file is checked with kind=repocheck (or POST /repocheck).", call. = FALSE)
  }
  if (up$kind == "psyarxiv" && !kind %in% c("report", "check")) {
    stop("A PsyArXiv preprint is checked as a paper (kind=report or kind=check).", call. = FALSE)
  }
  if (up$kind == "link" && !kind %in% c("report", "check", "convert")) {
    stop("A link to a paper's file is checked as a paper (kind=report, check or convert); for a repository, send the link in the field 'url'.",
         call. = FALSE)
  }
  if (!is.null(up$downloaded) && !kind %in% c("report", "check")) {
    stop("Earlier downloaded files (field 'downloaded') are used only by a report or check of a paper.", call. = FALSE)
  }
  psyarxiv <- if (up$kind == "psyarxiv") .psyarxiv_id(up$fields$psyarxiv) else NULL
  paper_url <- if (up$kind == "link") .check_paper_url(up$fields$paper_url) else NULL
  # without bibr, a GROBID server (METACHECK_GROBID_URL) converts the PDF (a
  # .docx or XML file metacheck reads itself)
  if (up$kind %in% c("pdf", "doc", "psyarxiv", "link") && !nzchar(Sys.getenv("BIBR_API_URL")) &&
      !nzchar(Sys.getenv("METACHECK_GROBID_URL"))) {
    stop("This server has no PDF converter (bibr or GROBID): send bibr JSON instead of a PDF.", call. = FALSE)
  }
  report_type <- .parse_report_type(up$fields$report_type)
  input_source <- .parse_input_source(up$fields$input_source)
  database <- .parse_database(up$fields, kind)
  llm_checks <- .parse_llm_checks(up$fields$llm_checks, kind)
  modules <- if (kind == "convert") character(0)
             else if (kind == "repocheck") .parse_installed_module(up$fields$modules)
             else .parse_modules(up$fields$modules)
  busy <- function(msg) {
    e <- simpleError(msg); class(e) <- c("queue_full", class(e)); stop(e)
  }
  if (length(.queued_ids()) >= MAX_WAITING) busy("The queue is full; try again in a few minutes.")
  free <- .disk_free_mb()
  if (!is.na(free) && free < MIN_FREE_DISK_MB) busy("The server is short of disk space; try again later.")
  id <- uuid::UUIDgenerate()
  dir.create(.job_dir(id), mode = "0700")
  input <- paste0("input.", up$kind)
  if (!is.null(url)) writeLines(url, file.path(.job_dir(id), input))
  else if (!is.null(psyarxiv)) writeLines(psyarxiv, file.path(.job_dir(id), input))
  else if (!is.null(paper_url)) writeLines(paper_url, file.path(.job_dir(id), input))
  else writeBin(up$raw, file.path(.job_dir(id), input))
  if (!is.null(up$downloaded)) writeBin(up$downloaded, file.path(.job_dir(id), "input.downloaded.zip"))
  jsonlite::write_json(list(kind = kind, modules = modules, input_kind = up$kind, input_file = input,
                            input_source = input_source,
                            name = if (!is.null(url)) url else if (!is.null(psyarxiv)) psyarxiv
                                   else if (!is.null(paper_url)) .link_name(paper_url) else up$name,
                            url = url,
                            psyarxiv = psyarxiv,
                            paper_url = paper_url,
                            report_type = report_type,
                            # the checks that may use the language model besides power
                            llm_checks = I(llm_checks),
                            crossref = .parse_flag(up$fields$crossref),
                            # run the code in the sandbox: for a repository check by
                            # default, for a paper (its repository, through the links in
                            # the paper) only when asked; only where the sandbox is on.
                            # An installed module (such as tue_datamanager_check) runs
                            # the code only when asked, and runs reproducibility_check itself
                            # (A paper always has modules, so the `!length(modules)`
                            # that applies to a plain repository check must not
                            # apply to it: it made run_code always false for papers.)
                            run_code = SANDBOX_ON && kind != "convert" &&
                              (if (kind == "repocheck" && length(modules)) .parse_flag(up$fields$run_code)
                               else if (kind == "repocheck") is.null(up$fields$run_code) || .parse_flag(up$fields$run_code)
                               else .parse_flag(up$fields$run_code)),
                            # for an installed module: whether people took part, if
                            # the sender knows (true/false); null lets it decide
                            human_participants = .parse_answer(up$fields$human_participants),
                            source = if (identical(up$fields$source, "website")) "website" else "code",
                            visitor = .visitor_code(req),
                            report = .parse_flag(up$fields$report),
                            paper = .parse_flag(up$fields$paper),
                            # with run_code or rocrate: keep what the modules downloaded and
                            # the folders the code ran in, as files.zip (worker.R,
                            # .zip_job_files()), served by GET /jobs/<id>/files
                            keep_files = .parse_flag(up$fields$keep_files) || !is.null(database),
                            # describe the files of the paper's repositories in an
                            # RO-Crate, as rocrate.zip (worker.R, .write_rocrate()),
                            # served by GET /jobs/<id>/rocrate; without run_code the
                            # repository checks run without the code run
                            rocrate = (kind %in% c("report", "check") && .parse_flag(up$fields$rocrate)) ||
                              !is.null(database),
                            # the crate's name (letters, digits, ".", "_" and "-", at most
                            # 100); without it, the name of the uploaded file
                            rocrate_name = if (grepl("^[A-Za-z0-9._-]{1,100}$", up$fields$rocrate_name %||% ""))
                              up$fields$rocrate_name,
                            # files.zip of an earlier check, saved as input.downloaded.zip (removed
                            # with the other input files when the job ends or fails)
                            downloaded = !is.null(up$downloaded),
                            # store the crate, the files and the result in the
                            # Scienceverse Database on pCloud (worker.R,
                            # .store_in_database()); implies rocrate and keep_files
                            database = !is.null(database),
                            database_site = database$site,
                            database_id = database$id),
                       file.path(.job_dir(id), "job.json"), auto_unbox = TRUE)
  keys <- .parse_keys(up$fields)
  if (length(keys)) assign(id, keys, envir = job_keys)
  .write_status(id, list(status = "queued", step = "waiting in the queue", created = .now(),
                        seq = as.numeric(Sys.time())))
  id
}

.status_body <- function(id, req) {
  st <- .read_status(id)
  # A folder check reports its steps through metacheck's progress code
  # (shiny_progress.R): "<fraction done>\t<what it is doing>".
  pf <- file.path(.job_dir(id), "progress.txt")
  progress <- NULL
  if (identical(st$status, "running") && file.exists(pf)) {
    line <- tryCatch(readLines(pf, n = 1, warn = FALSE, encoding = "UTF-8"), error = function(e) "")
    if (length(line) && grepl("\t", line)) {
      progress <- round(as.numeric(sub("\t.*", "", line)), 2)
      detail <- sub("^[^\t]*\t", "", line)
      if (nzchar(detail)) st$step <- detail
    }
  }
  # a job started again after the server ran out of memory (.restart_job())
  # says so during its second run too
  if (isTRUE(st$restarted) && identical(st$status, "running")) {
    st$step <- paste0("started again after the server ran out of memory; ", st$step %||% "working")
  }
  # Full links as the client sees them (nginx passes the scheme and the /api
  # prefix); without nginx, links relative to this service.
  host <- req$HTTP_HOST %||% ""
  base <- if (nzchar(host)) {
    paste0(req$HTTP_X_FORWARDED_PROTO %||% "http", "://", host, req$HTTP_X_FORWARDED_PREFIX %||% "")
  } else ""
  # empty fields are left out (unboxedJSON would show them as {})
  Filter(Negate(is.null), list(
    id = id,
    status = st$status,
    step = st$step,
    # started again after the server ran out of memory (.restart_job())
    restarted = if (isTRUE(st$restarted)) TRUE else NULL,
    position = if (identical(st$status, "queued")) .position(id) else NULL,
    progress = progress,
    run_code = if (isTRUE(.read_job(id)$run_code)) TRUE else NULL,
    # what converted the PDF: "bibr", or "grobid" when bibr failed, or
    # "word+grobid" for a Word file made into a PDF by LibreOffice (worker.R)
    converter = st$converter,
    created = st$created, started = st$started, finished = st$finished,
    error = st$error,
    # a job with keep_files: "kept" (with its size), "none", "too large" or "failed"
    files = st$files,
    status_url = paste0(base, "/jobs/", id),
    result_url = paste0(base, "/jobs/", id, "/result"),
    files_url = if (identical(st$files$status, "kept")) paste0(base, "/jobs/", id, "/files"),
    # a job with rocrate: "kept" (with its size and the numbers of files and
    # scales described), "none" or "failed"
    rocrate = st$rocrate,
    rocrate_url = if (identical(st$rocrate$status, "kept")) paste0(base, "/jobs/", id, "/rocrate"),
    # a job with database: "stored" (with the files stored), "failed" or
    # "skipped", and the folder on pCloud (worker.R, .store_in_database())
    database = st$database
  ))
}

.result_response <- function(id, res) {
  st <- .read_status(id)
  if (identical(st$status, "failed")) {
    res$status <- 422
    res$setHeader("Content-Type", "application/json")
    res$body <- jsonlite::toJSON(list(error = st$error), auto_unbox = TRUE)
    return(res)
  }
  if (!identical(st$status, "done")) {
    res$status <- 409
    res$setHeader("Content-Type", "application/json")
    res$body <- jsonlite::toJSON(list(error = "The job is not finished yet.", status = st$status), auto_unbox = TRUE)
    return(res)
  }
  f <- list.files(.job_dir(id), pattern = "^result\\.", full.names = TRUE)[1]
  res$status <- 200
  res$setHeader("Content-Type", st$result_type %||% "application/octet-stream")
  res$body <- readBin(f, "raw", file.size(f))
  res
}

.error_response <- function(res, e) {
  res$status <- if (inherits(e, "queue_full")) 503 else 400
  res$setHeader("Content-Type", "application/json")
  res$body <- jsonlite::toJSON(list(error = conditionMessage(e)), auto_unbox = TRUE)
  res
}

# Waits (without blocking this process) until the job is finished, then
# answers with its result: used by the one-call endpoints.
.wait_for_result <- function(id, res) {
  promise(function(resolve, reject) {
    check <- function() {
      st <- .read_status(id)$status
      if (st %in% c("done", "failed")) resolve(TRUE) else later::later(check, 1)
    }
    check()
  }) %...>% (function(x) .result_response(id, res))
}

.one_call <- function(req, res, kind) {
  id <- tryCatch(.submit(req, kind), error = function(e) e)
  if (inherits(id, "error")) return(.error_response(res, id))
  .wait_for_result(id, res)
}

# ---- endpoints -----------------------------------------------------------------

#* @apiTitle metacheck on SURF Research Cloud
#* @apiDescription Send a scientific paper (PDF, Word .docx or .doc, XML such as JATS, or bibr JSON) and get metacheck's report or results back, or a .zip of a data and code folder and get a report on it. Word .docx and XML files are read by metacheck itself. PDFs are converted with bibr on SURF Research Cloud, or with a GROBID server (TU/e's by default) when bibr fails; a .doc file is first made into a PDF. Uploads are deleted once processed, results one hour after they are finished.

source(file.path(API_DIR, "bibr_client.R"))
source(file.path(API_DIR, "paper_input.R"))
source(file.path(API_DIR, "notify.R"))
source(file.path(API_DIR, "llm_modules.R"))   # LLM_EXTRA_MODULES
source(file.path(API_DIR, "psyarxiv_reports.R"))
# bibr's readiness, asked at most every 10 seconds (bibr can be slow to answer
# while it converts).
.bibr_cache <- new.env()
.bibr_ready_cached <- function() {
  if (is.null(.bibr_cache$t) || difftime(Sys.time(), .bibr_cache$t, units = "secs") > 10) {
    .bibr_cache$ok <- bibr_ready()
    .bibr_cache$t <- Sys.time()
  }
  .bibr_cache$ok
}

#* Health check
#* @get /health
#* @serializer unboxedJSON
function() {
  list(status = "ok", bibr = .bibr_ready_cached(),
       metacheck_version = as.character(utils::packageVersion("metacheck")),
       jobs_running = length(ls(running)), jobs_waiting = length(.queued_ids()),
       # TRUE while an update waits for the running jobs to end; queued jobs
       # start after it
       draining = file.exists(DRAIN_FILE),
       run_code = SANDBOX_ON,
       # where a PDF goes when bibr cannot convert it: "local" (GROBID on this
       # server), "remote" (another GROBID server) or "none"; the website
       # adjusts its privacy text to it
       grobid = .grobid_kind(),
       sandbox = if (!SANDBOX_ON) "none" else if (SANDBOX_PROCESS) "process" else "docker",
       local = METACHECK_LOCAL,
       # the model the power check uses (worker.R, .setup_llm()): "ollama"
       # (set up; it may not run), "mistral" (the user's own key, on their own
       # computer) or "none"; the website adjusts its privacy text to it
       llm = .llm_kind(),
       # where a PDF goes when an external GROBID fails, in the metacheck
       # Docker installation: "surf" (metacheck's server on SURF Research
       # Cloud) or "none"
       convert_backup = if (identical(Sys.getenv("METACHECK_CONVERT_BACKUP"), "surf") &&
                            .grobid_kind() == "remote") "surf" else "none",
       # the server's keys that were refused or reached their limit, with the
       # message for the visitor; the website then offers fields for the
       # visitor's own key (key_<service>)
       key_problems = .key_problems(),
       workers = MAX_WORKERS)
}

# "local" also for the GROBID container next to this one in the metacheck
# Docker installation (GROBID_LOCAL_URL, for example http://grobid:8070).
.grobid_kind <- function() {
  g <- Sys.getenv("METACHECK_GROBID_URL")
  if (!nzchar(g)) "none"
  else if (grepl("^https?://(127\\.0\\.0\\.1|localhost)(:|/|$)", g) ||
           identical(g, Sys.getenv("GROBID_LOCAL_URL"))) "local"
  else "remote"
}

.llm_kind <- function() {
  if (nzchar(Sys.getenv("OLLAMA_BASE_URL")) && nzchar(Sys.getenv("METACHECK_LLM_MODEL"))) "ollama"
  else if (METACHECK_LOCAL && nzchar(Sys.getenv("MISTRAL_API_KEY"))) "mistral"
  else "none"
}

# Each allowed module's title and description, from metacheck's module list
# (the titles the paper report app shows).
MODULE_INFO <- tryCatch({
  ml <- as.data.frame(metacheck::module_list())
  ml <- ml[match(ALLOWED_MODULES, ml$name), c("name", "title", "description")]
  ml$description <- trimws(gsub("[[:space:]]+", " ", ml$description))
  ml$default <- ml$name %in% DEFAULT_MODULES
  rownames(ml) <- NULL
  ml
}, error = function(e) NULL)

# Modules installed from GitHub on this server (the playbook's
# metacheck_modules, with metacheck::module_install()), such as
# tue_datamanager_check: a repository check of an uploaded .zip runs one of
# them when asked (field `modules`) and returns its own report. Only the
# administrator installs them; read once, when the API starts.
INSTALLED_MODULES <- tryCatch({
  ml <- as.data.frame(metacheck::module_list())
  ml <- ml[!is.na(ml$source), c("name", "title", "description", "source")]
  ml$description <- trimws(gsub("[[:space:]]+", " ", ml$description))
  rownames(ml) <- NULL
  ml
}, error = function(e) data.frame(name = character(0), title = character(0),
                                  description = character(0), source = character(0)))

#* The modules that may be requested, the default set, and each one's title and description; `installed`: the modules installed on this server that a repository check (.zip) can run instead
#* @get /modules
#* @serializer json
function() {
  list(allowed = ALLOWED_MODULES, default = DEFAULT_MODULES, info = MODULE_INFO,
       installed = INSTALLED_MODULES)
}

#* Submit a job; answers at once with the job's id and where to follow it
#* @post /jobs
#* @parser multi
#* @parser octet
#* @param file:file The PDF, Word (.docx or .doc), XML (such as JATS) or bibr JSON (at most 50 MB), or for repocheck a .zip (at most 500 MB)
#* @param url for repocheck, instead of a file: a link to an online repository (GitHub, OSF, Zenodo, ...)
#* @param psyarxiv for report or check, instead of a file: a PsyArXiv preprint's link, DOI or id (the server fetches its PDF from PsyArXiv)
#* @param paper_url for report, check or convert, instead of a file: a link to the paper's file online (PDF, Word or XML, at most 50 MB), which the server downloads
#* @param kind "report" (default), "check", "convert" or "repocheck"
#* @param modules Comma-separated module names (optional; see GET /modules); for repocheck, one installed module to run on the .zip or link instead (see `installed` in GET /modules)
#* @param llm_checks report and check: no longer needed. The checks stat_p_nonsig and ethics_check use the server's language model for every paper (they were validated with gpt-oss:120b); the field is still accepted (stat_p_nonsig, ethics_check).
#* @param human_participants repocheck with an installed module: "true" or "false" when you know whether people took part or personal data was used (optional)
#* @param report "true" to include the HTML report in a check result (optional)
#* @param paper "true" to include the paper as converted (bibr JSON: its full text, sections, references, tables, ...) in a check result, as `paper` (optional, default false)
#* @param report_type "checklist" for the checklist report (every check sorted by its result: to fix, to improve, ...) instead of the full (paper) or brief (repository) report
#* @param crossref "true" to let bibr complete the references through Crossref, which sends the paper's reference list to Crossref (optional, default false)
#* @param keep_files report and check with run_code or rocrate: "true" to keep the files the checks downloaded from the paper's repositories and the folders the code ran in (with the files it made), as a .zip at GET /jobs/<id>/files (at most 1 GB; kept one hour, like the result)
#* @param rocrate report and check: "true" to describe the files of the paper's repositories in an RO-Crate (with the variables of the data files and the scales in them), as a .zip at GET /jobs/<id>/rocrate (default false). Without run_code, the paper's repositories are downloaded and checked, but their code is not run
#* @param rocrate_name with rocrate: the name the RO-Crate gives the set of files, such as the preprint's id (letters, digits, ".", "_" and "-"; default: the name of the uploaded file)
#* @param database report and check: "true" to store the RO-Crate, the downloaded files, their code and the result in the Scienceverse Database's folder on pCloud (default false; for the database's own corpus runs). Implies rocrate and keep_files; the job may take up to 150 minutes
#* @param database_site with database: the source folder, such as openmind (letters, digits and _)
#* @param database_id with database: the study's folder (letters, digits, ".", "_" and "-"; default: rocrate_name)
#* @param downloaded:file report and check: the files.zip of an earlier check with keep_files (optional); the files in its downloaded/ folder are used instead of fetching them from the repositories again, and files not in it are fetched as usual. The whole request is at most 500 MB
#* @param run_code repocheck: "false" to skip running the repository's R and Python code in the sandbox (default true where the server offers it; see GET /health); with an installed module, "true" to have the module run the code in the sandbox (default false). report and check: "true" to also fetch the repository the paper links to, run its code in the sandbox and compare the results with the paper (default false)
#* @param key_github your own GitHub key (optional), used for this job only instead of the server's key; see key_problems in GET /health
#* @param key_osf your own OSF key (optional), used for this job only instead of the server's key; see key_problems in GET /health
#* @param key_dryad your own Dryad key (optional), used for this job only instead of the server's key; see key_problems in GET /health
#* @param key_researchbox your own ResearchBox key (optional), used for this job only instead of the server's key; see key_problems in GET /health
#* @param key_gitlab your own GitLab key (optional), used for this job only instead of the server's key; see key_problems in GET /health
#* @param key_openalex your own OpenAlex key (optional), used for this job only instead of the server's key; see key_problems in GET /health
#* @serializer unboxedJSON
function(req, res) {
  id <- tryCatch(.submit(req), error = function(e) e)
  if (inherits(id, "error")) return(.error_response(res, id))
  res$status <- 202
  .status_body(id, req)
}

#* The status of a job
#* @get /jobs/<id>
#* @serializer unboxedJSON
function(id, req, res) {
  if (!.valid_id(id)) { res$status <- 404; return(list(error = "No such job (results are kept for one hour).")) }
  .status_body(id, req)
}

#* The result of a finished job (HTML report or JSON)
#* @get /jobs/<id>/result
function(id, res) {
  if (!.valid_id(id)) {
    res$status <- 404
    res$setHeader("Content-Type", "application/json")
    res$body <- jsonlite::toJSON(list(error = "No such job (results are kept for one hour)."), auto_unbox = TRUE)
    return(res)
  }
  .result_response(id, res)
}

#* The files a finished job with keep_files kept (a .zip): what its modules downloaded from the paper's repositories and needs to run its checks again (downloaded/), and the files its code made or changed in the folders it ran in (run/)
#* @get /jobs/<id>/files
function(id, res) {
  res$setHeader("Content-Type", "application/json")
  f <- if (.valid_id(id)) file.path(.job_dir(id), "files.zip") else ""
  if (!.valid_id(id) || !identical(.read_status(id)$status, "done") || !file.exists(f)) {
    res$status <- 404
    res$body <- jsonlite::toJSON(list(error = "This job has no kept files (or it is not finished, or older than one hour)."),
                                 auto_unbox = TRUE)
    return(res)
  }
  res$status <- 200
  res$setHeader("Content-Type", "application/zip")
  res$body <- readBin(f, "raw", file.size(f))
  res
}

#* The RO-Crate a finished job with rocrate wrote (a .zip): ro-crate-metadata.json, which describes the files of the paper's repositories, each scale in the OpenScales format (openscales/), and parts.rds, from which metacheck writes the crate again
#* @get /jobs/<id>/rocrate
function(id, res) {
  res$setHeader("Content-Type", "application/json")
  f <- if (.valid_id(id)) file.path(.job_dir(id), "rocrate.zip") else ""
  if (!.valid_id(id) || !identical(.read_status(id)$status, "done") || !file.exists(f)) {
    res$status <- 404
    res$body <- jsonlite::toJSON(list(error = "This job has no RO-Crate (or it is not finished, or older than one hour)."),
                                 auto_unbox = TRUE)
    return(res)
  }
  res$status <- 200
  res$setHeader("Content-Type", "application/zip")
  res$body <- readBin(f, "raw", file.size(f))
  res
}

#* Make a metacheck report (HTML) from a PDF, Word or XML file, or bibr JSON, in one call
#* @post /report
#* @parser multi
#* @parser octet
#* @param file:file The PDF, Word (.docx or .doc) or XML file, or bibr JSON
#* @param psyarxiv for report or check, instead of a file: a PsyArXiv preprint's link, DOI or id (the server fetches its PDF from PsyArXiv)
#* @param paper_url for report, check or convert, instead of a file: a link to the paper's file online (PDF, Word or XML, at most 50 MB), which the server downloads
#* @param report_type "checklist" for the checklist report (every check sorted by its result: to fix, to improve, ...); default the full report
#* @param modules Comma-separated module names (optional; see GET /modules)
#* @param crossref "true" to let bibr complete the references through Crossref (sends the reference list to Crossref; default false)
#* @param run_code "true" to also fetch the repository the paper links to, run its code in the sandbox and compare the results with the paper (default false)
function(req, res) .one_call(req, res, "report")

#* Run metacheck modules on a PDF, Word or XML file, or bibr JSON, and return the results as JSON, in one call
#* @post /check
#* @parser multi
#* @parser octet
#* @param file:file The PDF, Word (.docx or .doc) or XML file, or bibr JSON
#* @param psyarxiv for report or check, instead of a file: a PsyArXiv preprint's link, DOI or id (the server fetches its PDF from PsyArXiv)
#* @param paper_url for report, check or convert, instead of a file: a link to the paper's file online (PDF, Word or XML, at most 50 MB), which the server downloads
#* @param report_type "checklist" for the checklist report (every check sorted by its result: to fix, to improve, ...); default the full report
#* @param modules Comma-separated module names (optional; see GET /modules)
#* @param crossref "true" to let bibr complete the references through Crossref (sends the reference list to Crossref; default false)
#* @param run_code "true" to also fetch the repository the paper links to, run its code in the sandbox and compare the results with the paper (default false)
#* @param report "true" to include the HTML report as report_html (optional, default false)
#* @param paper "true" to include the paper as converted (bibr JSON: its full text, sections, references, tables, ...) as `paper` (optional, default false)
function(req, res) .one_call(req, res, "check")

#* Convert a PDF, Word or XML file to bibr JSON, in one call
#* @post /convert
#* @parser multi
#* @parser octet
#* @param file:file The PDF, Word (.docx or .doc) or XML file
#* @param paper_url instead of a file: a link to the paper's file online (PDF, Word or XML, at most 50 MB), which the server downloads
#* @param crossref "true" to let bibr complete the references through Crossref (sends the reference list to Crossref; default false)
function(req, res) .one_call(req, res, "convert")

#* Check a data and code folder (.zip, at most 500 MB) with repo_check, code_check and data_check, and run its R and Python code in a sandbox (reproducibility_check), in one call; returns the HTML report
#* @post /repocheck
#* @parser multi
#* @parser octet
#* @param file:file The .zip of the folder (or, instead, `url`)
#* @param url A link or DOI (`10.xxxx/...`) to an online repository (GitHub, OSF, Zenodo, 4TU, Dataverse, ...), instead of a .zip; the server fetches its public files
#* @param input_source For a .zip upload to `tue_datamanager_check`: `"zip"` when the user submitted a .zip directly (passed intact so zipped-package and outer-junk checks fire), or `"folder"` when a local folder was packed in the browser (unpacked before checking; default when omitted)
#* @param report_type "checklist" for the checklist report instead of the brief report (an installed module always gives its own checklist)
#* @param run_code "false" to skip running the R and Python code in the sandbox (default true where the server offers it; see GET /health). With an installed module: "true" to have it run the code in the sandbox (default false)
#* @param modules An installed module to run on the .zip or link instead, such as tue_datamanager_check (optional; see `installed` in GET /modules); returns that module's report
#* @param human_participants For an installed module: "true" or "false" when you know whether people took part or personal data was used (optional; the module decides otherwise)
function(req, res) .one_call(req, res, "repocheck")

# ---- PsyArXiv reports (prototype; see psyarxiv_reports.R) ---------------------

#* PsyArXiv reports: the preprints with a report, newest first
#* @get /psyarxiv-reports
#* @serializer unboxedJSON
function(res) {
  if (!.pr_on()) { res$status <- 404; return(list(error = "PsyArXiv reports are not switched on on this server.")) }
  list(reports = lapply(.pr_list(), function(m) m[c("id", "version", "title", "authors", "posted", "generated", "metacheck_version")]))
}

#* PsyArXiv reports: one preprint's report details; with `key`, also whether that delete key is valid
#* @get /psyarxiv-reports/<id>
#* @param key a delete key (optional)
#* @serializer unboxedJSON
function(id, key = "", res) {
  meta <- .pr_meta(id)
  if (is.null(meta)) {
    res$status <- 404
    deleted <- .pr_valid_id(id) && file.exists(file.path(PR_DIR, "deleted", paste0(id, ".json")))
    return(list(error = if (deleted) "This report was deleted." else "There is no report for this preprint (yet).",
                deleted = deleted))
  }
  c(meta, list(report_url = paste0("/psyarxiv-reports-files/", id, ".html"),
               key_valid = if (nzchar(key)) .pr_key_ok(id, key) else NULL))
}

#* PsyArXiv reports: tell us the report contains mistakes (JSON or form: message, email)
#* @post /psyarxiv-reports/<id>/feedback
#* @parser json
#* @parser form
#* @param message what is wrong (optional)
#* @param email the sender's email address, if we may reply (optional)
#* @serializer unboxedJSON
function(id, message = "", email = "", req, res) {
  mailed <- tryCatch(.pr_feedback(id, message, email, req), error = function(e) e)
  if (inherits(mailed, "error")) return(.error_response(res, mailed))
  res$status <- 202
  list(saved = TRUE, mailed = mailed)
}

#* PsyArXiv reports: delete a report, with the key from the mail's delete link
#* @post /psyarxiv-reports/<id>/delete
#* @parser json
#* @parser form
#* @param key the delete key
#* @serializer unboxedJSON
function(id, key = "", res) {
  meta <- tryCatch(.pr_delete(id, key), error = function(e) e)
  if (inherits(meta, "error")) { res$status <- 403; return(list(error = conditionMessage(meta))) }
  list(deleted = TRUE, id = id, title = meta$title)
}
