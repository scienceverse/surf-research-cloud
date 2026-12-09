# Managed by the metacheck SURF Research Cloud component.
# Installs the metacheck R package from GitHub. CRAN dependencies were installed
# as Ubuntu binary packages (r2u) by the playbook, so only metacheck itself is
# built here. Usage: Rscript install-metacheck.R <owner/repo> <git ref>
# Reinstalls only when the commit on GitHub differs from the installed one.
#
# Through git, not GitHub's API: install_github() asks the API, which allows
# 60 requests an hour without a token and on 8 November 2026 answered with
# HTTP 504 pages for hours ("JSON: EXPECTED value GOT <"), so no update could
# install; git itself still answered. install_git() records the commit
# (RemoteSha), which metacheck-auto-update compares with GitHub's.
args <- commandArgs(trailingOnly = TRUE)
repo <- if (length(args) >= 1) args[[1]] else "scienceverse/metacheck"
ref <- if (length(args) >= 2) args[[2]] else "main"

options(timeout = 600)

# The packages metacheck needs (Depends and Imports of its DESCRIPTION on
# GitHub) that are missing here or older than the version it asks for, and the
# suggested ones (Suggests) that are installed but too old, are installed from
# CRAN first (r2u's binaries, through bspm). The build below installs no
# dependencies, so a new or raised Import made it fail; a suggested package
# that is too old (dev asks for archive >= 1.1.14 since 6 December 2026, for
# ResearchBox's compact archives) installs fine but fails when it is used.
needs <- tryCatch({
  d <- read.dcf(url(sprintf("https://raw.githubusercontent.com/%s/%s/DESCRIPTION", repo, ref)),
                fields = c("Depends", "Imports", "Suggests"))
  split <- function(f) { x <- trimws(unlist(strsplit(if (is.na(f)) "" else f, ","))); x[nzchar(x)] }
  x <- c(split(d[1, "Depends"]), split(d[1, "Imports"]))
  s <- split(d[1, "Suggests"])
  x <- c(x, s)
  data.frame(pkg = sub("^([A-Za-z0-9.]+).*", "\\1", x),
             min = ifelse(grepl(">=", x), sub(".*>=\\s*([0-9.-]+).*", "\\1", x), NA),
             suggested = rep(c(FALSE, TRUE), c(length(x) - length(s), length(s))))
}, error = function(e) {
  message("metacheck's DESCRIPTION could not be read (", conditionMessage(e), "); its packages are not checked")
  NULL
})
if (!is.null(needs)) {
  needs <- needs[needs$pkg != "R", ]
  installed <- vapply(needs$pkg, function(p) {
    v <- tryCatch(as.character(utils::packageVersion(p)), error = function(e) NA_character_)
    if (is.na(v)) NA_character_ else v
  }, character(1))
  old <- vapply(seq_along(installed), function(i) {
    if (is.na(installed[i])) return(!needs$suggested[i])   # a suggested package is not added
    !is.na(needs$min[i]) && package_version(installed[i]) < package_version(needs$min[i])
  }, logical(1))
  if (any(old)) {
    message("installing what metacheck needs first: ",
            paste0(needs$pkg[old], ifelse(is.na(needs$min[old]), "", paste0(" >= ", needs$min[old])),
                   " (", ifelse(is.na(installed[old]), "not installed", installed[old]), ")", collapse = ", "))
    utils::install.packages(needs$pkg[old])
  }
}

remotes::install_git(
  sprintf("https://github.com/%s.git", repo),
  ref = ref,
  dependencies = FALSE,   # all Imports came from r2u; keep the build deterministic
  upgrade = "never",
  build_vignettes = FALSE,
  quiet = FALSE
)

# Fail the playbook task if the package does not load.
if (!requireNamespace("metacheck", quietly = TRUE)) {
  stop("metacheck did not install")
}
desc <- utils::packageDescription("metacheck")
cat("metacheck", desc$Version, "from", desc$RemoteUrl %||% repo, "at",
    substr(desc$RemoteSha %||% "?", 1, 10), "\n")
