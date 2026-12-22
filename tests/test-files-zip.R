# Tests for files.zip of a check with keep_files (worker.R, .zip_job_files()
# and .keep_needed_files()): of downloaded/ only the files metacheck's
# repo_files_to_store() chooses, of run/ only the files the code made or
# changed, by the reproducibility check's artifacts; a link is never followed.
# Run with: Rscript tests/test-files-zip.R
# Needs Linux (find, zip, du), processx and metacheck 0.6.1.13 or later.

stopifnot(file.exists("api/worker.R"))
`%||%` <- function(a, b) if (is.null(a)) b else a
stopifnot("repo_files_to_store" %in% getNamespaceExports("metacheck"))

take <- function(file, names, env) {
  for (e in parse(file, keep.source = FALSE)) {
    if (is.call(e) && identical(e[[1]], as.name("<-")) && is.name(e[[2]]) &&
        as.character(e[[2]]) %in% names) eval(e, envir = env)
  }
  env
}
w <- take("api/worker.R", c(".zip_job_files", ".keep_needed_files", "MAX_KEEP_FILES_MB",
                             "KEEP_FILES_ZIP_SECONDS"), new.env(parent = globalenv()))
status <- list()
w$.set_status <- function(job_dir, ...) status <<- utils::modifyList(status, list(...))

put <- function(path, text = "x") {
  dir.create(dirname(path), recursive = TRUE, showWarnings = FALSE)
  writeLines(text, path)
}
# A job: metacheck's session folder of downloads, and the folder the code ran
# in (a copy of the downloads, a file the code made, a file it changed, and a
# link to a file outside the job)
make_job <- function() {
  job <- tempfile("job_"); dir.create(job)
  dl <- file.path(tempdir(), paste0("downloads_", basename(job)))
  options(metacheck.repo_cache.session_dir = dl)
  osf <- file.path(dl, "osf.io_abcde")
  put(file.path(osf, "analysis.R"), c('d <- read.csv("data.csv")', 'ggsave("figures/fig1.png")',
                                      'imgs <- list.files("stimuli", pattern = "\\\\.jpg$")'))
  put(file.path(osf, "data.csv"), "x,y\n1,2")
  put(file.path(osf, "figures", "fig1.png"))
  put(file.path(osf, "stimuli", "face1.jpg"))
  put(file.path(osf, "README.pdf"))
  put(file.path(osf, "talk.mp4"))
  run <- file.path(tempdir(), paste0("repro_sandbox_", basename(job)))
  put(file.path(run, "analysis.R"), c('d <- read.csv("data.csv")', 'ggsave("figures/fig1.png")'))
  put(file.path(run, "data.csv"), "x,y\n1,2")
  put(file.path(run, "stimuli", "face1.jpg"))
  put(file.path(run, "results.csv"), "made by the code")
  put(file.path(run, "figures", "fig1.png"), "made again by the code")
  put(file.path(run, "_lib", "pkg", "DESCRIPTION"))
  outside <- tempfile("outside_"); writeLines("must stay", outside)
  file.symlink(outside, file.path(run, "link_out"))
  file.symlink(dirname(outside), file.path(run, "link_dir"))
  list(job = job, outside = outside,
       artifacts = data.frame(stage = c("before_run", "after_run", "after_run", "after_run"),
                              path = c("data.csv", "results.csv", "figures/fig1.png", "gone.csv"),
                              size = c(8, file.size(file.path(run, "results.csv")),
                                       file.size(file.path(run, "figures", "fig1.png")), 3),
                              status = c(NA, "new", "changed", "removed")))
}
zipped <- function(job) {
  z <- processx::run("unzip", c("-Z1", file.path(job, "files.zip")), error_on_status = FALSE)$stdout
  sort(strsplit(z, "\n", fixed = TRUE)[[1]])
}
clean <- function() unlink(list.files(tempdir(), pattern = "^(repro_sandbox_|downloads_|keep_files$)", full.names = TRUE),
                           recursive = TRUE)

# 1. with the artifacts: only what the checks and the code need, and what the code made
clean(); j <- make_job(); status <- list()
info <- w$.zip_job_files(j$job, j$artifacts)
stopifnot(identical(info$status, "kept"))
z <- zipped(j$job)
files <- z[!grepl("/$", z)]
want <- c("downloaded/osf.io_abcde/README.pdf", "downloaded/osf.io_abcde/analysis.R",
          "downloaded/osf.io_abcde/data.csv", "downloaded/osf.io_abcde/stimuli/face1.jpg",
          "run/1/figures/fig1.png", "run/1/results.csv")
if (!identical(sort(files), sort(want))) stop("files.zip holds: ", paste(files, collapse = ", "))
# fig1.png and talk.mp4; analysis.R, data.csv, face1.jpg and the two links in run/
if (info$left_out != 2 + 5) stop("left out: ", info$left_out)
stopifnot(identical(readLines(j$outside), "must stay"), file.exists(j$outside))

# 2. without artifacts (no code ran, or the check failed): run/ is kept whole
clean(); j <- make_job(); status <- list()
info <- w$.zip_job_files(j$job, NULL)
stopifnot(identical(info$status, "kept"))
z <- zipped(j$job)
stopifnot(all(c("run/1/analysis.R", "run/1/data.csv", "run/1/results.csv") %in% z),
          !"downloaded/osf.io_abcde/talk.mp4" %in% z, !any(grepl("^run/1/_lib/", z)))
stopifnot(file.exists(j$outside))
clean()
cat("test-files-zip.R: all tests passed\n")
