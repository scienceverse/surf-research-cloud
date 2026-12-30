# Tests for the models tried before this server's own (app/llm_first.R): the
# order of the servers (the GPU workspace, then the first server), which
# model is picked, the reason written to the log, and the settings a pick
# puts in place. The servers are replaced by stand-in answers
# (httr2::with_mocked_responses()); no request leaves this computer.
# Run with: Rscript tests/test-llm-first.R

stopifnot(file.exists("app/llm_first.R"))
`%||%` <- function(a, b) if (is.null(a)) b else a

# llm_first.R with the given settings, in an environment of its own
load_with <- function(...) {
  vars <- c(METACHECK_LLM_GPU_URL = "", METACHECK_LLM_GPU_MODELS = "", METACHECK_LLM_GPU_KEY = "",
            METACHECK_LLM_GPU_NAME = "the GPU", METACHECK_LLM_FIRST_URL = "",
            METACHECK_LLM_FIRST_MODELS = "", METACHECK_LLM_FIRST_KEY = "",
            METACHECK_LLM_FIRST_NAME = "SPIKE", METACHECK_LLM_FIRST_LOG = "")
  given <- c(...)
  vars[names(given)] <- given
  do.call(Sys.setenv, as.list(vars))
  env <- new.env(parent = globalenv())
  sys.source("app/llm_modules.R", envir = env)
  sys.source("app/llm_first.R", envir = env)
  # no question is sent to wake a model
  env$woken <- character(0)
  env$.llm_first_wake <- function(model, key, url) env$woken <- c(env$woken, paste(model, url))
  env
}
# an answer to /models: the models, each optionally with a status
models <- function(...) {
  m <- list(...)
  httr2::response_json(body = list(data = lapply(names(m), function(id)
    c(list(id = id), if (!is.na(m[[id]])) list(status_label = m[[id]])))))
}
# picks with the stand-in answers by address; an address without one fails
pick_with <- function(env, answers) {
  asked <- character(0)
  res <- httr2::with_mocked_responses(function(req) {
    asked <<- c(asked, req$url)
    a <- answers[[req$url]]
    if (is.null(a)) stop("no connection") else a
  }, env$.llm_first_pick())
  res$asked <- asked
  res
}
GPU <- "http://10.0.0.1:11435/v1"; SPIKE <- "https://relay.example/spike"
both <- c(METACHECK_LLM_GPU_URL = GPU, METACHECK_LLM_GPU_MODELS = "big,small",
          METACHECK_LLM_FIRST_URL = SPIKE, METACHECK_LLM_FIRST_MODELS = "qwen,deepseek")

# 1. nothing set up; one server; both, in order
stopifnot(!load_with()$llm_first_set())
stopifnot(!load_with(METACHECK_LLM_GPU_URL = GPU)$llm_first_set())   # no models
e <- load_with(METACHECK_LLM_FIRST_URL = paste0(SPIKE, "/"), METACHECK_LLM_FIRST_MODELS = "qwen")
stopifnot(e$llm_first_set(), length(e$llm_first_servers()) == 1,
          e$llm_first_servers()[[1]]$url == SPIKE, isTRUE(e$llm_first_servers()[[1]]$wake))
e <- load_with(both)
stopifnot(vapply(e$llm_first_servers(), function(s) s$url, "") == c(GPU, SPIKE),
          !e$llm_first_servers()[[1]]$wake, e$llm_first_servers()[[1]]$ask <= 10)

# 2. the GPU workspace answers: its first listed model, the first server is not asked
p <- pick_with(e, setNames(list(models(small = NA, other = NA)), paste0(GPU, "/models")))
stopifnot(p$model == "small", p$server$name == "the GPU", p$asked == paste0(GPU, "/models"))
p <- pick_with(e, setNames(list(models(small = NA, big = NA)), paste0(GPU, "/models")))
stopifnot(p$model == "big")

# 3. the GPU workspace is paused (no answer): the first server's running model
ans <- setNames(list(models(qwen = "initializing (loading onto GPU)", deepseek = "running")),
                paste0(SPIKE, "/models"))
p <- pick_with(e, ans)
stopifnot(p$model == "deepseek", p$server$name == "SPIKE", length(p$asked) == 2,
          p$asked[1] == paste0(GPU, "/models"), !length(e$woken))

# 4. neither has a model: this server's own, with the first server's reason
# first (the server watch reads the text before the first "; ")
p <- pick_with(e, list())
stopifnot(is.null(p$model), p$reason == "no answer; the GPU: no answer")
p <- pick_with(e, setNames(list(models(qwen = "stopped")), paste0(SPIKE, "/models")))
stopifnot(is.null(p$model), p$reason == "no model running; woke qwen; the GPU: no answer",
          e$woken == paste("qwen", SPIKE))
