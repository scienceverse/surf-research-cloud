# Regression tests for bare DOI normalisation, port validation alignment,
# input_source parsing, query-secret stripping, and behavioural input staging
# in api/api.R and api/worker.R.
# Run with: Rscript tests/test-repocheck-inputs.R

stopifnot(file.exists("api/api.R"), file.exists("api/worker.R"))
invisible(parse("api/api.R"))
invisible(parse("api/worker.R"))

# Extract pure URL / input_source helpers from api/api.R
api_env <- new.env(parent = globalenv())
api_env$.public_ips <- function(host) {
  if (host %in% c("127.0.0.1", "localhost", "10.0.0.1")) {
    stop("Private host refused: ", host, call. = FALSE)
  }
  invisible(TRUE)
}
for (e in parse("api/api.R", keep.source = FALSE)) {
  if (is.call(e) && identical(e[[1]], as.name("<-")) && is.name(e[[2]]) &&
      as.character(e[[2]]) %in% c(".check_repo_url", ".check_public_url", ".parse_input_source")) {
    eval(e, envir = api_env)
  }
}

# Extract staging and display-URL helpers from api/worker.R
worker_env <- new.env(parent = globalenv())
worker_env$`%||%` <- function(a, b) if (is.null(a)) b else a
worker_env$.set_status <- function(...) invisible(NULL)
for (e in parse("api/worker.R", keep.source = FALSE)) {
  if (is.call(e) && identical(e[[1]], as.name("<-")) && is.name(e[[2]]) &&
      as.character(e[[2]]) %in% c(".clean_display_url", ".stage_repocheck_input",
                                   "CHECK_TIME_SHARE", "CHECK_TIME_MAX_MINUTES",
                                   ".check_minutes", ".check_time_options")) {
    eval(e, envir = worker_env)
  }
}

expect_err <- function(expr) {
  ok <- tryCatch({ force(expr); FALSE }, error = function(e) TRUE)
  stopifnot(ok)
}

# 1. Bare DOI / URL normalisation and synchronous explicit-port rejection
stopifnot(identical(api_env$.check_repo_url("10.5281/zenodo.13136174"),
                    "https://doi.org/10.5281/zenodo.13136174"))
stopifnot(identical(api_env$.check_repo_url("doi:10.4121/decee3aa-f7e7-4cbe-b320-15c0d3fc8504"),
                    "https://doi.org/10.4121/decee3aa-f7e7-4cbe-b320-15c0d3fc8504"))
stopifnot(identical(api_env$.check_repo_url("DOI: 10.5281/zenodo.13136174"),
                    "https://doi.org/10.5281/zenodo.13136174"))
stopifnot(identical(api_env$.check_repo_url("doi.org/10.5281/zenodo.13136174"),
                    "https://doi.org/10.5281/zenodo.13136174"))
stopifnot(identical(api_env$.check_repo_url("https://github.com/SysBioOncology/AutoencoderABM"),
                    "https://github.com/SysBioOncology/AutoencoderABM"))

expect_err(api_env$.check_repo_url("10.0.0.1/secret"))
expect_err(api_env$.check_repo_url("http://127.0.0.1/internal"))
expect_err(api_env$.check_repo_url("not a link"))
expect_err(api_env$.check_repo_url("https://github.com:443/org/repo"))
expect_err(api_env$.check_repo_url("http://example.org:8080/data"))

# If metacheck's repocheck app is installed/loaded, verify both validators agree
app_file <- tryCatch(system.file("app", "shiny_app_repocheck", "app.R", package = "metacheck"),
                     error = function(e) "")
if (nzchar(app_file) && file.exists(app_file)) {
  rc_app_env <- new.env(parent = globalenv())
  rc_app_env$`%||%` <- function(a, b) if (is.null(a)) b else a
  for (e in parse(app_file, keep.source = FALSE)) {
    if (is.call(e) && identical(e[[1]], as.name("<-")) && is.name(e[[2]]) &&
        identical(as.character(e[[2]]), "normalise_repo_url")) {
      eval(e, envir = rc_app_env)
    }
  }
  expect_err(rc_app_env$normalise_repo_url("https://github.com:443/org/repo"))
  stopifnot(identical(
    rc_app_env$normalise_repo_url(api_env$.check_repo_url("10.5281/zenodo.13136174")),
    "https://doi.org/10.5281/zenodo.13136174"
  ))
}

