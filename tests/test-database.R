# Tests for jobs with database=true (issue #63): the fields (api.R,
# .parse_database()), the time limits (.job_timeout(), worker.R
# .check_minutes()) and the storing on pCloud (worker.R, .store_in_database()),
# with pCloud's API replaced by a stand-in that records each call.
# Run with: Rscript tests/test-database.R
# Needs python3 and scienceverse-database's scripts/extract_code.py (with its
# --zip mode); give its path in METACHECK_EXTRACT_CODE, or the part that
# writes code.jsonl.gz is skipped.

stopifnot(file.exists("api/api.R"), file.exists("api/worker.R"))
`%||%` <- function(a, b) if (is.null(a)) b else a

take <- function(file, names, env) {
  for (e in parse(file, keep.source = FALSE)) {
    if (is.call(e) && identical(e[[1]], as.name("<-")) && is.name(e[[2]]) &&
        as.character(e[[2]]) %in% names) eval(e, envir = env)
  }
  env
}
expect_err <- function(expr, pattern) {
  msg <- tryCatch({ force(expr); "" }, error = function(e) conditionMessage(e))
  if (!grepl(pattern, msg)) stop("expected an error matching '", pattern, "', got: '", msg, "'")
}

api <- take("api/api.R", c(".parse_flag", ".parse_database", ".job_timeout", "JOB_TIMEOUT_MINUTES",
                            "DATABASE_TIMEOUT_MINUTES", "SANDBOX_TIMEOUT_MINUTES", "JOB_GRACE_MINUTES"),
            new.env(parent = globalenv()))

# 1. the fields
stopifnot(is.null(api$.parse_database(list(), "check")))
stopifnot(is.null(api$.parse_database(list(database = "false", database_site = "x"), "repocheck")))
stopifnot(identical(api$.parse_database(list(database = "true", database_site = "openmind", database_id = "om_12"), "check"),
                    list(site = "openmind", id = "om_12")))
# database_id defaults to rocrate_name
stopifnot(identical(api$.parse_database(list(database = "1", database_site = "collabra", rocrate_name = "c.5"), "report"),
                    list(site = "collabra", id = "c.5")))
expect_err(api$.parse_database(list(database = "true", database_site = "openmind", database_id = "a"), "repocheck"),
           "kind=report or kind=check")
expect_err(api$.parse_database(list(database = "true", database_id = "a"), "check"), "database_site")
expect_err(api$.parse_database(list(database = "true", database_site = "../x", database_id = "a"), "check"), "database_site")
expect_err(api$.parse_database(list(database = "true", database_site = "open-mind", database_id = "a"), "check"), "database_site")
expect_err(api$.parse_database(list(database = "true", database_site = "openmind"), "check"), "database_id")
expect_err(api$.parse_database(list(database = "true", database_site = "openmind", database_id = ".."), "check"), "database_id")
expect_err(api$.parse_database(list(database = "true", database_site = "openmind", database_id = "a/b"), "check"), "database_id")
cat("fields: ok\n")

# 2. the time limits
for (case in list(list(job = list(), want = 30), list(job = list(run_code = TRUE), want = 70),
                  list(job = list(rocrate = TRUE), want = 70),
                  list(job = list(database = TRUE, rocrate = TRUE, keep_files = TRUE), want = 150),
                  list(job = list(database = TRUE, run_code = TRUE, rocrate = TRUE), want = 150))) {
  api$.read_job <- local({ j <- case$job; function(id) j })
  stopifnot(identical(api$.job_timeout("x"), case$want))
}
worker <- take("api/worker.R", c("CHECK_TIME_SHARE", "CHECK_TIME_MAX_MINUTES", ".check_minutes", ".result_json",
                                  "PCLOUD_ROOT", "PCLOUD_UPLOAD_SECONDS", "EXTRACT_CODE_SECONDS", ".pcloud_on",
                                  ".pcloud_call", ".pcloud_folder", ".store_in_database"),
               new.env(parent = globalenv()))
withr::with_envvar(c(METACHECK_JOB_TOTAL_MINUTES = "150"), {
  stopifnot(identical(worker$.check_minutes(), 15))
  stopifnot(identical(worker$.check_minutes(database = TRUE), 30))
})
cat("time limits: ok\n")

# 3. storing: a job folder as a job with database leaves it
job_dir <- file.path(tempfile("job"))
dir.create(job_dir)
stage <- file.path(tempfile("crate"))
dir.create(file.path(stage, "openscales", "S1"), recursive = TRUE)
writeLines('{"@graph": []}', file.path(stage, "ro-crate-metadata.json"))
saveRDS(list(a = 1), file.path(stage, "parts.rds"))
writeLines("scale", file.path(stage, "openscales", "S1", "S1.osd"))
withr::with_dir(stage, utils::zip(file.path(job_dir, "rocrate.zip"), c("ro-crate-metadata.json", "parts.rds", "openscales"),
                                  flags = "-r -q"))
files <- file.path(tempfile("files"))
dir.create(file.path(files, "downloaded", "osf.io_abc"), recursive = TRUE)
dir.create(file.path(files, "run", "1"), recursive = TRUE)
writeLines("x <- 1", file.path(files, "downloaded", "osf.io_abc", "analysis.R"))
writeLines("x <- 2", file.path(files, "run", "1", "analysis.R"))
withr::with_dir(files, utils::zip(file.path(job_dir, "files.zip"), c("downloaded", "run"), flags = "-r -q"))
job <- list(database_site = "openmind", database_id = "om_12")
out <- list(metacheck_version = "0.6.1", modules = list(), report_html = "<html>big</html>")