# the GPU workspace offers none of the chosen models, and is not woken
e <- load_with(both)
p <- pick_with(e, setNames(list(models(other = NA)), paste0(GPU, "/models")))
stopifnot(is.null(p$model), p$reason == "no answer; the GPU: none of the models listed", !length(e$woken))
# only the GPU workspace set up
e <- load_with(METACHECK_LLM_GPU_URL = GPU, METACHECK_LLM_GPU_MODELS = "big")
p <- pick_with(e, list())
stopifnot(is.null(p$model), p$reason == "no answer")

# 5. each server is asked with its own key
e <- load_with(both, METACHECK_LLM_GPU_KEY = "gpu-key", METACHECK_LLM_FIRST_KEY = "spike-key")
keys <- character(0)
invisible(httr2::with_mocked_responses(function(req) {
  keys[[req$url]] <<- paste(unlist(httr2::req_get_headers(req, "reveal")["Authorization"]), collapse = "")
  stop("no connection")
}, e$.llm_first_pick()))
stopifnot(keys[[paste0(GPU, "/models")]] == "Bearer gpu-key",
          keys[[paste0(SPIKE, "/models")]] == "Bearer spike-key")

# 6. the settings a pick puts in place, and going back
if (requireNamespace("metacheck", quietly = TRUE)) {
  e <- load_with(both, METACHECK_LLM_GPU_KEY = "gpu-key")
  before <- e$.llm_first_save()
  e$.llm_first_use("big", e$llm_first_servers()[[1]])
  stopifnot(getOption("metacheck.llm.vllm.base_url") == GPU, Sys.getenv("VLLM_API_KEY") == "gpu-key",
            getOption("ellmer_timeout_s") == e$LLM_GPU_TIMEOUT, metacheck::llm_model() == "vllm/big")
  e$.llm_first_use("qwen", e$llm_first_servers()[[2]])
  stopifnot(getOption("metacheck.llm.vllm.base_url") == SPIKE, getOption("ellmer_timeout_s") == 60)
  e$.llm_first_restore(before)
  stopifnot(identical(getOption("metacheck.llm.vllm.base_url"), before$base_url),
            identical(metacheck::llm_model(), before$model))

  # 7. one check: on the GPU workspace's model, and again on this server's
  # model when that fails; each written to the log
  ok <- structure(list(summary_table = data.frame(power_unchecked = 0), summary_text = ""),
                  class = "metacheck_module_output")
  bad <- structure(list(summary_table = data.frame(power_unchecked = 2), summary_text = ""),
                   class = "metacheck_module_output")
  one_check <- function(result_on_gpu) {
    log <- tempfile()
    e <- load_with(both, METACHECK_LLM_GPU_KEY = "gpu-key", METACHECK_LLM_FIRST_LOG = log)
    e$.llm_first$where <- "web"
    e$.llm_first$local <- before
    e$.llm_first$pick <- pick_with(e, setNames(list(models(big = NA)), paste0(GPU, "/models")))
    used <- character(0)
    run <- function(paper, module, ...) {
      used <<- c(used, getOption("metacheck.llm.vllm.base_url") %||% "local")
      if (length(used) == 1) result_on_gpu else ok
    }
    res <- e$.llm_first_run(run, NULL, "power")
    list(res = res, used = used, log = sub("^[^\t]*\t", "", readLines(log)),
         after = getOption("metacheck.llm.vllm.base_url"))
  }
  r <- one_check(ok)
  stopifnot(identical(r$res, ok), r$used == GPU, r$log == "web\tbig\trunning", identical(r$after, before$base_url))
  r <- one_check(bad)
  stopifnot(identical(r$res, ok), length(r$used) == 2, r$used[1] == GPU, r$used[2] == (before$base_url %||% "local"),
            r$log == "web\tlocal\tagain after big failed")

  # 8. the checks of LLM_EXTRA_MODULES: on the GPU workspace's model, whichever
  # it is, with this server's settings when the check stops there, and not in
  # the log
  extra_check <- function(model, result = ok) {
    log <- tempfile()
    e <- load_with(METACHECK_LLM_GPU_URL = GPU, METACHECK_LLM_GPU_MODELS = model,
                   METACHECK_LLM_GPU_KEY = "gpu-key", METACHECK_LLM_FIRST_LOG = log)
    e$.llm_first$local <- before
    e$.llm_first$pick <- pick_with(e, setNames(list(do.call(models, setNames(list(NA), model))), paste0(GPU, "/models")))
    used <- character(0)
    run <- function(paper, module, ...) {
      used <<- c(used, getOption("metacheck.llm.vllm.base_url") %||% "local")
      if (length(used) == 1 && inherits(result, "error")) stop(result) else ok
    }
    res <- e$.llm_first_run_extra(run, NULL, "ethics_check")
    list(res = res, used = used, log = file.exists(log), after = getOption("metacheck.llm.vllm.base_url"))
  }
  local_url <- before$base_url %||% "local"
  r <- extra_check("gpt-oss:120b-capped")
  stopifnot(identical(r$res, ok), r$used == GPU, !r$log, identical(r$after, before$base_url))
  # also with another model than the one they were validated with
  r <- extra_check("big")
  stopifnot(identical(r$res, ok), r$used == GPU, !r$log)
  r <- extra_check("gpt-oss:120b-capped", simpleError("no connection"))
  stopifnot(identical(r$res, ok), r$used == c(GPU, local_url), identical(r$after, before$base_url))

  # 9. which checks have the model on, read at the start of a real check
  e <- load_with()
  on_for <- function(model, extra, enabled = TRUE) {
    e$llm_only_for_listed_modules(enabled, extra)
    on.exit(suppressMessages(untrace("module_run", where = asNamespace("metacheck"))))
    if (is.null(model)) metacheck::llm_model(NULL) else metacheck::llm_model(model)
    checks <- c("power", "stat_p_nonsig", "ethics_check", "repo_check")
    checks[vapply(checks, function(m) {
      try(metacheck::module_run("no paper", m), silent = TRUE)   # stops after the switch is set
      metacheck::llm_use()
    }, logical(1))]
  }
  both_extra <- c("stat_p_nonsig", "ethics_check")
  gpt <- "vllm/gpt-oss:120b-capped"; qwen <- "vllm/qwen3.5:4b"
  stopifnot(identical(on_for(gpt, character(0)), "power"),
            identical(on_for(gpt, both_extra), c("power", both_extra)),
            identical(on_for(gpt, "ethics_check"), c("power", "ethics_check")),
            identical(on_for(gpt, "repo_check"), "power"),
            identical(on_for(qwen, both_extra), c("power", both_extra)),
            length(on_for(gpt, both_extra, enabled = FALSE)) == 0)
  # without a list of its own, a job has the model on for all three checks
  # with any model
  on_default <- function(model) {
    e$llm_only_for_listed_modules(TRUE)
    on.exit(suppressMessages(untrace("module_run", where = asNamespace("metacheck"))))
    metacheck::llm_model(model)
    checks <- c("power", "stat_p_nonsig", "ethics_check", "repo_check")
    checks[vapply(checks, function(m) {
      try(metacheck::module_run("no paper", m), silent = TRUE)
      metacheck::llm_use()
    }, logical(1))]
  }
  stopifnot(identical(on_default(gpt), c("power", both_extra)),
            identical(on_default(qwen), c("power", both_extra)))
  if (!is.null(before$model)) metacheck::llm_model(before$model)

  # 10. reg_check: only on the first model of the GPU workspace, with an
  # explanation when it is paused or lists other models, and with one time
  # limit for all comparisons of a job
  ns <- asNamespace("metacheck")
  compare_before <- get("regcheck_compare", envir = ns)
  put <- function(f) {
    for (w in list(ns, as.environment("package:metacheck"))) {
      locked <- bindingIsLocked("regcheck_compare", w)
      if (locked) unlockBinding("regcheck_compare", w)
      assign("regcheck_compare", f, envir = w)
      if (locked) lockBinding("regcheck_compare", w)
    }
  }
  library(metacheck)
  compare <- function(e, minutes, answers, times = 1, takes = 0) {
    limits <- numeric(0)
    put(function(paper_text, ..., timeout) { limits <<- c(limits, timeout); Sys.sleep(takes); "compared" })
    on.exit(put(compare_before))
    e$regcheck_on_gpu(minutes)
    res <- httr2::with_mocked_responses(function(req) {
      a <- answers[[req$url]]
      if (is.null(a)) stop("no connection") else a
    }, vapply(seq_len(times), function(i)
      tryCatch(regcheck_compare("text"), error = conditionMessage), ""))
    list(res = res, limits = limits)
  }
  e <- load_with(both)
  gpu_on <- setNames(list(models(big = NA, small = NA)), paste0(GPU, "/models"))
  Sys.setenv(REGCHECK_BASE_URL = "http://127.0.0.1:8002")
  r <- compare(e, 30, gpu_on)
  stopifnot(r$res == "compared", r$limits == 1800)
  r <- compare(e, 30, list())                                  # paused
  stopifnot(grepl("on the GPU, cannot be reached now", r$res), !length(r$limits))
  r <- compare(e, 30, setNames(list(models(small = NA)), paste0(GPU, "/models")))
  stopifnot(grepl("cannot be reached now", r$res), !length(r$limits))
  r <- compare(e, 32 / 60, gpu_on, times = 2, takes = 3)       # the time is shared
  stopifnot(r$res[1] == "compared", grepl("were over", r$res[2]), length(r$limits) == 1)
  Sys.setenv(REGCHECK_BASE_URL = "")
  e$regcheck_on_gpu()
  stopifnot(identical(get("regcheck_compare", envir = ns), compare_before))
} else cat("metacheck is not installed: parts 6 to 10 skipped\n")
cat("all tests passed\n")