# 2. input_source validation
stopifnot(identical(api_env$.parse_input_source("zip"), "zip"))
stopifnot(identical(api_env$.parse_input_source("FOLDER"), "folder"))
stopifnot(is.null(api_env$.parse_input_source("")))
stopifnot(is.null(api_env$.parse_input_source(NULL)))
expect_err(api_env$.parse_input_source("tar"))

# 3. Display-URL sanitisation strips query secrets and fragments
stopifnot(identical(
  worker_env$.clean_display_url("https://osf.io/abcde/?view_only=SECRET_TOKEN#files"),
  "https://osf.io/abcde/"
))

# 4. Behavioural staging tests via .stage_repocheck_input()
make_test_zip <- function(zip_path) {
  src <- tempfile("surf_zip_src_")
  dir.create(src, recursive = TRUE)
  on.exit(unlink(src, recursive = TRUE), add = TRUE)
  writeLines("a,b\n1,2", file.path(src, "data.csv"))
  old <- setwd(src)
  on.exit(setwd(old), add = TRUE)
  utils::zip(zip_path, "data.csv", flags = "-q")
  stopifnot(file.exists(zip_path))
}

if (requireNamespace("metacheck", quietly = TRUE)) {
  # 4a. tue_datamanager_check + input_source = "zip": intact zip copy, input kept for restart
  jd1 <- tempfile("surf_jd1_")
  dir.create(jd1)
  on.exit(unlink(jd1, recursive = TRUE), add = TRUE)
  in1 <- file.path(jd1, "input.zip")
  make_test_zip(in1)
  checked1 <- FALSE
  extracted1 <- FALSE
  rc_mock1 <- list(
    check_zip = function(p) { checked1 <<- TRUE; invisible(1) },
    extract_zip = function(p, d) { extracted1 <<- TRUE; stop("should not extract") }
  )
  st1 <- worker_env$.stage_repocheck_input(
    jd1,
    list(input_kind = "zip", input_source = "zip", name = "my_pkg.zip", modules = "tue_datamanager_check"),
    in1, file.path(jd1, "repo"), rc_mock1
  )
  stopifnot(checked1, !extracted1)
  stopifnot(identical(st1$repo_dir, "my_pkg.zip"), isTRUE(st1$chdir))
  stopifnot(file.exists(file.path(jd1, "repo", "my_pkg.zip")))
  stopifnot(file.exists(in1))  # Original input preserved for .restart_job()

  # Guard against upload named "modules.zip"
  jd1m <- tempfile("surf_jd1m_")
  dir.create(jd1m)
  on.exit(unlink(jd1m, recursive = TRUE), add = TRUE)
  in1m <- file.path(jd1m, "input.zip")
  make_test_zip(in1m)
  st1m <- worker_env$.stage_repocheck_input(
    jd1m,
    list(input_kind = "zip", input_source = "zip", name = "modules.zip", modules = "tue_datamanager_check"),
    in1m, file.path(jd1m, "repo"), rc_mock1
  )
  stopifnot(identical(st1m$repo_dir, "modules_folder.zip"))

  # 4b. tue_datamanager_check + input_source = "folder": unpacked into directory
  jd2 <- tempfile("surf_jd2_")
  dir.create(jd2)
  on.exit(unlink(jd2, recursive = TRUE), add = TRUE)
  in2 <- file.path(jd2, "input.zip")
  make_test_zip(in2)
  extracted2 <- FALSE
  rc_mock2 <- list(
    check_zip = function(p) invisible(1),
    extract_zip = function(p, d) {
      extracted2 <<- TRUE
      dir.create(d, recursive = TRUE)
      utils::unzip(p, exdir = d)
      d
    }
  )
  st2 <- worker_env$.stage_repocheck_input(
    jd2,
    list(input_kind = "zip", input_source = "folder", name = "study_folder", modules = "tue_datamanager_check"),
    in2, file.path(jd2, "repo"), rc_mock2
  )
  stopifnot(extracted2, dir.exists(file.path(jd2, "repo", st2$repo_dir)))
  stopifnot(file.exists(file.path(jd2, "repo", st2$repo_dir, "data.csv")))

  # 4c. Another installed module with input_source = "zip": STILL unpacked into directory
  jd3 <- tempfile("surf_jd3_")
  dir.create(jd3)
  on.exit(unlink(jd3, recursive = TRUE), add = TRUE)
  in3 <- file.path(jd3, "input.zip")
  make_test_zip(in3)
  extracted3 <- FALSE
  rc_mock3 <- list(
    check_zip = function(p) invisible(1),
    extract_zip = function(p, d) {
      extracted3 <<- TRUE
      dir.create(d, recursive = TRUE)
      utils::unzip(p, exdir = d)
      d
    }
  )
  st3 <- worker_env$.stage_repocheck_input(
    jd3,
    list(input_kind = "zip", input_source = "zip", name = "other.zip", modules = "some_other_module"),
    in3, file.path(jd3, "repo"), rc_mock3
  )
  stopifnot(extracted3, dir.exists(file.path(jd3, "repo", st3$repo_dir)))

  # 4d. URL input preserves view_only token for fetching while stripping it from
  #     paper$info$title, metacheck's file-tree heading, and TDC's assembled reports
  rc_mock_url <- list(
    normalise_repo_url = function(u) u,
    download_args = list(max_file_size = 100, max_download_size = 500)
  )
  secret_url <- "https://osf.io/abcde/?view_only=SUPER_SECRET_TOKEN/with/slash#files"
  st4 <- worker_env$.stage_repocheck_input(
    jd3,
    list(input_kind = "url", url = secret_url, modules = "tue_datamanager_check"),
    file.path(jd3, "unused"), file.path(jd3, "repo_url"), rc_mock_url
  )
  stopifnot(!isTRUE(st4$chdir))
  stopifnot(grepl("SUPER_SECRET_TOKEN", paste(st4$paper$text, collapse = " "), fixed = TRUE))
  stopifnot(identical(st4$paper$info$title, "https://osf.io/abcde/"))
  stopifnot(!grepl("SUPER_SECRET_TOKEN", st4$paper$info$title, fixed = TRUE))
  if ("check_ownership" %in% names(metacheck::module_info("repo_check")$arg_defaults)) {
    stopifnot(identical(st4$args$repo_check$check_ownership, FALSE))
  }
  ft_tbl <- data.frame(
    repo_url = "https://osf.io/abcde/?view_only=SUPER_SECRET_TOKEN/with/slash",
    file_path = "data/results.csv",
    file_name = "results.csv",
    data_type = "data"
  )
  ft_block <- metacheck:::.file_tree_block(ft_tbl)
  stopifnot(any(grepl("https://osf.io/abcde/", ft_block, fixed = TRUE)))
  stopifnot(!any(grepl("SUPER_SECRET_TOKEN", ft_block, fixed = TRUE)))

  # Optional cross-repo E2E check against tue_datamanager_check when TDC_DIR is set
  tdc_dir <- Sys.getenv("TDC_DIR", unset = "")
  if (nzchar(tdc_dir) && file.exists(file.path(tdc_dir, "tue_datamanager_check.R"))) {
    tdc_env <- new.env(parent = asNamespace("metacheck"))
    for (rf in sort(list.files(file.path(tdc_dir, "R"), pattern = "\\.R$", full.names = TRUE))) {
      sys.source(rf, envir = tdc_env)
    }
    clean_u <- tdc_env$.tdc_clean_url(secret_url)
    pkg_nm <- gsub("[^A-Za-z0-9._-]+", "_", basename(sub("/+$", "", clean_u)))
    stopifnot(identical(pkg_nm, "abcde"), !grepl("SUPER_SECRET_TOKEN", pkg_nm, fixed = TRUE))
    pkg_stub <- list(remote = TRUE, zipped = FALSE, url = secret_url)
    acq_stub <- list(
      mode = "remote", url = secret_url, total_bytes = 123,
      has_unknown_size = FALSE, listing_incomplete = FALSE,
      n_listed = 1L, n_downloaded = 1L, oversize = character(0),
      failed = character(0), lfs_files = character(0)
    )
    items_stub <- tdc_env$.tdc_item("file_classification", "1.1", "File classification", "pass", "data: 1.")
    comp_stub <- data.frame(group = "Data", title = "Raw data", found = "found", files = "`data/results.csv`", note = "")
    ppl_stub <- list(answer = "no", source = "the data steward", quote = "", read = character(0), ethics_statements = list())
    rd_stub <- list(sections = NULL, revised = list(text = "Draft", added = character(0),
                                                    file = paste0(pkg_nm, "_README_revised.txt"),
                                                    method = "template", note = NULL))
    tree_out <- ft_block[-1]
    rep_std <- paste(tdc_env$.tdc_report(items_stub, comp_stub, tree_out, pkg_stub, rd_stub, ppl_stub, list(), acq = acq_stub), collapse = "\n")
    rep_chk <- tdc_env$.tdc_checks(items_stub, comp_stub, tree_out, rd_stub, ppl_stub, list())
    chk_all <- paste(c(rep_chk$title, rep_chk$found, rep_chk$todo, rep_chk$why, rep_chk$note, rep_chk$details), collapse = "\n")
    stopifnot(!grepl("SUPER_SECRET_TOKEN", rep_std, fixed = TRUE))
    stopifnot(!grepl("SUPER_SECRET_TOKEN", chk_all, fixed = TRUE))
    stopifnot(grepl("https://osf.io/abcde/", rep_std, fixed = TRUE))
    stopifnot(grepl("https://osf.io/abcde/", chk_all, fixed = TRUE))
  }
}