status <- list()
worker$.set_status <- function(job_dir, ...) { new <- list(...); status[names(new)] <<- new; invisible() }
calls <- list()
uploaded <- list()
fake_pcloud <- function(fail = character(0)) {
  function(method, params = list(), file = NULL, name = NULL, timeout = 120) {
    calls[[length(calls) + 1]] <<- list(method = method, path = params$path)
    if (method %in% fail) stop(method, ": pCloud answered 2000 Log in failed.", call. = FALSE)
    if (method == "deletefolderrecursive") stop(method, ": pCloud answered 2005 Directory does not exist.", call. = FALSE)
    if (!is.null(file)) uploaded[[paste0(params$path, "/", name)]] <<- readBin(file, "raw", file.size(file))
    list(result = 0L)
  }
}

# 3a. without credentials: skipped, nothing called
withr::with_envvar(c(PCLOUD_TOKEN = "", PCLOUD_HOST = ""), {
  worker$.pcloud_call <- fake_pcloud()
  worker$.store_in_database(job_dir, job, out)
})
stopifnot(identical(status$database$status, "skipped"), length(calls) == 0,
          identical(status$database$folder, "/metacheck_downloads/openmind/om_12"))

# 3b. stored, in the order the database needs (the crate last)
script <- Sys.getenv("METACHECK_EXTRACT_CODE")
has_script <- nzchar(script) && file.exists(script)
withr::with_envvar(c(PCLOUD_TOKEN = "t0ken", PCLOUD_HOST = "pcloud.invalid",
                     METACHECK_EXTRACT_CODE = if (has_script) script else file.path(tempdir(), "none.py")), {
  worker$.pcloud_call <- fake_pcloud()
  worker$.store_in_database(job_dir, job, out)
})
f <- "/metacheck_downloads/openmind/om_12"
stopifnot(identical(status$database$status, "stored"))
want <- c("results.json.gz", "report.html", "files.zip", if (has_script) "code.jsonl.gz", "parts.rds",
          "openscales/S1/S1.osd", "ro-crate-metadata.json")
stopifnot(identical(unlist(status$database$files), want))
stopifnot(identical(names(uploaded), paste0(f, "/", want)))
if (!has_script) stopifnot(grepl("not installed", status$database$code_error))
# the folders are made one level at a time, the old scales removed before the new
made <- vapply(Filter(function(x) x$method == "createfolderifnotexists", calls), `[[`, "", "path")
stopifnot(all(c("/metacheck_downloads", "/metacheck_downloads/openmind", f, paste0(f, "/openscales"),
                paste0(f, "/openscales/S1")) %in% made))
methods <- vapply(calls, `[[`, "", "method")
paths <- vapply(calls, function(x) x$path %||% "", "")
stopifnot(which(methods == "deletefolderrecursive") < which(paths == paste0(f, "/openscales/S1"))[1])
# results.json.gz: the result without the report page
res <- jsonlite::fromJSON(rawToChar(memDecompress(uploaded[[paste0(f, "/results.json.gz")]], "gzip")))
stopifnot(identical(res$metacheck_version, "0.6.1"), is.null(res$report_html))
# report.html: the report page as the job built it
stopifnot(identical(sub("\r?\n$", "", rawToChar(uploaded[[paste0(f, "/report.html")]])), "<html>big</html>"))
# code.jsonl.gz: only the code under downloaded/, with the repository's path
if (has_script) {
  code <- jsonlite::stream_in(gzcon(rawConnection(uploaded[[paste0(f, "/code.jsonl.gz")]])), verbose = FALSE)
  stopifnot(identical(code$p, "osf.io_abc/analysis.R"), identical(code$lang, "R"))
} else cat("(METACHECK_EXTRACT_CODE not given: code.jsonl.gz not tested)\n")
# the files of the job are left as they were (served for an hour)
stopifnot(file.exists(file.path(job_dir, c("rocrate.zip", "files.zip"))))

# 3c. a job without a crate, files or report stores its result alone
job_dir2 <- tempfile("job2")
dir.create(job_dir2)
calls <- list(); uploaded <- list()
withr::with_envvar(c(PCLOUD_TOKEN = "t0ken", PCLOUD_HOST = "pcloud.invalid"), {
  worker$.pcloud_call <- fake_pcloud()
  worker$.store_in_database(job_dir2, job, modifyList(out, list(report_html = "")))
})
stopifnot(identical(status$database$status, "stored"), identical(unlist(status$database$files), "results.json.gz"),
          !"deletefolderrecursive" %in% vapply(calls, `[[`, "", "method"))

# 3d. pCloud refuses: three tries, then "failed" with pCloud's answer; the job goes on
calls <- list()
worker$Sys.sleep <- function(s) invisible()
withr::with_envvar(c(PCLOUD_TOKEN = "t0ken", PCLOUD_HOST = "pcloud.invalid"), {
  worker$.pcloud_call <- fake_pcloud(fail = "uploadfile")
  suppressMessages(worker$.store_in_database(job_dir, job, out))
})
stopifnot(identical(status$database$status, "failed"), grepl("answered 2000", status$database$error),
          sum(vapply(calls, `[[`, "", "method") == "uploadfile") == 3)
cat("storing: ok\n")

# 4. the real call: the token never shows in an error
worker2 <- take("api/worker.R", c(".pcloud_call"), new.env(parent = globalenv()))
withr::with_envvar(c(PCLOUD_TOKEN = "SECRETtoken123", PCLOUD_HOST = "127.0.0.1:9"), {
  msg <- tryCatch({ worker2$.pcloud_call("listfolder", list(path = "/"), timeout = 5); "" },
                  error = function(e) conditionMessage(e))
})
stopifnot(nzchar(msg), !grepl("SECRETtoken123", msg), startsWith(msg, "listfolder: "))
cat("token hidden: ok\n")
cat("all database tests passed\n")
