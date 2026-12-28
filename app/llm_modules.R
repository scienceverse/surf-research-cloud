## llm_modules.R ---------------------------------------------------------------
## Which metacheck checks may use the language model on this server: the power
## check (LLM_MODULES) and the checks in LLM_EXTRA_MODULES, for every paper
## (decided by Daniel Lakens on 28 December 2026: the model is on by default
## for the checks that it makes more accurate; before, the checks in
## LLM_EXTRA_MODULES used it only for a job that asked for them with the field
## `llm_checks`). The percentages of the checks in LLM_EXTRA_MODULES come from
## a validation with one model, so they use the model only when it is that one
## (LLM_EXTRA_MODEL); with any other model they work by rules. metacheck has
## one switch for all checks (llm_use()), so this sets it at the start of every check (a trace on
## metacheck's module_run(), which runs every check, also the ones a module
## such as tue_datamanager_check runs itself): on for the checks listed here
## when the model is available, off for all others, which then work by rules
## only. Used by the paper report app (app.R) and the web interface (worker.R).

LLM_MODULES <- c("power")
LLM_EXTRA_MODULES <- c("stat_p_nonsig", "ethics_check")
LLM_EXTRA_MODEL <- "^([^/]+/)*gpt-oss:120b"

# TRUE when the model (as llm_model() gives it, or its bare name) is the one
# the checks in LLM_EXTRA_MODULES were validated with.
llm_extra_model_ok <- function(model) {
  is.character(model) && length(model) == 1 && grepl(LLM_EXTRA_MODEL, model)
}

# enabled: whether a model is available and wanted for this job at all.
# extra: the checks of LLM_EXTRA_MODULES that may use the model (all of them,
# unless the caller names fewer).
llm_only_for_listed_modules <- function(enabled, extra = LLM_EXTRA_MODULES) {
  extra <- intersect(as.character(extra), LLM_EXTRA_MODULES)
  # the model is read when a check starts: llm_first.R may choose another one
  # for a check
  hook <- bquote(metacheck::llm_use(.(isTRUE(enabled)) &&
    (isTRUE(module %in% .(LLM_MODULES)) ||
       (isTRUE(module %in% .(extra)) && .(llm_extra_model_ok)(metacheck::llm_model())))))
  # metacheck's own calls (report(), report_module_run(), modules running
  # other modules) use the namespace's module_run(); a plain module_run() call
  # after library(metacheck) uses the attached package's copy, so both get it.
  places <- list(asNamespace("metacheck"))
  if ("package:metacheck" %in% search()) places <- c(places, list(as.environment("package:metacheck")))
  for (where in places) {
    suppressMessages(trace("module_run", tracer = hook, where = where, print = FALSE))
  }
  metacheck::llm_use(FALSE)
  invisible()
}