# The time metacheck may take for downloading and for reading follows the
# job's limit: a fifth of it, at most 15 minutes, and nothing without a limit
local({
  old_env <- Sys.getenv("METACHECK_JOB_TOTAL_MINUTES", unset = NA)
  old_opt <- options(metacheck.max_download_time = NULL, metacheck.max_read_time = NULL)
  on.exit({
    if (is.na(old_env)) Sys.unsetenv("METACHECK_JOB_TOTAL_MINUTES") else
      Sys.setenv(METACHECK_JOB_TOTAL_MINUTES = old_env)
    options(old_opt)
  })
  Sys.setenv(METACHECK_JOB_TOTAL_MINUTES = "30")
  stopifnot(identical(worker_env$.check_minutes(), 6))
  Sys.setenv(METACHECK_JOB_TOTAL_MINUTES = "70")
  stopifnot(identical(worker_env$.check_minutes(), 14))
  Sys.setenv(METACHECK_JOB_TOTAL_MINUTES = "600")
  stopifnot(identical(worker_env$.check_minutes(), 15))
  worker_env$.check_time_options()
  stopifnot(identical(getOption("metacheck.max_download_time"), 15),
            identical(getOption("metacheck.max_read_time"), 15))
  options(metacheck.max_download_time = NULL, metacheck.max_read_time = NULL)
  for (bad in c("", "abc", "0")) {
    Sys.setenv(METACHECK_JOB_TOTAL_MINUTES = bad)
    stopifnot(is.null(worker_env$.check_minutes()))
    worker_env$.check_time_options()
    stopifnot(is.null(getOption("metacheck.max_download_time")),
              is.null(getOption("metacheck.max_read_time")))
  }
})

# Verify do_repocheck still restores wd before unlink
worker_src <- paste(readLines("api/worker.R", warn = FALSE), collapse = "\n")
stopifnot(grepl("on\\.exit\\(setwd\\(old_wd\\), add = TRUE, after = FALSE\\)", worker_src))

cat("All surf-research-cloud repocheck input tests passed.\n")
