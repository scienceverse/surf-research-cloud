# surf-research-cloud

This repository sets up the servers that check scientific papers with
[metacheck](https://github.com/scienceverse/metacheck) on
[SURF Research Cloud](https://www.surf.nl/en/services/surf-research-cloud), the
Dutch research cloud service. It holds two Ansible playbooks (`metacheck.yml` and
`bibr.yml`), the web interface and website they install, and the scripts that keep
the server running. The SURF server `metacheckserve`, which every other part of the
system sends papers to, is built from this repository.

## How the parts hang together

```mermaid
flowchart LR
  REG[Study registries<br/>ClinicalTrials.gov, WHO ICTRP, OSF, PROSPERO]
  DBS[Other databases<br/>FLoRA, Retraction Watch, Wikidata]
  PRE[Preprint servers<br/>PsyArXiv, medRxiv and 5 more]
  JRN[Journal corpora<br/>scienceverse/papers]
  REPO[Data repositories<br/>OSF, GitHub, Zenodo ...]
  EOSC[EOSC computer eosc-small<br/>eosc-server]
  SNAP[snapshots<br/>GitHub + EOSC storage]
  PRIV[snapshots-private]
  MC[metacheck R package]
  SURF[SURF server metacheckserve<br/>surf-research-cloud]
  SITES[7 preprint report sites<br/>GitHub, every hour]
  CORPUS[Corpus runs<br/>server_corpus.R]
  PC[pCloud<br/>metacheck_downloads]
  SVDB[scienceverse-database<br/>nightly build + website]
  REG & DBS --> EOSC
  EOSC -->|public files| SNAP
  EOSC -->|contact details| PRIV
  SNAP --> MC --> SURF
  SNAP -->|registrations search| SVDB
  PRE --> SITES --> SURF
  JRN --> CORPUS --> SURF
  SURF -->|downloads| REPO
  SURF & SITES -->|crates, files, reports| PC
  PC --> SVDB
  SVDB -->|search API copy| SURF
  classDef here fill:#ffd54f,stroke:#e65100,stroke-width:3px
  class SURF here
```

### The parts

- **Study registries** (ClinicalTrials.gov, the WHO ICTRP, OSF Registries, PROSPERO): public lists of planned and registered studies, copied by the EOSC computer.
- **Other databases** (FLoRA, Retraction Watch, Wikidata journal names): lists of replications, retractions and journal names, copied by the EOSC computer.
- **Preprint servers** (PsyArXiv, medRxiv, SocArXiv, EdArXiv, MetaArXiv, EcoEvoRxiv, SportRxiv): where new preprints appear; the seven report sites take their preprints from them.
- **Journal corpora** (repository scienceverse/papers): collections of published papers, such as all papers of the Journal of Cognition, that corpus runs send through the SURF server.
- **Data repositories** (OSF, GitHub, Zenodo, Dataverse, Dryad, ResearchBox and others): where papers keep their data and code; the SURF server downloads from them.
- **EOSC computer `eosc-small`** (on the EOSC EU Node, reached over Tailscale, a private network program): runs the scheduled updates of the snapshots (the databases daily at 05:00 UTC; the WHO ICTRP on Monday and OSF on Thursday at 03:00; ClinicalTrials.gov on Saturday at 03:00; the update script is `registries/eosc/update.sh` in snapshots) and the Uptime Kuma dashboard that watches whether all services answer. Repository scienceverse/eosc-server (private) holds its set-up and dashboard files.
- **scienceverse/snapshots** (public): copies of the study registries and other databases as Parquet files (a compact table format), split into small files per number prefix, on its `data` branch and in the public EOSC storage container `metacheck` (https://s3.eu-1.iaas.open-science-cloud.ec.europa.eu/metacheck/); also a search database of all registrations, used by the Scienceverse Database website.
- **scienceverse/snapshots-private** (private): the personal contact details left out of the public snapshots; a second copy is kept in a non-public folder of the EOSC storage.
- **metacheck** (R package, github.com/scienceverse/metacheck; its branch `dev` is what the servers install): the checks of papers and of their data and code; reads the snapshots.
- **SURF server `metacheckserve`** (metacheckserve.metacheck.src.surf-hosted.nl, on SURF Research Cloud), set up by scienceverse/surf-research-cloud: the metacheck app, the web interface (`POST /api/jobs`), the closed space in which papers' code runs (the sandbox), GROBID, a local language model, and the copy of the Scienceverse Database search API.
- **7 preprint report sites** (GitHub repositories Lakens/psyarxiv_metacheck, medrxiv_metacheck, socarxiv_metacheck, edarxiv_metacheck, metaarxiv_metacheck, ecoevorxiv_metacheck, sportrxiv_metacheck): every hour a GitHub Actions run (a script GitHub runs on a schedule) sends one new preprint to the SURF server (`kind=check`, `report`, `run_code=true`, `rocrate=true`, `keep_files=true`) and stores its files and RO-Crate on pCloud itself.
- **Corpus runs**: the script `scripts/server_corpus.R` of scienceverse-database sends every paper of a scienceverse/papers corpus (such as the Journal of Cognition) to the SURF server with `database=true`; the server stores everything on pCloud.
- **pCloud** (an online file store): the folder `Applications/metacheck/metacheck_downloads/<site>/<id>/` holds, per study, `ro-crate-metadata.json`, `parts.rds`, `openscales/`, `files.zip`, `code.jsonl.gz`, `results.json.gz` and `report.html`.
- **scienceverse/scienceverse-database** (public): a nightly GitHub Actions build (03:41 UTC) that writes missing `code.jsonl.gz` files on pCloud (`scripts/pcloud_code.py`), reads all crates from pCloud, and publishes the website on GitHub Pages (search of files, variables, scales, code and registrations) plus an SQLite database on its release `api-database`, which the SURF server's search API (Datasette, at `/scienceverse-api/`) downloads.

### Where this repository sits

This repository is the highlighted box. Everything that checks a paper ends up
here: the report sites and the corpus runs send their papers to the web interface
this repository installs, metacheck (installed from its `dev` branch, and kept up
to date by a timer this repository installs) does the checking, the server
downloads the papers' data and code from the data repositories, runs that code in
its sandbox, and writes the RO-Crates. For corpus runs the server itself stores the
results on pCloud, from where the nightly build of scienceverse-database reads them;
that build's SQLite database comes back to this server as the search API. The
EOSC computer watches this server through `/server-status.json`.

## Contents

- [How the parts hang together](#how-the-parts-hang-together)
- [1. What this repository is for](#1-what-this-repository-is-for)
  - [SURF Research Cloud in plain words](#surf-research-cloud-in-plain-words)
  - [The two components](#the-two-components)
  - [The server metacheckserve as it runs](#the-server-metacheckserve-as-it-runs)
- [2. Every file and folder](#2-every-file-and-folder)
- [3. Setting up a workspace](#3-setting-up-a-workspace)
  - [Component definitions](#component-definitions)
  - [Catalog items](#catalog-items)
  - [A bibr server and a metacheck server on a private network](#a-bibr-server-and-a-metacheck-server-on-a-private-network)
  - [Running a playbook by hand](#running-a-playbook-by-hand)
- [4. Parameters](#4-parameters)
  - [How parameters are given and kept](#how-parameters-are-given-and-kept)
  - [bibr parameters](#bibr-parameters)
  - [metacheck parameters](#metacheck-parameters)
  - [Fixed settings](#fixed-settings)
- [5. What each playbook does](#5-what-each-playbook-does)
  - [bibr.yml step by step](#bibryml-step-by-step)
  - [metacheck.yml step by step](#metacheckyml-step-by-step)
  - [What is installed where](#what-is-installed-where)
  - [Services and timers](#services-and-timers)
  - [Web addresses (nginx locations)](#web-addresses-nginx-locations)
- [6. Updating the server](#6-updating-the-server)
  - [Installing new versions by itself](#installing-new-versions-by-itself)
  - [Updating this repository's code on the server by hand](#updating-this-repositorys-code-on-the-server-by-hand)
  - [Before a metacheck change reaches the server](#before-a-metacheck-change-reaches-the-server)
- [7. The web interface: a report from any programming language](#the-web-interface-a-report-from-any-programming-language)
- [8. What a job does, step by step](#8-what-a-job-does-step-by-step)
- [9. Running code: the sandbox](#9-running-code-the-sandbox)
- [10. Language models](#10-language-models)
- [11. A workspace without bibr](#11-a-workspace-without-bibr)
- [12. Smaller workspaces and workspaces without a GPU](#12-smaller-workspaces-and-workspaces-without-a-gpu)
- [13. Keys and secrets](#13-keys-and-secrets)
- [14. Opening the servers to anyone](#14-opening-the-servers-to-anyone)
- [15. The websites (site/)](#15-the-websites-site)
- [16. The paper report app (app/)](#16-the-paper-report-app-app)
- [17. The Scienceverse Database search API](#17-the-scienceverse-database-search-api)
- [18. Watching the server: messages to Discord and the status file](#18-watching-the-server-messages-to-discord-and-the-status-file)
- [19. Use counts](#19-use-counts)
- [20. Operating and repairing a workspace](#20-operating-and-repairing-a-workspace)
- [21. Tests](#21-tests)
- [22. learnings.md](#22-learningsmd)
- [23. Licence](#23-licence)

---

## 1. What this repository is for

metacheck checks scientific papers: their statistics, their power analyses, their
references, their preregistrations, and the data and code they share. It is an R
package. To check papers for other people and other programs, it needs a server:
something that takes a paper, converts the PDF to structured text, runs the checks,
downloads the paper's data and code, runs that code safely, and returns a report.
This repository builds such a server on SURF Research Cloud, so that no paper has to
leave Dutch research infrastructure: the PDF conversion, the language model and the
code runs all happen on the server.

### SURF Research Cloud in plain words

| Term | Meaning |
|---|---|
| SURF Research Cloud (SRC) | SURF's service for renting virtual computers for research, managed through a web portal |
| workspace | one such virtual computer (here: Ubuntu 22.04) |
| flavour | the size of a workspace: processors, memory, and whether it has a graphics processor (GPU), such as `A10 - 1 GPU` or `4 Core - 32 GB RAM` |
| component | one installation step that SRC runs on a new workspace. A component can be an Ansible playbook in a Git repository. This repository supplies two components: `bibr` (`bibr.yml`) and `metacheck` (`metacheck.yml`) |
| catalog item | a recipe for a workspace: a list of components in order, the allowed flavours and the parameters. People in the collaboration create workspaces from catalog items |
| Ansible playbook | a file in YAML format that lists installation steps (install these packages, write this file, start this service); the program `ansible-playbook` carries them out. Running it again changes only what differs |
| parameter | a setting of a component that is filled in for each catalog item or workspace, such as `metacheck_public` |
| SRAM | SURF Research Access Management, SURF's login service. Web addresses behind "the SRAM login" ask visitors to log in as members of the collaboration |
| SRC-Nginx | SURF's component that installs nginx (the web server program that answers at the workspace's address) with the SRAM login. This repository's playbooks add their web addresses to it |
| SRC-External plugin | SURF's component that runs playbooks from outside repositories, such as this one |
| storage volume | a disk that outlives a workspace; mounted under `/data/<name>` |
| private network | an SRC network that joins workspaces; every port a program listens on is reachable from the other workspaces on it (addresses `10.10.10.x`), and from nowhere else |

SRC runs a component's playbook as root on the workspace itself, when it creates the
workspace:

```
ansible-playbook --connection=local -i localhost, -b --extra-vars="<parameters>" metacheck.yml
```

### The two components

| Component | File | Installs | Needs |
|---|---|---|---|
| bibr | `bibr.yml` | [bibr](https://github.com/scienceverse/bibr) (`bibr serve`, the GLM-OCR model server and Redis, in Docker), which turns a PDF into structured JSON on the workspace's GPU, and Ollama with a small language model for bibr's title, author and metadata step. It offers bibr's API to the workspace and to other workspaces on the same private network | an NVIDIA GPU (A10) |
| metacheck | `metacheck.yml` | R, Quarto, Shiny Server, metacheck (`dev` branch) with this repository's edition of metacheck's paper report app (`app/`), the web interface (`api/`), the website (`site/`), the sandbox for running code, and, as chosen by parameters, GROBID, LibreOffice, Ollama and the Scienceverse Database search API | nothing special; a GPU only for a local model on the GPU |

The metacheck component converts PDFs with a bibr server (on the same workspace or on
the private network), or with GROBID (a program that converts scientific PDFs to
structured XML), either on the workspace itself or on another server.

The tag
[`v0.1-single-workspace`](https://github.com/scienceverse/surf-research-cloud/tree/v0.1-single-workspace)
holds an older version that installed everything as one component. `bibr.yml` still
takes over that version's secrets (`/etc/metacheck/bibr_api_key`, `ocr_api_key`,
`redis_password`) and its Docker folder (`<volume>/metacheck-docker`) when it finds
them, and `tasks/ollama.yml` removes its Ollama settings file
(`/etc/systemd/system/ollama.service.d/metacheck.conf`).

### The server metacheckserve as it runs

The server that the report sites, the corpus runs and the website use is the
workspace `metacheckserve`, at `https://metacheckserve.metacheck.src.surf-hosted.nl/`.
It runs only the metacheck component (no bibr). Its own answers show how it is set
up: `GET /api/health` gives `"bibr":false`, `"grobid":"local"`, `"llm":"ollama"`,
`"sandbox":"docker"`, `"run_code":true` and `"workers":4`; the website, the app and
the web interface are open without a login; and the search API answers at
`/scienceverse-api/`. That means: GROBID and LibreOffice on the workspace
(`metacheck_grobid_url=local`, `metacheck_docx_converter=local`), the language model
on the processors (`metacheck_llm=ollama-cpu`), the models of TU/e's SPIKE-1 tried
first through the SPIKE relay (`metacheck_llm_first_*`), four jobs at a time
(`metacheck_api_workers=4`), public access (`metacheck_public=true`), and the search
API (`metacheck_scienceverse_api=true`). The exact parameters are in
`/etc/metacheck-settings.json` on the workspace (root only, because it holds keys).

---

## 2. Every file and folder

| Path | What it is |
|---|---|
| `README.md` | this description |
| `learnings.md` | what was learned when the server stopped running code after a metacheck change, and the checks to make before a metacheck change reaches the server (see [22](#22-learningsmd)) |
| `bibr.yml` | the bibr component's playbook |
| `metacheck.yml` | the metacheck component's playbook |
| `.gitattributes` | stores every text file with Unix line endings (`eol=lf`), so the shell scripts run on the workspace even when edited on Windows; `.png` files as binary |
| `.gitignore` | leaves out Python's `__pycache__/` folders |
| **`tasks/`** | steps shared by the playbooks or kept apart for readability |
| `tasks/base.yml` | first steps of both playbooks: waits for the workspace, refuses anything but Ubuntu 22.04, looks for an NVIDIA GPU (`has_gpu`), starts the status file, installs basic packages (curl, git, jq, openssl and others) |
| `tasks/cleanup.yml` | last step of both: `apt-get clean`, which removes downloaded package files (SURF's CUDA component leaves about 4 GB of them) |
| `tasks/large_disk.yml` | finds a large disk and sets `large_disk`: the first storage volume under `/data/` (kept), else the temporary `/mnt/scratch` of GPU flavours (emptied at every restart), else none (the boot disk) |
| `tasks/ollama.yml` | installs Ollama, sets where it listens and keeps its models, its context window, how long it keeps a model loaded, and its processor weight; downloads one model |
| `tasks/sandbox.yml` | Docker with user remapping, the 60 GB sandbox file system, the jobs' packages folder, the guard and its sudo rule, the jobs' `docker` command, the timer that stops overdue containers, and the sandbox images |
| `tasks/grobid.yml` | GROBID on the workspace in Docker (service `metacheck-grobid`, `127.0.0.1:8070`), for `metacheck_grobid_url=local` |
| `tasks/docx.yml` | LibreOffice (in Gotenberg's image) in Docker (service `metacheck-docx`, `127.0.0.1:3000`), for `metacheck_docx_converter=local` |
| `tasks/regcheck.yml` | RegCheck in Docker (service `metacheck-regcheck`, `127.0.0.1:8002`) and its embedding model in Ollama, for `metacheck_regcheck=auto` |
| `tasks/scienceverse_api.yml` | the Scienceverse Database search API: Python 3.12, Datasette and its MCP plugin, the services, the update timer and the nginx location |
| **`templates/`** | files the playbooks fill in with the parameters (Jinja2 templates, `.j2`) |
| `templates/metacheck/Renviron.j2` | `/home/shiny/.Renviron`: every setting the app, the web interface, its jobs and the timers read (bibr address and token, GROBID, LibreOffice, model, keys, folders, Discord, mail) |
| `templates/metacheck/metacheck-api.service.j2` | the web interface's service (`metacheck-api`) |
| `templates/metacheck/metacheck-nginx.conf.j2` | the metacheck web addresses, in two variants (with SRAM login and open to anyone) |
| `templates/metacheck/auto-update.conf.j2` | `/etc/metacheck-auto-update.conf`, the settings of the automatic update |
| `templates/bibr/bibr.env.j2` | bibr's settings file `/opt/bibr/.env` |
| `templates/bibr/docker-compose.override.yml.j2` | lets bibr's container reach Ollama, and makes bibr listen on the private network address |
| `templates/bibr/bibr-stack.service.j2` | the service `bibr-stack`, which builds and starts bibr's containers in the background |
| `templates/bibr/bibr-nginx.conf.j2` | the bibr web addresses `/bibr/` and `/bibr-status` (SRAM login) |
| `templates/bibr/bibr-public-nginx.conf.j2` | bibr's public entrance (holds bibr's token; root only) |
| `templates/bibr/bibr-llm-share-nginx.conf.j2` | the entrance through which metacheck workspaces on the private network use the bibr workspace's model (port 11435) |
| **`files/`** | files the playbooks copy unchanged |
| `files/metacheck/install-metacheck.R` | installs metacheck from GitHub through git, after installing from CRAN the packages its `DESCRIPTION` needs |
| `files/metacheck/install-modules.R` | installs or updates the modules in `metacheck_modules` with `metacheck::module_install()` / `module_update()` |
| `files/metacheck/fetch-api-helpers.sh` | copies metacheck's API helper code (`inst/plumber/utils`) and its repository check app (`inst/app/shiny_app_repocheck`) from the same branch, because they are not part of the installed package |
| `files/metacheck/metacheck-auto-update` | the automatic update command (`/usr/local/sbin/metacheck-auto-update`) |
| `files/metacheck/metacheck-auto-update.service`, `.timer` | run it 15 minutes after the workspace starts and 15 minutes after each run ends |
| `files/metacheck/metacheck-public` | the command `metacheck-public on|off|status` |
| `files/metacheck/metacheck-public-limit.conf` | nginx's per-visitor limits while the app and web interface are public |
| `files/metacheck/metacheck-sandbox` | the guard: a Python program, the only way jobs can use Docker |
| `files/metacheck/metacheck-usage` | the command `metacheck-usage`, which sums up the use counts |
| `files/metacheck/shiny-server.conf` | Shiny Server's settings (`127.0.0.1:3838`, runs as `shiny`, no idle time limit) |
| `files/bibr/bibr-stack-up.sh` | builds bibr's images (one at a time, only when missing or after a new bibr version) and starts its containers |
| `files/bibr/bibr-public` | the command `bibr-public on|off|status` |
| `files/bibr/bibr-public-limit.conf` | nginx's per-visitor limit for bibr's public entrance |
| `files/scienceverse-api/datasette.yml` | Datasette's settings and the five searches |
| `files/scienceverse-api/metadata.yml` | the titles and links on the search API's pages |
| `files/scienceverse-api/scienceverse-api-update` | downloads and checks a new database and restarts the search API |
| `files/gpu/gpu-share-model.sh` | run once on a GPU workspace: shares its Ollama model with the metacheck workspace over the private network, behind a key (see [A GPU workspace that is asked first](#a-gpu-workspace-that-is-asked-first)) |
| **`api/`** | the web interface, installed in `/opt/metacheck-component/api/` |
| `api/api.R` | the web interface itself (plumber, an R package that turns R functions into web addresses): reads uploads, keeps the queue, starts jobs, answers status requests |
| `api/worker.R` | runs one job in its own R process: conversion, checks, code run, RO-Crate, files, storing on pCloud, report |
| `api/paper_input.R` | tells file kinds apart by their bytes, and checks that an address is on the public internet; used by `api.R` and `worker.R` |
| `api/notify.R` | sends short messages to a Discord channel |
| `api/watch.R` | the server watch: every 15 minutes, checks that the parts answer, and reports problems |
| `api/psyarxiv_reports.R` | the PsyArXiv reports prototype: the list, the details, readers' messages and delete links |
| `api/psyarxiv-reports-generate.R` | makes the PsyArXiv reports every hour (switched off by default) |
| **`app/`** | this repository's edition of metacheck's paper report app, installed in `/srv/shiny-server/metacheck/` |
| `app/app.R` | the app |
| `app/bibr_client.R` | converts a PDF with a self-hosted bibr; also used by the web interface |
| `app/llm_modules.R` | lets only the power check, `stat_p_nonsig` and `ethics_check` use the language model; also used by the web interface |
| `app/llm_first.R` | tries the model of a GPU workspace and then the models of another server (SPIKE-1) before the server's own; also used by the web interface |
| `app/api_keys.R` | visitors' own API keys, and the notice when the server's key ran out |
| `app/background_job.R` | runs each report in its own R process, so one report does not stop the app for other visitors |
| `app/render_report.R` | builds reports with Quarto |
| `app/shiny_progress.R` | shows metacheck's progress messages in the app's progress bar, or writes them to a file that the web interface reads |
| `app/www/` | the app's style sheet, script and logo |
| **`site/`** | the website, installed in `/opt/metacheck-component/site/` (see [15](#15-the-websites-site)) |
| `site/index.html`, `site.js`, `site.css` | the main page and its script and style |
| `site/local.js` | shows the texts for the metacheck Docker installation when the web interface says it runs there |
| `site/check-link.js`, `check-pages.css` | shared by the PsyArXiv and ResearchBox check pages |
| `site/psyarxiv/` | the PsyArXiv check page |
| `site/researchbox/` | the ResearchBox check page |
| `site/datamanager/` | the TU/e Data Manager check page (a copy of `web/` in Lakens/tue_datamanager_check) |
| `site/psyarxiv-reports/` | the PsyArXiv reports page (prototype) |
| `site/fonts/` | the Cabin font and its licence |
| `site/images/logo.png` | metacheck's logo |
| `site/vendor/jszip.min.js` | JSZip 3.10.1, which packs a folder into a .zip in the browser |
| **`spike_relay/app.R`** | the relay on TU/e's Shiny server through which the SURF server reaches TU/e's SPIKE-1 models (not installed on a workspace; see [The SPIKE relay](#the-spike-relay)) |
| **`tests/`** | tests (see [21](#21-tests)) |
| `tests/test-database.R` | jobs with `database=true`: the fields, the time limits, the storing on pCloud |
| `tests/test-files-zip.R` | `files.zip` of a check with `keep_files`: only the downloaded files the checks need and the files the code made; links are not followed (needs Linux and metacheck 0.6.1.13 or later) |
| `tests/test-llm-first.R` | the GPU workspace and the models tried first: the order in which they are asked, a paused workspace, the fallback; `reg_check` when the GPU workspace is paused |
| `tests/test-repocheck-inputs.R` | links, DOIs, `input_source`, hiding secrets in addresses, staging of uploads, time limits |
| `tests/guard/run.sh`, `capture.R`, `replay.py`, `bin/docker` | checks that the guard lets through the Docker commands a metacheck version sends, and still refuses what it must |

---

## 3. Setting up a workspace

### Component definitions

In the SRC portal, under Development, Components, "+", each component is defined
once:

| Field | bibr | metacheck |
|---|---|---|
| Script type | Ansible Playbook | Ansible Playbook |
| Repository URL | `https://github.com/scienceverse/surf-research-cloud.git` | same |
| Path | `bibr.yml` | `metacheck.yml` |
| Tag | `main` (or a release tag) | same |
| Script availability | publicly available on Git | same |
| Access format / label | `/bibr/docs` → "bibr API" | `/metacheck/` → "metacheck report app" |

### Catalog items

The two components make three catalog items:

| Catalog item | Components, in this order | Flavour | Use |
|---|---|---|---|
| bibr server | `SRC-OS`, `SRC-CO`, `SRC-Nginx`, `SRC-External plugin`, `bibr` | A10 (GPU required) | PDF extraction for the collaboration, through its API |
| metacheck server | `SRC-OS`, `SRC-CO`, `SRC-Nginx`, `SRC-External plugin`, `metacheck` | A10 for a local model on the GPU; any flavour without | the paper report app, the web interface and the website |
| metacheck + bibr | `SRC-OS`, `SRC-CO`, `SRC-Nginx`, `SRC-External plugin`, `bibr`, `metacheck` | A10 (one or two GPUs) | everything on one workspace |

`bibr` must come before `metacheck` on one workspace: metacheck then finds the local
bibr and its token by itself (`/etc/bibr/api_key`), and both use the same Ollama.

All use the operating system `Ubuntu 2204 with CUDA` (or `Ubuntu 2204` for a
metacheck server without a GPU). Ubuntu 24.04 is not supported: SRC's
`SRC-External` component, which every component from outside SURF needs, is not
available for it, and `tasks/base.yml` stops on anything but 22.04.

Further settings of each catalog item:

| Wizard step | Setting | Value | Why |
|---|---|---|---|
| 1, components | SRC-External | `SRC-External plugin` (not the Docker or ansible2.11 variants) | runs Ansible playbooks with Ansible 11.1, as tested |
| 1, components | CUDA | `CUDA`, after SRC-External plugin and before bibr/metacheck | installs the NVIDIA driver and CUDA; the operating system choice "Ubuntu 22.04" has none |
| 5, cloud provider | operating system / flavours | `Ubuntu 22.04` / `A10 - 1 GPU`, `A10 - 2 GPU` | an RTX2080 has too little GPU memory |
| 6, parameters | `co_passwordless_sudo` (SRC-CO) | `true` | without it, sudo on the workspace asks for a password nobody has |
| 7, workspace settings | boot disk size | 100 GB | with the default 20 GB, the CUDA component alone filled the disk to 98% |
| 7, workspace settings | access button | `Webinterface (https:)` | |

Do not open extra ports.

For a metacheck workspace without a GPU, use a catalog item like "metacheck server"
without the CUDA component and with processor-only flavours (see
[12](#12-smaller-workspaces-and-workspaces-without-a-gpu)).

A storage volume can be reused by a later workspace: Docker images, model files, job
folders and use counts on it are reused, and the playbooks give their ownership to
the new workspace's users (whose user numbers may differ).

### A bibr server and a metacheck server on a private network

A workspace can only join a private network when it is created.

1. In the SRC portal, create a private network for the collaboration (provider SURF
   HPC Cloud). Wait until it is "available".
2. Create the **bibr server** workspace and select that network in the workspace's
   options. Attach a storage volume of at least 150 GB.
3. When the bibr component has run, its install log (and the summary at its end)
   shows the address for metacheck workspaces, such as `http://10.10.10.12:8000`. The
   token is in `/etc/bibr/api_key` on that workspace (`sudo cat /etc/bibr/api_key`).
   Or set `bibr_api_key` to a token of your own (32 or more characters) when creating
   the bibr workspace, so it is known in advance.
4. Create the **metacheck server** workspace on the same network, with
   `metacheck_bibr_url` set to that address and `metacheck_bibr_api_key` to the
   token. The playbook stops when the two are swapped (an address in the token's
   field), an easy mistake in the portal, where the token's row comes first.

The first start of a bibr server builds its Docker images in the background (20 to
40 minutes; progress at `/bibr-status`). Until bibr answers, the app shows a warning
when its bibr option is chosen, and the metacheck playbook only warns.

A parameter's value is visible in plain text in the workspace's "Logs" tab in the
SRC portal when a component fails (SRC's own hiding of values missed the token).
Anyone in the collaboration who can read workspace logs can then see bibr's token.

### Running a playbook by hand

On a workspace, the way SRC's External plugin runs it:

```
git clone https://github.com/scienceverse/surf-research-cloud.git
cd surf-research-cloud
uv venv ~/ansible-env --python 3.12 --seed
VIRTUAL_ENV=~/ansible-env uv pip install ansible==11.1.0
sudo ~/ansible-env/bin/ansible-playbook --connection=local -i localhost, -b bibr.yml
sudo ~/ansible-env/bin/ansible-playbook --connection=local -i localhost, -b metacheck.yml \
     -e "metacheck_bibr_url=http://10.10.10.12:8000 metacheck_bibr_api_key=..."
```

A repeat run of either playbook changes nothing but its progress log and restarts no
service, unless something it installs has changed. Ansible's check mode (`--check`)
does not show what `metacheck.yml` will do: it skips the commands the playbook uses to
look things up (the large disk, the GPU, the local GROBID), so its decisions differ
from a real run. Compare the summary at the end of a real run with that of the
previous run instead (keep the output, for example with `| tee ~/playbook.log`).

---

## 4. Parameters

### How parameters are given and kept

All values are strings. SRC does not allow empty values, so `none` means "not set",
`auto` means "decide on the workspace", and `keep` means "keep the value stored
before".

**metacheck.yml keeps its parameters.** Each parameter given to a run (`-e` /
`--extra-vars`) is kept in `/etc/metacheck-settings.json` (root only; it holds
passwords and keys). A later run uses, for each parameter, the value given in that
run, else the value given at an earlier run, else the default in
`metacheck_settings_defaults` at the top of `metacheck.yml`. So a run without
parameters, such as one by hand to install a change to this repository, leaves the
workspace as it was set up.

- A run first lists which parameters were given now, which at an earlier run, and
  which have their default (the names only, not the values).
- Only given parameters are kept, so a changed default in this repository still
  reaches a workspace where that parameter was never given.
- To change one, give it (`-e metacheck_public=false`); to return to the default,
  give the default's value.
- The file is written at the very end, only when the run succeeds, so a failed run
  keeps the earlier parameters.
- `sudo metacheck-public on|off` writes `metacheck_public` into the file too.
- The keys of the data repositories, the pCloud key and the Discord webhook are not
  in this file: each is kept in a file of its own, read back on every run (`keep`).

**bibr.yml does not keep its parameters**: each run uses the values given, else its
defaults. Its secrets stay in `/etc/bibr/` across runs.

### bibr parameters

| Parameter | Default | Meaning |
|---|---|---|
| `bibr_ref` | `v0.7.3` | bibr version (git tag) |
| `bibr_llm_provider` | `ollama` | `ollama` = local model on the GPU; `google`, `anthropic` or `openai` = a cloud model with a key below |
| `bibr_llm_model` | `qwen3.5:4b` | Ollama model tag, or the cloud model's name |
| `bibr_ollama_context` | `16384` | Ollama's context window in tokens (its default of 4,096 cut off bibr's title step) |
| `bibr_google_api_key`, `bibr_anthropic_api_key`, `bibr_openai_api_key` | `none` | keys for cloud providers only |
| `bibr_crossref_email` | `none` | contact address for Crossref's faster service for identified users; set it: Crossref lookups are slow without it |
| `bibr_ocr_mem_fraction` | `0.60` | share of GPU memory the OCR server reserves |
| `bibr_api_key` | `auto` | bibr's token: made on the workspace, or a fixed one of 32 or more letters, digits or `. _ ~ -` |
| `bibr_listen` | `auto` | `auto` = 127.0.0.1 plus the private network address (`10.10.10.x`) when there is one; `local` = 127.0.0.1 only; or an extra IPv4 address |
| `bibr_public` | `false` | `true` opens bibr to anyone at the workspace's address, without the SRAM login (see [14](#14-opening-the-servers-to-anyone)) |
| `bibr_share_llm` | `true` | lets metacheck workspaces on the private network use this workspace's model through port 11435, with bibr's token (see [10](#a-metacheck-workspace-that-uses-the-bibr-workspaces-model)) |
| `bibr_docker_root` | `auto` | where Docker keeps its images (about 110 GB): `auto` = the storage volume, else `/mnt/scratch`, else `/var/lib/docker` |
| `bibr_max_upload` | `100M` | largest PDF nginx accepts at `/bibr/` |
| `bibr_start` | `true` | `false` installs everything but does not build or start the containers |

### metacheck parameters

| Parameter | Default | Meaning |
|---|---|---|
| `metacheck_repo` / `metacheck_ref` | `scienceverse/metacheck` / `dev` | where metacheck comes from. `dev` is where metacheck is developed; `main` lags months behind. Every commit on this branch is installed by the automatic update; a tag installs only that release |
| `metacheck_modules` | `Lakens/tue_datamanager_check` | modules to install from GitHub (`owner/repo`, separated by commas or spaces; `none` = none), with `metacheck::module_install()` into `/opt/metacheck-component/modules` (`METACHECK_MODULES_DIR`); each playbook run and each automatic update brings them to the newest commit. A module that cannot be installed is reported and skipped (see [Installed modules](#installed-modules)) |
| `metacheck_bibr_url` | `auto` | `auto` = the bibr on this workspace, if the bibr component ran first; `none` = no bibr; or an address such as `http://10.10.10.12:8000` |
| `metacheck_bibr_api_key` | `none` | bibr's token; required with an address |
| `metacheck_grobid_url` | `https://grobid.hti.ieis.tue.nl` | the GROBID server the web interface converts a PDF with when bibr fails or there is none; `local` = GROBID on this workspace (see [11](#11-a-workspace-without-bibr)); `none` = no second converter |
| `metacheck_docx_converter` | `local` | `local` = LibreOffice on this workspace makes a PDF of an old Word file (`.doc`) for GROBID when there is no bibr (see [11](#11-a-workspace-without-bibr)); `none` = such files need bibr. Needs Docker, which the sandbox installs |
| `metacheck_llm` | `ollama` | the model for the power check: `ollama` = a local model when the workspace has a GPU, otherwise the model of the bibr workspace on the private network; `bibr` = always the bibr workspace's; `ollama-cpu` = a local model on the processors; `url` = another server's (see [A model on another server](#a-model-on-another-server)); `none` = no model (the app's cloud providers are still possible) |
| `metacheck_llm_model` | `qwen3.5:4b` | Ollama model tag; with `bibr`, the model bibr serves; with `url`, the name the other server gives the model |
| `metacheck_ollama_context` | `16384` | Ollama's context window in tokens |
| `metacheck_ollama_keep_alive` | `auto` | how long Ollama keeps the model loaded after its last use (`30m`, `2h`, `-1` = always); `auto` = 30 minutes on the processors (`ollama-cpu`), which then gives its memory (4 to 13 GB) back to the jobs between uses, and always on a GPU. Loading it again took 6 to 70 s on a 4-core workspace |
| `metacheck_llm_url` | `none` | with `url`: the other server's OpenAI-compatible address, with or without `/v1` |
| `metacheck_llm_api_key` | `none` | with `url`: that server's key (sent as `Authorization: Bearer`); `none` = no key |
| `metacheck_llm_name` | `none` | with `url`: the name the app shows for that server; `none` = its host name |
| `metacheck_llm_max_tokens` | `none` | the longest answer, in tokens, the model may give; `none` = metacheck's default. A model that reasons before it answers needs more (16000 for DeepSeek on SPIKE-1) |
| `metacheck_llm_first_url` | `none` | an OpenAI-compatible address whose models the power check tries before the model of `metacheck_llm` (see [Models tried first](#models-tried-first)), used as given: `/models` and `/chat/completions` follow it; `none` = none |
| `metacheck_llm_first_models` | `none` | with `metacheck_llm_first_url`: the models to try, in order, separated by commas (required with an address) |
| `metacheck_llm_first_api_key` | `none` | with `metacheck_llm_first_url`: that server's key |
| `metacheck_llm_first_name` | `none` | with `metacheck_llm_first_url`: the name shown for that server; `none` = its host name |
| `metacheck_llm_gpu_url` | `none` | the OpenAI-compatible address of a GPU workspace that is asked before the models tried first, and used when it is switched on (see [A GPU workspace that is asked first](#a-gpu-workspace-that-is-asked-first)); `none` = none |
| `metacheck_llm_gpu_models` | `none` | with `metacheck_llm_gpu_url`: the models to try, in order, separated by commas (required with an address) |
| `metacheck_llm_gpu_api_key` | `none` | with `metacheck_llm_gpu_url`: that workspace's key; `none` = no key |
| `metacheck_llm_gpu_name` | `none` | with `metacheck_llm_gpu_url`: the name the app shows for it; `none` = "SURF's GPU workspace" |
| `metacheck_regcheck` | `auto` | `auto` = RegCheck on this workspace for the module `reg_check`, when there is a GPU workspace (`metacheck_llm_gpu_url`), a local model (`ollama` or `ollama-cpu`) and `metacheck_run_code`; `none` = not (see [Comparing a paper with its preregistration](#comparing-a-paper-with-its-preregistration)) |
| `metacheck_mistral_api_key`, `metacheck_groq_api_key` | `none` | keys for the paper report app's optional cloud model providers |
| `metacheck_max_upload` | `100M` | the largest upload nginx accepts at the paper report app (`/metacheck/`); the web interface has its own fixed limits |
| `metacheck_public` | `false` | `true` opens the website, the app and the web interface to anyone, without the SRAM login (see [14](#14-opening-the-servers-to-anyone)) |
| `metacheck_auto_update` | `true` | `true` installs new versions of metacheck and of the modules by itself (see [Installing new versions by itself](#installing-new-versions-by-itself)); `false` = only when the playbook runs |
| `metacheck_psyarxiv_reports` | `0` | PsyArXiv reports prototype: every hour, a checklist report for each of this many newest PsyArXiv preprints without one; `0` = switched off (see [PsyArXiv reports](#psyarxiv-reports-prototype)) |
| `metacheck_psyarxiv_reports_back_days` | `730` | when none of the newest needs a report, one older preprint without one per run, going back this many days; `0` = only the newest |
| `metacheck_api_workers` | `2` | web interface jobs at a time, each in its own R process; the others wait in the queue |
| `metacheck_sandbox_cpus` | `auto` | processors one job's code may use in the sandbox; `auto` = 4, or fewer when the workspace has fewer |
| `metacheck_sandbox_memory` | `auto` | memory one job's code may use, such as `8G` or `6000M`; `auto` = 16G, or less (see [12](#12-smaller-workspaces-and-workspaces-without-a-gpu)) |
| `metacheck_mail_to`, `metacheck_mail_from` | `none` | where "report a mistake" messages of the PsyArXiv reports are mailed, and from which address |
| `metacheck_smtp_url`, `metacheck_smtp_user`, `metacheck_smtp_password` | `none` | the mail server for those messages (such as `smtps://smtp.gmail.com:465`); `none` = messages are only saved |
| `metacheck_scienceverse_api` | `false` | `true` = the Scienceverse Database search API at `/scienceverse-api/`, open to anyone (see [17](#17-the-scienceverse-database-search-api)); `false` = not installed, or switched off (the database stays on disk) |
| `metacheck_discord_webhook` | `keep` | a Discord channel's webhook address for messages about the server (see [18](#18-watching-the-server-messages-to-discord-and-the-status-file)); `keep` = the one stored before; `none` = none. Must look like `https://discord.com/api/webhooks/<number>/<code>` |
| `metacheck_github_pat`, `metacheck_osf_pat`, `metacheck_dryad_client_id`, `metacheck_dryad_client_secret`, `metacheck_researchbox_api_key`, `metacheck_gitlab_pat`, `metacheck_openalex_api_key` | `keep` | keys for the data repositories and OpenAlex (see [API keys for the data repositories](#api-keys-for-the-data-repositories)); `keep` = the one stored before; `none` = none |
| `metacheck_pcloud_token`, `metacheck_pcloud_host` | `keep` | the pCloud key with which jobs sent with `database=true` store their results in the Scienceverse Database, and pCloud's API host for it (`eapi.pcloud.com` for an account in Europe, `api.pcloud.com` in the United States); kept as the keys above |

The keys (`*_pat`, `*_key`, `*_secret`, pCloud) must consist of letters, digits and
`_.~+/=@-` only, so a key cannot break the line of `.Renviron` it is written to.

### Fixed settings

These are in `vars` of `metacheck.yml` but not among the parameters that are kept.
They can be given with `-e` for one run.

| Setting | Value | Meaning |
|---|---|---|
| `metacheck_run_code` | `true` | set up the sandbox and run code; skipped anyway on a workspace that also runs bibr (`/opt/bibr` exists), whose containers need other Docker settings |
| `metacheck_sandbox_size` | `60G` | size of the sandbox file system |
| `metacheck_sandbox_images` | `ghcr.io/scienceverse/metacheck_r_large:latest`, `ghcr.io/scienceverse/metacheck_py_large:latest`, `python:2.7-slim` | the images code runs in |
| `metacheck_grobid_image` | `grobid/grobid:0.9.1-crf` | GROBID without deep learning models (about 0.5 GB, needs no GPU) |
| `metacheck_docx_image` | `gotenberg/gotenberg:8.38.1-libreoffice` | Gotenberg with LibreOffice only (about 0.45 GB) |
| `metacheck_extract_code_url` | `https://raw.githubusercontent.com/scienceverse/scienceverse-database/main/scripts/extract_code.py` | the Scienceverse Database's script that writes `code.jsonl.gz`; downloaded at every run |
| `metacheck_shiny_port`, `metacheck_api_port` | `3838`, `2005` | Shiny Server and the web interface, on 127.0.0.1 |
| `metacheck_component_dir` | `/opt/metacheck-component` | the component's own folder |
| `scienceverse_api_datasette`, `scienceverse_api_datasette_mcp` | `1.0a48`, `0.4` | Datasette and datasette-mcp versions |
| `scienceverse_api_schema` | `1` | the database's `schema_version` the search API's queries were written for |
| `scienceverse_api_rate`, `scienceverse_api_burst` | `120r/m`, `60` | per-address limit of the search API |
| `quarto_version` | `1.10.19` | Quarto |
| `shiny_server_deb` | Shiny Server 1.5.23.1030 | |
| `r_packages` | the list of R packages installed as Ubuntu packages | |

---

## 5. What each playbook does

### bibr.yml step by step

1. **Shared first steps** (`tasks/base.yml`), then stops when there is no NVIDIA GPU.
2. **Secrets.** Makes `/opt/bibr-component/bin` and `/etc/bibr` (root only). Checks
   and writes a fixed `bibr_api_key`. Takes over the secrets of the single-workspace
   version from `/etc/metacheck/` when present. Makes the missing secrets once with
   `openssl rand -hex 32`: `api_key` (bibr's token), `ocr_api_key` (the OCR server's
   token) and `redis_password`.
3. **Docker and the NVIDIA container toolkit**, with the NVIDIA runtime registered.
   Docker's images go to `bibr_docker_root`, or with `auto`: no large disk →
   `/var/lib/docker`; the storage volume (or `/mnt/scratch`) → its `metacheck-docker`
   folder when that exists, else its `docker` folder. Stops with less than 90 GB free
   there. Switches off Docker 29's containerd image store, which ignores Docker's
   data folder, and makes Docker wait for that disk at boot.
4. **Ollama** (`tasks/ollama.yml`), when `bibr_llm_provider` is `ollama`, after
   Docker so it can listen on Docker's bridge address `172.17.0.1`, which bibr's
   container reaches (as `host.docker.internal`) and other workspaces cannot. Ollama
   has no login. Downloads the model.
5. **Where bibr listens**: 127.0.0.1:8000 and, with `auto`, the workspace's
   `10.10.10.x` address.
6. **bibr itself**: clones bibr at `bibr_ref` into `/opt/bibr`; marks a rebuild
   (`/opt/bibr/.rebuild`) when an existing clone changed; writes `/opt/bibr/.env` and
   `docker-compose.override.yml`; installs `bibr-stack-up.sh` and the service
   `bibr-stack`, and starts it in the background (it builds the images only when they
   are missing or bibr's version changed, one image at a time, retrying failed builds
   up to four times, then starts the containers and writes progress to
   `/var/log/bibr/status.txt`).
7. **nginx** (only with SRC-Nginx): `/bibr/` (bibr's API, SRAM login) and
   `/bibr-status`; the workspace root goes to `/bibr/docs` unless a root is already
   set (the metacheck component overwrites it); prepares the public entrance and its
   limit and installs `bibr-public`; adds the model entrance on port 11435 when
   `bibr_share_llm` is `true`, the provider is Ollama and the workspace has a
   `10.10.10.x` address; reloads nginx; opens or closes the public entrance as
   `bibr_public` says.
8. `apt-get clean`, the status file, and a summary with bibr's addresses.

### metacheck.yml step by step

1. **The parameters**: given now, else given before, else the default (see
   [4](#how-parameters-are-given-and-kept)), and a list of where each came from.
2. **Shared first steps** (`tasks/base.yml`); makes `/opt/metacheck-component/bin`.
3. **Which bibr**: with `auto`, the bibr on this workspace if `/etc/bibr/api_key`
   exists; checks the bibr and GROBID settings; checks (a warning, not an error)
   that the GROBID server and bibr answer (`/api/isalive`, `/ready`).
4. **Which model**: checks the model settings; decides between a local model
   (`ollama` with a GPU, or `ollama-cpu`), the bibr workspace's model (`bibr`, or
   `ollama` without a GPU, with a bibr address), another server's model (`url`) or
   none; asks each of these servers for its models and reports whether they answer
   and list the chosen model (warnings only); the same for the models tried first
   and for the GPU workspace asked before them, which may be paused (a note, not
   a warning).
5. **Large disk** (`tasks/large_disk.yml`), and the folder for use counts.
6. **Ollama** (`tasks/ollama.yml`) for a local model, with the keep-alive time.
7. **R and the packages**: the apt sources of
   [r2u](https://eddelbuettel.github.io/r2u/) (CRAN packages as Ubuntu packages) and
   CRAN, with r2u's packages preferred over Ubuntu's own; R; `bspm` (lets
   `install.packages()` use r2u's packages, for root only); every package in
   `r_packages`; Quarto 1.10.19; Shiny Server 1.5.23.
8. **Holds off the automatic update** for the rest of the run: starts a helper unit,
   `metacheck-playbook-hold`, that takes the update's lock
   `/run/metacheck-auto-update.lock` (waiting up to 30 minutes for a running update)
   and keeps it for at most an hour.
9. **metacheck** from GitHub (`install-metacheck.R`), and the modules
   (`install-modules.R`).
10. **The app**: copies `app/` to `/srv/shiny-server/metacheck/`, removes Shiny
    Server's sample apps, writes `shiny-server.conf`.
11. **Folders** for use counts, the PsyArXiv reports (`reports/`, `feedback/`,
    `deleted/`), and the delete-link key (`/opt/metacheck-component/psyarxiv-reports.secret`,
    made once).
12. **The Discord webhook and the keys**: checks them, stores the given ones in
    `/etc/metacheck-discord-webhook` and `/etc/metacheck-keys/<VARIABLE>`, removes
    those set to `none`, and reads back what is stored. Makes metacheck's state folder
    `/var/lib/metacheck-state`.
13. **`/home/shiny/.Renviron`** from `templates/metacheck/Renviron.j2`, then starts
    Shiny Server (restarts it when something it uses changed).
14. **The sandbox** (`tasks/sandbox.yml`), unless `metacheck_run_code` is false or
    bibr is on this workspace; first decides what one job's code may use (see
    [12](#12-smaller-workspaces-and-workspaces-without-a-gpu)). Code runs only when
    every sandbox image is present.
15. **GROBID** (`tasks/grobid.yml`) and **LibreOffice** (`tasks/docx.yml`) when
    chosen; both need the Docker the sandbox installed, and are skipped with a note
    without it.
16. **The web interface**: fetches metacheck's API helper code and repository check
    app (`fetch-api-helpers.sh`); installs `metacheck-usage`; copies the files of
    `api/` and three files of `app/` to `/opt/metacheck-component/api/`; downloads
    `extract_code.py` beside them (a failed download keeps the earlier copy); copies
    `site/`; makes the job folder; installs and starts the service `metacheck-api`;
    waits until `/health` answers.
17. **Timers**: the PsyArXiv reports (on only when `metacheck_psyarxiv_reports` is
    above 0), the server watch (on only with a Discord webhook), and the automatic
    update (on with `metacheck_auto_update`), with `/etc/metacheck-auto-update.conf`.
18. **nginx** (only with SRC-Nginx): writes both variants of the metacheck web
    addresses to `/opt/metacheck-component/nginx/`, installs the per-visitor limits
    and `metacheck-public`, puts the variant `metacheck_public` asks for in place,
    and writes `00-root.conf` (the root shows the website; `/datamanager/`,
    `/researchbox/`, `/psyarxiv/` and `/psyarxiv-reports/` show its pages); checks
    and reloads nginx. Without SRC-Nginx, the app is only reachable on the workspace
    itself (`http://127.0.0.1:3838/metacheck/`).
19. **The search API** (`tasks/scienceverse_api.yml`) with
    `metacheck_scienceverse_api=true`; a failure there does not stop the playbook.
    With `false`, removes its nginx location and stops its service and timer (the
    database stays on disk).
20. `apt-get clean`, lets the automatic update run again, writes the parameters file,
    the status file, and a summary.

### What is installed where

`<volume>` is the storage volume under `/data/` when there is one; the second path
is used without one.

| Path | What |
|---|---|
| `/opt/metacheck-component/bin/` | `install-metacheck.R`, `install-modules.R`, `fetch-api-helpers.sh` |
| `/opt/metacheck-component/modules/` | installed modules (`METACHECK_MODULES_DIR`) |
| `/opt/metacheck-component/api/` | `api.R`, `worker.R`, `paper_input.R`, `notify.R`, `watch.R`, `psyarxiv_reports.R`, `psyarxiv-reports-generate.R`, `bibr_client.R`, `llm_modules.R`, `llm_first.R`, `extract_code.py`, `metacheck-plumber/utils/` (metacheck's API helpers), `metacheck-repocheck/` (metacheck's repository check app) |
| `/opt/metacheck-component/site/` | the website |
| `/opt/metacheck-component/sandbox-bin/docker` | the jobs' `docker` command, which calls the guard through sudo |
| `/opt/metacheck-component/nginx/` | `metacheck-login.conf`, `metacheck-public.conf` |
| `/opt/metacheck-component/psyarxiv-reports.secret` | the key of the PsyArXiv reports' delete links (root only) |
| `/srv/shiny-server/metacheck/` | the paper report app |
| `/home/shiny/.Renviron` | the settings and keys every R process of the `shiny` user reads (readable by `shiny` only) |
| `/etc/metacheck-settings.json` | the kept parameters (root only) |
| `/etc/metacheck-keys/` | one file per key (root only) |
| `/etc/metacheck-discord-webhook` | the Discord webhook (root only) |
| `/etc/metacheck-sandbox.conf` | the sandbox limits the guard reads |
| `/etc/metacheck-auto-update.conf` | the automatic update's settings |
| `/etc/sudoers.d/metacheck-sandbox` | lets `shiny` run the guard, and nothing else, as root |
| `/etc/docker/daemon.json` | Docker's settings for the sandbox |
| `/usr/local/sbin/` | `metacheck-auto-update`, `metacheck-public`, `metacheck-sandbox`, `metacheck-usage`, `scienceverse-api-update`; on a bibr workspace `bibr-public` |
| `<volume>/metacheck-api-jobs`, `/var/lib/metacheck-api/jobs` | the web interface's job folders |
| `<volume>/metacheck-usage`, `/var/lib/metacheck-usage` | use counts |
| `<volume>/psyarxiv-reports`, `/var/lib/metacheck-psyarxiv-reports` | the PsyArXiv reports |
| `<volume>/metacheck-sandbox.img`, `/var/lib/metacheck-sandbox.img` | the 60 GB file that holds the sandbox file system, mounted at `/srv/metacheck-sandbox` |
| `<volume>/metacheck-sandbox-lib`, `/var/lib/metacheck-sandbox-lib` | the jobs' packages folders (the first is linked from the second) |
| `<volume>/sandbox-docker`, `/var/lib/docker` | Docker's images on a metacheck workspace |
| `<volume>/ollama-models`, `/usr/share/ollama/.ollama/models` | Ollama's model files (never on `/mnt/scratch`, which is emptied at restart) |
| `/var/lib/metacheck-state/` | metacheck's record of refused or exhausted keys (`METACHECK_STATE_DIR`) |
| `/var/lib/metacheck-watch/` | the server watch's `state.json`, `llm-first.log`, `llm-first-summary.txt`, and `update-failed` |
| `/var/lib/metacheck-watch-public/status.json` | the public status file |
| `/opt/scienceverse-api/` | the search API's Python environment, `datasette.yml`, `metadata.yml` |
| `/var/lib/scienceverse-api/scienceverse.sqlite` | the Scienceverse Database |
| `/var/log/metacheck/status.txt`, `auto-update.log` | install progress; the automatic update's log |
| `/run/metacheck-api.drain` | while it exists, no queued job starts |
| `/run/metacheck-auto-update.lock`, `.postponed` | the update's lock, and since when it has been put off |
| On a bibr workspace: `/opt/bibr`, `/opt/bibr-component`, `/etc/bibr/`, `/var/log/bibr/` | bibr's code and settings, the component's script and public entrance, the secrets, the progress and build logs |

### Services and timers

A *service* is a program the system (systemd) starts and restarts; a *timer* starts a
service at set times.

| Service | Address | What |
|---|---|---|
| `shiny-server` | 127.0.0.1:3838 | the paper report app |
| `metacheck-api` | 127.0.0.1:2005 | the web interface (runs as `shiny`) |
| `metacheck-grobid` | 127.0.0.1:8070 | GROBID in Docker, at most 6 GB of memory |
| `metacheck-docx` | 127.0.0.1:3000 | LibreOffice (Gotenberg) in Docker, at most 2 GB of memory |
| `metacheck-regcheck` | 127.0.0.1:8002 | RegCheck in Docker, at most 1 GB of memory |
| `ollama` | 127.0.0.1:11434, or 172.17.0.1:11434 | the language model |
| `scienceverse-api` | 127.0.0.1:8001 | Datasette (runs as `scienceverse-api`, at most 4 GB of memory) |
| `docker` | | Docker |
| `bibr-stack` (bibr workspace) | 127.0.0.1:8000 and the private address | builds and starts bibr's containers |

| Timer | When | Runs |
|---|---|---|
| `metacheck-auto-update.timer` | 15 minutes after boot, then 15 minutes after each run ends (plus up to 60 s at random) | `metacheck-auto-update` |
| `metacheck-watch.timer` | 10 minutes after boot, then every 15 minutes; only with a Discord webhook | `watch.R` as `shiny` |
| `metacheck-psyarxiv-reports.timer` | 15 minutes after boot, then an hour after each run ends; only when `metacheck_psyarxiv_reports` is above 0 | `psyarxiv-reports-generate.R` as `shiny` |
| `metacheck-sandbox-reap.timer` | every 5 minutes | `metacheck-sandbox reap` |
| `scienceverse-api-update.timer` | every two hours at 20 minutes past (plus up to 10 minutes at random) | `scienceverse-api-update` |

### Web addresses (nginx locations)

| Address | Shows | Login |
|---|---|---|
| `/` | the website (rewritten to `/site/` by `00-root.conf`) | as `/site/` |
| `/site/` | the website's files | SRAM login, or open with `metacheck-public on` |
| `/psyarxiv/`, `/researchbox/`, `/datamanager/`, `/psyarxiv-reports/` | the check pages and the reports page (rewritten to `/site/<page>/`) | as `/site/` |
| `/psyarxiv-reports-files/` | the stored PsyArXiv reports (the `.json` files next to them are refused) | as `/site/` |
| `/metacheck/` | the paper report app | SRAM login, or open |
| `/api/` | the web interface; `/api/__docs__/` its interactive documentation | SRAM login, or open |
| `/server-status.json` | what the server watch finds wrong now | SRAM login, or open |
| `/metacheck-status` | the metacheck component's install progress | always SRAM login |
| `/scienceverse-api/`, `/scienceverse-api/-/mcp` | the Scienceverse Database search API | always open |
| `/bibr/`, `/bibr-status` (bibr workspace) | bibr's API, its build progress | always SRAM login |
| `/` and everything else (bibr workspace, while `bibr-public on`) | bibr's API, with nginx adding the token | open |
| `10.10.10.x:11435` (bibr workspace) | `/v1/chat/completions` and `/v1/models` of its model, with bibr's token | private network only |

---

## 6. Updating the server

Three things change on the server, each in its own way:

| What | How it reaches the server |
|---|---|
| metacheck and the installed modules | by themselves, within about 15 minutes of a new commit on GitHub (`metacheck-auto-update`) |
| this repository's code: web interface (`api/`), paper report app (`app/`), website (`site/`) | by itself, within about 15 minutes of a new commit on `metacheck_component_ref` (`main`) of `metacheck_component_repo` (`metacheck-auto-update`, with `fetch-component-code.sh`); `metacheck_component_repo = none` switches this off. When the web interface does not answer with the new code, the previous code is put back and that commit is not tried again |
| the rest of this repository (guard, services, settings, nginx, the playbook, the update scripts themselves) | only when `metacheck.yml` runs: by hand, or when SRC creates a workspace. The update's log says when such files changed |
| the Scienceverse Database of the search API | by itself, every two hours (`scienceverse-api-update`) |

### Installing new versions by itself

With `metacheck_auto_update = true` (the default), the timer
`metacheck-auto-update.timer` runs `/usr/local/sbin/metacheck-auto-update` 15 minutes
after the workspace starts and 15 minutes after each run ends. It compares the commit
metacheck was installed from (`RemoteSha` in its `DESCRIPTION`) with the newest commit
of `metacheck_ref` on GitHub (asked with `git ls-remote`), and each installed module's
commit with the newest commit of the branch it came from; a module in the list that is
not installed yet counts as new. When GitHub does not answer, it tries again at the
next run. When something is new, it:

1. **drains the web interface**: it makes the file `/run/metacheck-api.drain`, so no
   queued job starts (new jobs are still taken and wait), and waits until no job
   runs, because a job's R process stops with the web interface. It waits at most 10
   minutes (`DRAIN_WAIT_MINUTES`). When a job still runs then, it removes the drain
   file, the queued jobs start again, and it tries again at its next run, so one long
   job does not hold up the queue. Once the update has been put off for 3 hours
   (`POSTPONE_MAX_HOURS`, counted in `/run/metacheck-auto-update.postponed`), it waits
   up to 75 minutes (`DRAIN_MAX_MINUTES`) and then updates anyway. 75 minutes is more
   than a job with a code run or a crate may take (70), but less than a job with
   `database=true` may take (150): such a job, if it is still running then, is
   stopped by the update and fails with "The service restarted while the job was
   running.";
2. **stops the web interface**, so no job starts during the install;
3. **installs** with the playbook's own scripts (`install-metacheck.R`,
   `install-modules.R`, `fetch-api-helpers.sh`). When the install of metacheck fails,
   R keeps the previous version, and the script writes
   `/var/lib/metacheck-watch/update-failed` (since when, the version that could not
   be installed, and the install's last error lines), which the server watch posts on
   Discord; an install that works removes the file again;
4. **starts the web interface again**, restarts Shiny Server when metacheck changed
   (its R processes keep the old version loaded), and checks that the web interface
   answers.

The drain file is removed however the script ends. The script and the playbook never
install at the same time: the script holds `/run/metacheck-auto-update.lock` while it
runs and skips a turn when the lock is taken, and the playbook takes that lock through
`metacheck-playbook-hold` (see [5](#metacheckyml-step-by-step)). A playbook run that
stops early leaves the helper holding the lock for at most an hour.

Every commit on `metacheck_ref` goes live this way, also an unfinished one: a merge
into metacheck's `dev` is a release to the server. To install only releases, set
`metacheck_ref` to a tag. The script changes nothing else: the web interface, the
website and the app of this repository change only when the playbook runs.

Before building metacheck, `install-metacheck.R` reads metacheck's `DESCRIPTION` on
GitHub and installs from CRAN (r2u's packages) the packages it needs (Depends,
Imports) that are missing or older than it asks for, and the suggested ones (Suggests)
that are installed but older than it asks for, such as `archive >= 1.1.14` for
ResearchBox's compact archives. The build itself installs no dependencies. It installs
through git (`remotes::install_git()`), not through GitHub's API, which allows 60
requests an hour without a key and has answered with error pages for hours.

```
tail -n 30 /var/log/metacheck/auto-update.log            # what it did
systemctl list-timers metacheck-auto-update.timer        # when it runs next
sudo metacheck-auto-update --force                       # install now, without waiting for jobs
sudo systemctl disable --now metacheck-auto-update.timer # switch it off until the next playbook run
```

### Updating this repository's code on the server by hand

A change to this repository reaches the server when the playbook runs on it. On the
workspace, as the user who cloned the repository and made `~/ansible-env` (see
[Running a playbook by hand](#running-a-playbook-by-hand)):

```
cd ~/surf-research-cloud && git pull
sudo ~/ansible-env/bin/ansible-playbook --connection=local -i localhost, -b metacheck.yml 2>&1 | tee ~/playbook.log
```

No parameters are needed: the playbook uses those kept in
`/etc/metacheck-settings.json`. When a file of the web interface, its service,
metacheck or `.Renviron` changed, the playbook restarts `metacheck-api`, and every job
that is running then fails ("The service restarted while the job was running."); queued
jobs keep their place and start after the restart. To let running jobs finish first,
drain the web interface by hand before the run, and end the drain afterwards (the
playbook neither makes nor removes the drain file):

```
sudo touch /run/metacheck-api.drain                 # no queued job starts from now on
curl -s http://127.0.0.1:2005/health                 # wait until "jobs_running":0 ("draining":true)
cd ~/surf-research-cloud && git pull
sudo ~/ansible-env/bin/ansible-playbook --connection=local -i localhost, -b metacheck.yml 2>&1 | tee ~/playbook.log
sudo rm -f /run/metacheck-api.drain                 # the queued jobs start
```

The automatic update removes the drain file when it ends, so check that
`/api/health` still says `"draining":true` while you wait. The file is in `/run`,
which is emptied at every boot, so a restart never leaves the web interface drained.
Compare the summary at the end of `~/playbook.log` with the previous run's.

### Before a metacheck change reaches the server

The guard (`files/metacheck/metacheck-sandbox`) refuses every Docker option it does
not know, and the server installs metacheck's `dev` within 15 minutes. A change to
metacheck's Docker code that the guard does not know therefore stops every code run
on the server, without an error anyone sees (see [22](#22-learningsmd)). So:

1. The full tests of metacheck pass on GitHub (`full-tests.yaml`).
2. `tests/guard/run.sh /path/to/metacheck` passes, with every command of the new
   version let through.
3. If the guard or the worker had to change: install them on the server first (a
   playbook run), then merge metacheck into `dev`.
4. After the server installed it, send one small repository with R and Python code to
   `http://127.0.0.1:2005/jobs` (`kind=repocheck`) on the server, and check that
   `journalctl -t metacheck-sandbox` shows no `refused`.

---

<a id="7-the-web-interface"></a>

## The web interface: a report from any programming language

The metacheck component runs a web interface (`api/api.R`, service `metacheck-api`) at
`https://<workspace>/api/`. Send a paper, get the report or the results back; send a
.zip of a data and code folder, or a link to an online repository, and get a report on
it. It follows the same switch as the app: open to anyone while `metacheck-public on`,
behind the SRAM login otherwise. The report sites, the corpus runs, the website and the
check pages all use it.

### Addresses

| Request | Send | Get |
|---|---|---|
| `POST /api/jobs` | a paper or a .zip in the form field `file`, or a link (see the fields below), with `kind` | at once (HTTP 202): the job's status, with `id`, `status_url` and `result_url` |
| `GET /api/jobs/<id>` | | the job's status (see [Status fields](#status-fields)); HTTP 404 for an unknown or deleted job |
| `GET /api/jobs/<id>/result` | | the result once `done` (HTML or JSON); HTTP 409 before that, HTTP 422 with `error` if the job failed |
| `GET /api/jobs/<id>/files` | | for a finished job with `keep_files=true`: `files.zip`; HTTP 404 when there is none |
| `GET /api/jobs/<id>/rocrate` | | for a finished job with `rocrate=true`: `rocrate.zip`; HTTP 404 when there is none |
| `POST /api/report` | a paper (or `psyarxiv`, `paper_url`); `modules`, `report_type`, `crossref`, `run_code` | the HTML report, in the same request (waits for the job) |
| `POST /api/check` | a paper; as `/report`, plus `report`, `paper` | the results as JSON, in the same request |
| `POST /api/convert` | a paper (PDF, Word or XML) or `paper_url`; `crossref` | the paper as bibr JSON (export schema 12.x), in the same request |
| `POST /api/repocheck` | a .zip, or `url`; `modules` (an installed module), `input_source`, `human_participants`, `report_type`, `run_code` | the HTML report, in the same request |
| `GET /api/modules` | | `allowed` (the modules that may be asked for), `default`, `info` (each one's title and description), `installed` (the modules installed on this server) |
| `GET /api/health` | | the server's state (see below) |
| `GET /api/__docs__/` | | interactive documentation in the browser |
| `GET /api/psyarxiv-reports`, `GET /api/psyarxiv-reports/<id>`, `POST /api/psyarxiv-reports/<id>/feedback`, `POST /api/psyarxiv-reports/<id>/delete` | | the PsyArXiv reports prototype (see [15](#psyarxiv-reports-prototype)) |

Every paper or folder becomes a job in one queue, whichever address it was sent to.
`/jobs` answers at once and suits web pages, long papers and programs that send many
papers; `/report`, `/check`, `/convert` and `/repocheck` keep the connection open until
their job is finished (nginx waits up to 30 minutes), so they are one line of code.

`GET /api/health` gives:

| Field | Meaning |
|---|---|
| `status` | `ok` |
| `bibr` | whether bibr answers (asked at most every 10 seconds) |
| `metacheck_version` | the installed metacheck |
| `jobs_running`, `jobs_waiting` | jobs running and queued |
| `draining` | `true` while the drain file exists: queued jobs start only after it is gone |
| `run_code` | whether this server runs code |
| `grobid` | where a PDF goes when bibr cannot convert it: `local`, `remote` or `none` |
| `sandbox` | `docker`, `process` (the metacheck Docker installation) or `none` |
| `local` | `true` in the metacheck Docker installation on someone's own computer |
| `llm` | the power check's model: `ollama` (set up; it may not run), `mistral` (Docker installation only) or `none` |
| `convert_backup` | Docker installation only: `surf` when PDFs go to this SURF server when its GROBID fails, else `none` |
| `key_problems` | the server's keys that were refused or reached their limit, with the message for the visitor (see [13](#api-keys-for-the-data-repositories)) |
| `workers` | jobs at a time |

### Fields of POST /api/jobs

All fields are form fields of a `multipart/form-data` request. Flags are true for
`true`, `1` or `yes`.

| Field | For | Meaning |
|---|---|---|
| `file` | all | the upload: a PDF, Word (`.docx` or `.doc`), XML (such as JATS) or bibr JSON file (at most 50 MB), or a .zip (at most 500 MB) for `repocheck`. Its kind is told from its bytes, not its name |
| `kind` | all | `report` (the HTML report; the default for a paper), `check` (the results as JSON), `convert` (bibr JSON) or `repocheck` (the default for a .zip or `url`) |
| `url` | `repocheck` | instead of a file: a link or DOI of an online repository (GitHub, OSF, Zenodo, 4TU, Dataverse, ...). A bare DOI (`10.5281/zenodo.13136174`) or `doi:10....` becomes `https://doi.org/...`. Only links whose host's addresses are all on the public internet, without a port number |
| `psyarxiv` | `report`, `check` | instead of a file: a PsyArXiv preprint's link, DOI or id; the server fetches its file from PsyArXiv |
| `paper_url` | `report`, `check`, `convert` | instead of a file: a link to the paper's file online (PDF, Word or XML, at most 50 MB), which the server downloads |
| `modules` | `report`, `check` | module names separated by commas, from `allowed` in `GET /api/modules`; default: `power`, `marginal`, `stat_check`, `stat_p_exact`, `stat_p_nonsig`, `stat_effect_size`, `ethics_check` (the modules that need no other online service) |
| `modules` | `repocheck` | instead of the usual repository check: one installed module, such as `tue_datamanager_check` |
| `report` | `check` | `true` to add the HTML report to the JSON result, as `report_html` |
| `paper` | `check` | `true` to add the paper as converted (bibr JSON: full text, sections, references, tables) to the result, as `paper` |
| `report_type` | `report`, `check` with `report`, `repocheck` | `checklist` for metacheck's checklist report (every check sorted by its result: to fix, to improve, to decide by hand, fine; what was found and what to do on separate lines) instead of the full report of a paper or the brief report of a repository. An installed module always gives its own checklist |
| `crossref` | `report`, `check`, `convert` | `true` to complete the reference list at Crossref, which sends the paper's reference list to Crossref (default `false`) |
| `run_code` | `report`, `check` | `true` to also fetch the repositories the paper links to, run their R and Python code in the sandbox and compare its results with the paper (default `false`) |
| `run_code` | `repocheck` | `false` to skip running the code (default `true`); with an installed module, `true` to have the module run the code (default `false`) |
| `keep_files` | `report`, `check` with `run_code` or `rocrate` | `true` to keep the files the checks downloaded and the folders the code ran in, as `files.zip` |
| `rocrate` | `report`, `check` | `true` to describe the files of the paper's repositories in an RO-Crate, as `rocrate.zip`. Without `run_code`, the repositories are downloaded and checked, but their code is not run |
| `rocrate_name` | with `rocrate` | the crate's name, such as the preprint's id (letters, digits, `.`, `_` and `-`, at most 100); default: the name of the uploaded file |
| `database` | `report`, `check` | `true` to store the crate, the files, their code, the result and the report in the Scienceverse Database's folder on pCloud (default `false`; for the database's own corpus runs). Implies `rocrate` and `keep_files` |
| `database_site` | with `database` | the source folder, such as `openmind` (letters, digits and `_`, at most 50); required |
| `database_id` | with `database` | the study's folder (letters, digits, `.`, `_` and `-`, at most 100, not only dots); default: `rocrate_name` |
| `downloaded` | `report`, `check` | a second file: the `files.zip` of an earlier check with `keep_files`; the files in its `downloaded/` folder are used instead of being fetched again. The whole request stays within 500 MB |
| `input_source` | `repocheck` with `tue_datamanager_check` | `zip` when the person chose a .zip (passed on whole, so the module's checks of zipped packages and of extra files such as `__MACOSX` work), `folder` when the browser packed a folder (unpacked first; the default) |
| `human_participants` | `repocheck` with an installed module | `true` or `false` when the sender knows whether people took part or personal data were used; otherwise the module decides |
| `key_github`, `key_osf`, `key_dryad`, `key_researchbox`, `key_gitlab`, `key_openalex` | all | the sender's own key, used for this job only instead of the server's (see [13](#visitors-own-keys)) |
| `source` | all | `website` when sent by the website (for the use counts); anything else counts as `code` |

`scripts/server_corpus.R` in scienceverse-database sends each paper of a corpus as
bibr JSON (written from the corpus with `metacheck::paper_write()`, so the server does
not convert it again), with these fields; for one paper of the Journal of Cognition
the request is:

```
curl -F "file=@joc.3.json;type=application/json" -F kind=check -F report=true \
     -F report_type=checklist -F modules=<the modules the report sites use> \
     -F database=true -F database_site=joc -F database_id=joc.3 -F rocrate_name=joc.3 \
     https://metacheckserve.metacheck.src.surf-hosted.nl/api/jobs
```

It sends no `run_code`, so the repositories are downloaded and described in the
crate, but their code is not run.

### Status fields

`GET /api/jobs/<id>` (and the answer to `POST /api/jobs`) gives these fields; fields
without a value are left out.

| Field | Meaning |
|---|---|
| `id` | the job's id, a random UUID |
| `status` | `queued`, `running`, `done` or `failed` |
| `step` | what the job is doing, such as "running module 3 of 7: stat_check", "Power Analysis Check (step 1 of 7)", "converting the PDF with GROBID", "describing the files in an RO-Crate", "storing the results in the Scienceverse Database" |
| `restarted` | `true` for a job started again after the server ran out of memory |
| `position` | its place in the queue, while `queued` |
| `progress` | 0 to 1, while metacheck reports progress (repository checks, code runs, the modules of a paper) |
| `run_code` | `true` when the job runs code |
| `converter` | what read the paper: `bibr`, `grobid`, `word+grobid` (an old Word file made into a PDF by LibreOffice, then GROBID), `metacheck` (a `.docx` or XML read by metacheck itself), or `surf` (Docker installation only) |
| `created`, `started`, `finished` | times |
| `error` | why the job failed |
| `files` | with `keep_files`: `status` `kept` (with `size`, `left_out`, the number of files not needed to run the checks again that were left out, and `unreadable_left_out` when files the code made unreadable were left out), `none`, `too large` (over 1 GB) or `failed` (with `error`) |
| `files_url` | the address of `files.zip` when kept |
| `rocrate` | with `rocrate`: `status` `kept` (with `size`, `files` (downloaded files described), `files_listed` (files the repositories list), `scales`, `tasks`), `none` (the paper links to no files) or `failed` (with `error`) |
| `rocrate_url` | the address of `rocrate.zip` when kept |
| `database` | with `database`: `status` `stored` (with `files`, the files stored, and `code_error` when `code.jsonl.gz` could not be written), `failed` (with `error`, after three tries) or `skipped` (no pCloud key on the server), each with the `folder` on pCloud |
| `status_url`, `result_url` | full addresses as the client sees them (nginx passes the scheme and the `/api` prefix) |

### The queue, the limits and how long results are kept

- **Workers.** At most `metacheck_api_workers` jobs run at a time (the server runs
  4), each in its own R process (a *worker*, started with callr), so the interface
  keeps answering while they run. The interface looks at the queue every second and
  starts the oldest queued jobs first.
- **Queue.** At most 20 jobs wait; further jobs get HTTP 503 ("The queue is full; try
  again in a few minutes."). New jobs also get HTTP 503 while less than 10 GB is free
  where the jobs are kept.
- **Time limits.**

  | Job | Limit |
  |---|---|
  | a paper (`report`, `check`, `convert`) without `run_code`, `rocrate` or `database`; a repository check without a code run | 30 minutes |
  | a paper with `run_code` or `rocrate`; a repository check that runs code | 70 minutes (60, plus 10 for the report) |
  | a paper with `database` | 150 minutes |

  A job that runs longer is stopped, and fails with "The job took longer than N
  minutes and was stopped. Its last step was: ...". A stopped job returns nothing, so
  the worker keeps its own, shorter limits for each step, so that the report still
  comes back with what did finish (see [8](#time-limits-within-a-job)).
- **Restart after running out of memory.** When a worker's R process ends without a
  crash and without finishing (in practice: the server ran out of memory and Linux
  stopped the process using the most), the job is started again once, after the local
  model is told to unload (which gives its memory back). It keeps its place at the
  front of the queue and the sender's own keys, and its step says "started again: the
  server ran out of memory". Not when R crashed (R's log says "caught segfault",
  "caught illegal operation" or "caught bus error"), not a second time, and not when
  the upload is gone. Otherwise the job fails with a message that says whether R
  crashed or the process ended, with its last step, and asks for a report at
  metacheck's issues.
- **Service restarts.** A job that was running when the web interface restarted fails
  ("The service restarted while the job was running."); queued jobs survive a restart.
  While the interface is not running (an automatic update, a restart), nginx answers
  HTTP 503 with a JSON `error` and `Retry-After: 120` instead of its own "502 Bad
  Gateway" page.
- **Keeping.** Jobs are kept on the storage volume when there is one
  (`<volume>/metacheck-api-jobs`), otherwise in `/var/lib/metacheck-api/jobs`, readable
  by `shiny` only. An upload is deleted as soon as the job has read it, and a folder's
  unpacked files when its check ends. Results, `files.zip` and `rocrate.zip` are deleted
  60 minutes after the job finished (`METACHECK_API_KEEP_MINUTES`). Until then anyone
  with the job's id can fetch them; the id is a random UUID that only the sender knows.
- **Sizes.** PDFs, Word, XML and bibr JSON files at most 50 MB; a .zip at most 500 MB,
  and at most 1000 MB and 20,000 files once unpacked, without paths that point outside
  the folder (the limits of metacheck's repository check app). nginx refuses requests
  over 505 MB with HTTP 413 and a JSON `error`; the interface refuses a paper over 50
  MB or a .zip over 500 MB with HTTP 400 and a JSON `error`. A 480 MB .zip took 43 s to
  upload from a university network.
- **Per-visitor limit while public.** 6 uploads (POST requests) per minute per address,
  and up to 6 more at once; beyond that HTTP 429 with a JSON `error`. Status and result
  requests are not limited.
- **Errors.** A request the interface cannot accept gets HTTP 400 with `{"error": "..."}`
  saying why.
- **Speed.** A new 16-page paper took about 60 s from upload to report; three new papers
  sent together were done after 211 s; a paper bibr has seen before takes about 10 s. A
  small folder check takes about 10 s; a GitHub repository with a Quarto analysis took
  15 s, its code run included.

### Kinds of input

**PDF, Word and XML.** The server tells files apart by their bytes (`.paper_kind()` in
`api/paper_input.R`): `%PDF` is a PDF; a zip archive with `[Content_Types].xml` and
`word/document.xml` is a Word file (`.docx`); any other zip archive is a .zip; a
Microsoft compound file with a `WordDocument` stream is an old Word file (`.doc`; an
Excel or PowerPoint file has none); a file that starts with `<!doctype html` or
`<html` is a web page (read as XML when uploaded); anything else that starts with `<`
(after a byte order mark and white space) is XML; a file that starts with `{` or `[` is
bibr JSON.

- A `.docx` and an XML file are read by metacheck itself (`metacheck::read()`), without
  bibr or GROBID: it reads the document's own structure, and a `.docx`'s references
  from the citation manager's fields (Zotero, Mendeley, EndNote, Word's own sources).
  XML is any format metacheck reads: JATS (a publisher's, PubMed Central's, or Quarto's
  `format: jats`), Elsevier, Wiley and others. With `crossref=true` the reference list
  is matched at Crossref (`metacheck::add_bib_match()`). The converter is `metacheck`,
  and the report has no note about the conversion at its top. For `kind=convert`, and
  for a check with `paper=true`, the paper is written as bibr JSON
  (`metacheck::paper_write(schema_version = "12.0")`).
- An old Word file (`.doc`) goes to bibr, or, without bibr, is made into a PDF by
  LibreOffice (`metacheck_docx_converter = local`) for GROBID.
- bibr JSON is read as it is.

Tested with the worker run locally: an APA article in JATS (595 text rows, 78
references, all 78 matched at Crossref in 37 s), Quarto's JATS test file
(`kind=convert`), and a Word manuscript of 8,172 words (303 text rows, 51 references,
report in 5 s). The upload check recognised a `.docx`, a `.doc`, XML with and without a
byte order mark, a PDF and bibr JSON, and refused plain text and an Excel compound file.

**A paper from a link** (`paper_url`).

- `api.R` (`.check_paper_url()`) accepts only an http or https link (https is added
  when neither is given), at most 500 characters, to a host whose addresses are all on
  the public internet (`.public_ips()`), and names the job after the file name in the
  link (`.link_name()`: `https://example.org/files/my-paper.pdf?dl=1` gives `my-paper`).
- The worker (`.fetch_paper_link()`) downloads the file, at most 50 MB. It checks the
  address again before each request, follows redirects itself (at most 5) and checks
  each new address, and connects to the very address it checked (curl's `resolve`), so
  a link cannot make the server fetch from itself or from SURF's private network, also
  not through a redirect.
- The file's kind is told from its contents, and it then goes on as an upload of that
  kind. A web page (a publisher's page about the paper) is refused with the advice to
  paste the link of the file itself, such as the "Download PDF" link; a .zip is refused
  with the advice to check it as a repository.
- A website that needs a login or refuses automated downloads (HTTP 401 or 403) gives
  an error with the advice to download the file and upload it.

Tested with the worker and the interface's functions run locally: an arXiv PDF and a
PLOS JATS link (through its redirect) were downloaded, and the JATS link gave a full
report; a web page, `127.0.0.1`, `localhost`, `169.254.169.254`, an `ftp://` link, a
missing page (HTTP 404) and a file over the size limit were refused, and no files were
left behind.

**A PsyArXiv preprint** (`psyarxiv`). `api.R` turns the link, DOI
(`10.31234/osf.io/<id>`, with or without `_v<n>`) or id into the bare id
(`.psyarxiv_id()`, 5 to 12 letters and digits); only the id is passed on, so the field
cannot make the server fetch anything else. The worker reads the preprint's record from
PsyArXiv's API (`PSYARXIV_API`, default `https://next.psyarxiv.org/api/v1`) and fetches
its current file from PsyArXiv (or, when PsyArXiv has only that link, from the OSF). A
withdrawn preprint is refused. A PDF is converted as an upload; a Word file (`.docx`,
about one in four new PsyArXiv preprints) is read by metacheck itself; other file types
are refused. PsyArXiv's files send no CORS header (the header that lets a web page on
another site read a file), which is why a web page cannot fetch the PDF itself and the
server does it.

### Converting PDFs

PDFs (and old Word files) are converted by the bibr the component is connected to;
bibr itself stays closed to the internet. When bibr does not answer (the job asks it
first, waiting 5 s) or cannot convert the file, the job converts it with the GROBID
server in `metacheck_grobid_url` (TU/e's by default, or the workspace's own), through
metacheck's own `convert()`. GROBID reads PDFs only, and its conversion is less complete
than bibr's. The report says at its top which one converted the PDF, and the status and
the JSON result give it as `converter`. When GROBID cannot read a PDF because it has no
text layer (a scan saved as images, or a PDF printed with its text as shapes), the job
says so and advises text recognition (OCR). The paper report app (`/metacheck/`) is not
affected: there the visitor chooses the converter.

Crossref: the paper's reference list is sent to Crossref only when a request includes
`crossref=true`; the default is `false`. bibr stores conversions with and without
Crossref separately, so one never stands in for the other. When GROBID converts the
PDF, `crossref=true` has metacheck complete the reference list at Crossref
(`convert(crossref_lookup = TRUE)`, by DOI or by the reference's text); when that
lookup fails, the PDF is converted again without it. In the paper report app, the
"Query CrossRef" box (unticked by default) decides the same. The PsyArXiv reports and
the report sites ask for Crossref: preprints are public, and the reference checks need
it.

### The JSON result of a check

The result of `kind=check` (and `results.json.gz` of a job with `database`) holds:

| Field | Meaning |
|---|---|
| `metacheck_version` | the metacheck that made it |
| `converter` | as in the status; `null` for uploaded bibr JSON |
| `paper_info` | `title`, `doi`, `authors` and `references` as the converter read them |
| `modules` | per module: `module`, `title`, `traffic_light`, `summary_text`, `table`, `summary_table`, `section`, `report`, and, when the module gives them: `checks`, `checklist_section`, `intro` (what metacheck's checklist report reads), `naming_issues`, `useless_files` (`repo_check`'s file tree), `findings` (`data_check`: one row per problem with a file, column or sheet), `careless` (respondents flagged for careless responding), `ownership` (`repo_check`: whose deposit each linked repository is: this paper's, the authors' earlier work, or other people's), `table_not_checked` (the files of deposits that are not this paper's, which the checks leave out), `repo_metadata` (each linked repository's licence, DOI, title and creators; the report sites' crates take the licence from it), `version_pin` (`code_check`: whether the code records its package versions), `per_paper` (`reproducibility_check`'s counts) and, for a later TRACE Research Object (TRO) declaration of a code run (metacheck #404): `run_results` (each script's outcome, `elapsed`, `started_at`, `ended_at`, `exit_status`, without the console output), `modifications` (each change metacheck made to a script, with the script's `sha256_before` and `sha256_after`), `artifacts` (every file's SHA-256 hash, size and type as downloaded, before the first script ran, and the files the scripts made, changed or removed) and `environment` (metacheck's version, the sandbox, the Docker images with their IDs and digests, the `docker run` arguments, the time limits, and whether the network was off) |
| `report_html` | the report, with `report=true` (empty otherwise) |
| `report_timed_out` | `true` when the report was asked for but could not be built in time; the results of the checks are complete |
| `report_build` | how long the report was allowed (`seconds_allowed`) and took (`seconds_taken`), `timed_out`, and, when no report came out, `error` (file paths cut to file names) |
| `downloaded` | with the field `downloaded`: `used` (with the number of `files`), `empty` or `failed` (with `error`) |
| `paper` | with `paper=true`: the paper as bibr JSON |

### keep_files: the downloaded files and the code's folders

With `keep_files=true` (`report` and `check` with `run_code` or `rocrate`), the job also
keeps, as one `files.zip` at `GET /api/jobs/<id>/files`:

- `downloaded/<repository>/...`: the files its checks downloaded from the paper's
  repositories (metacheck's folder of downloads for the job, and its lasting cache when
  a check used it) that are needed to run the checks again, as metacheck's
  `repo_files_to_store()` chooses them (metacheck 0.6.1.13 and later). Left out are
  images, sound, video and documents that the code does not read (readmes and codebooks
  are kept), which come with a repository downloaded as one archive (GitHub, Dryad);
  files a program adds and installed software (`node_modules`); and an archive stored
  twice, whole and unpacked;
- `run/<n>/...`: the files the code made or changed in each folder it ran in, by the
  reproducibility check's own list of them (its `artifacts`, stage `after_run`), without
  the packages installed for the run (`_lib`, `_pylib`, `_pylib2`). The other files there
  are copies of the downloaded files, which held 57 of the 179 GB of the `files.zip`
  containers on pCloud in December 2026. When the check gives no such list (no code
  ran, the check failed), the folders are kept whole.

Links the code made are stored as links, not followed (`zip -y`), so they cannot pull in
files from elsewhere on the server; files the code made unreadable are left out. The
files may be at most 3 GB before zipping and the .zip at most 1 GB (else `too large`),
and zipping may take at most 4 minutes. The report sites store these files on pCloud.

### rocrate: an RO-Crate of the paper's files

An RO-Crate (Research Object Crate) is a folder with a file `ro-crate-metadata.json`
that describes a set of research files in a standard, machine-readable form (JSON-LD).
With `rocrate=true` (`report` and `check`), the job describes the files of the paper's
repositories in such a crate, written by metacheck (`repo_file_metadata()`) from the
results of the checks that have just run, so no file is read a second time. The .zip at
`GET /api/jobs/<id>/rocrate` holds:

- `ro-crate-metadata.json`: every file with its size and hash, the variables of the data
  files, the scales, the experimental tasks found in trial-level data files, the
  licence and the paper;
- `openscales/<code>/<code>.osd`: each scale in the OpenScales format;
- `parts.rds`: the parts the crate was written from; with it, metacheck writes the crate
  again later without the files (`repo_file_metadata(parts = , checks = FALSE)`).

The crate holds the scales, so `codebook_check` then runs with `extract_scales`, also
when it was not asked for (its report stays as it is, and its result is left out of the
job's results when it was not asked for). The scales are reported by the module
`scale_check` when a job asks for it (it shows a result only when the data hold columns
that could be a scale). The crate also asks metacheck for the tasks when the installed
metacheck offers them (`tasks = TRUE`, metacheck 0.6.1.2 and later; an older metacheck
writes the crate without them; `repo_file_metadata()` with `results` needs 0.6.0.1).
Writing the crate never stops a job; zipping it may take 60 s.

Without `run_code=true`, a job with `rocrate` runs the same chain of repository checks
(`repo_check`, `code_check`, `data_check`, `codebook_check`, and `scale_check` when
asked) without `reproducibility_check`: the repositories are downloaded and checked and
the crate is written, but no code runs, and `files.zip` (with `keep_files`) holds only
`downloaded/`. The downloads (up to 3 GB) then go on the sandbox file system too, whose
folder for the job is deleted when the job ends. A job with `rocrate` may take 70
minutes, as one with `run_code`.

### database: storing a study in the Scienceverse Database

With `database=true` (`report` and `check`; off by default; for the Scienceverse
Database's own corpus runs), the job stores what it made on pCloud, in the folder the
database's nightly build reads, in the layout of the report sites' own uploads. Seen
from the server's pCloud key the folder is `/metacheck_downloads/<database_site>/<database_id>/`
(`PCLOUD_ROOT`); in the pCloud account it is
`Applications/metacheck/metacheck_downloads/<database_site>/<database_id>/`. The files,
in the order they are stored:

| File | What it is |
|---|---|
| `results.json.gz` | the job's result as JSON (also for `kind=report`), without the report page |
| `report.html` | the report page, when the job built one (`kind=report`, or `kind=check` with `report=true`) |
| `files.zip` | the downloaded files the checks need (`downloaded/`), and the files the code made (`run/`) when it ran |
| `code.jsonl.gz` | the code files of `downloaded/`, one JSON line per file, written by the database's own `scripts/extract_code.py` (installed beside the web interface; run as `python3 -I extract_code.py --zip files.zip --out code.jsonl.gz --prefix downloaded/`, at most 10 minutes) |
| `parts.rds` | from the crate |
| `openscales/` | from the crate; an earlier `openscales/` folder is first moved to pCloud's trash, because the build reads every scale in it, also scales the new crate no longer has |
| `ro-crate-metadata.json` | stored last, so a folder with a crate always holds a whole study |

`database=true` implies `rocrate=true` and `keep_files=true`, so the code runs only with
`run_code=true`. A file pCloud already has is replaced (pCloud keeps the old one as a
revision). Each file may take 30 minutes to upload (`files.zip` can be 1 GB); the whole
storing is tried three times, 30 seconds apart. The key is sent in the address of each
request to pCloud and never written anywhere; error messages show `<token>` in its
place. The job may take 150 minutes, and its downloads and reading of data files 30
minutes each instead of 15, since deposits with thousands of files took 23 to 93
minutes in the Psychological Science run (metacheck #908) and the crate should describe
them all. Storing never stops a job. It needs the server's pCloud key
(`metacheck_pcloud_token`, `metacheck_pcloud_host`); without it the status says
`skipped`. When `extract_code.py` is missing or fails, everything else is stored and the
status gives `code_error`; the nightly build of scienceverse-database then writes the
missing `code.jsonl.gz` itself (`scripts/pcloud_code.py`).

### downloaded: checking a paper again on the same files

A second file in the form field `downloaded` (`report` and `check`) is the `files.zip` of
an earlier check with `keep_files`. Before the checks run, the files in its
`downloaded/` folder are put in metacheck's folder of downloads for the job, which has the
same layout, so metacheck uses them instead of fetching them from the repositories again;
files that are not in it are fetched as usual, and the `run/` folders are left out. At
most 20,000 files and 3 GB unpacked, only safe paths. With it, a paper is checked again
with a newer metacheck on the same files, without asking the OSF or GitHub for them (the
report sites send it with the paper's stored bibr JSON when they check their papers
again). It never stops a job: the result's `downloaded` says `used`, `empty` or `failed`,
and after `failed` the files are fetched as without it.

### Repository checks (repocheck)

A folder check is the check of metacheck's repository check app
(`inst/app/shiny_app_repocheck`): the playbook takes that app's code from the same
metacheck branch, and the interface uses its .zip checks, its three modules
(`repo_check`, `code_check`, `data_check`) and its brief report with a folded file list,
so both give the same report. With `run_code` (the default where the server runs code),
`reproducibility_check` runs the R and Python code in the sandbox (see
[9](#9-running-code-the-sandbox)).

- The report names the folder after the .zip (or after the one folder the .zip wraps
  everything in), not after its place on the server, and never `modules`: metacheck looks
  for a module in `./modules/` before the installed ones, and the check runs from the
  unpacking folder, so an upload named `modules.zip` could otherwise replace an installed
  module with its own code (the folder is then called `modules_folder`).
- Instead of a .zip, a link (field `url`): the server fetches the public files itself, as
  the repository check app does: files over 100 MB are skipped and at most 500 MB is
  fetched per repository, into the job's own folder. Only links whose host points to
  public internet addresses are accepted (metacheck fetches only from repository
  platforms it knows, but Dataverse and DSpace run on any institution's server). Query
  strings and fragments are cut from the address shown in the report, so view-only
  tokens in a link do not end up in saved reports.

### Installed modules

Modules installed from GitHub (`metacheck_modules`), such as
[`tue_datamanager_check`](https://github.com/Lakens/tue_datamanager_check) (a check of a
data package the way TU/e's data managers do), run on an uploaded .zip or a link
instead of the usual folder check: `POST /api/jobs` with `kind=repocheck`, or
`POST /api/repocheck`, with `modules=tue_datamanager_check`.

- A .zip is unpacked as for a folder check, unless `input_source=zip` is sent for
  `tue_datamanager_check`: then the checked .zip is passed whole.
- A link or bare DOI (checked as for a folder check: public addresses only) is given to
  the module, which lists the repository and downloads only the files its content
  checks need (100 MB per file, 500 MB in all).
- The worker runs that one module, without a language model, and returns the module's
  own checklist report; the module runs the metacheck modules it needs itself. It also
  takes `human_participants`. With `run_code=true` the module runs the code in the
  sandbox, as a repository check does.
- Only the administrator installs modules; a module that is not installed, or more than
  one module, is refused (HTTP 400), and a paper job cannot ask for an installed
  module. `GET /api/modules` lists them under `installed` (read once, when the
  interface starts).

```sh
curl -F kind=repocheck -F modules=tue_datamanager_check -F input_source=zip -F file=@package.zip \
     https://<workspace>/api/jobs
curl -F kind=repocheck -F modules=tue_datamanager_check -F url=10.5281/zenodo.13136174 \
     https://<workspace>/api/jobs
```

### Web pages on other sites

While the web interface is open to anyone (`metacheck-public on`), it lets web pages on
any website, and pages opened from disk, use it (CORS:
`Access-Control-Allow-Origin: *`, also on nginx's own answers about too large files, too
many uploads and a stopped interface). The TU/e data manager check has such a page
(`web/` in its repository), which runs on any website, as a Shiny app or locally. Behind
the SRAM login nothing changes: a page elsewhere cannot log in.

### Examples

All tested; replace the address with your workspace's.

```
curl -F file=@paper.pdf https://<workspace>/api/report -o report.html
curl -F file=@paper.pdf -F modules=power,stat_check https://<workspace>/api/check
curl -F file=@paper.pdf https://<workspace>/api/convert -o paper.json
curl -F file=@my_study.zip https://<workspace>/api/repocheck -o folder_report.html
curl -F url=https://github.com/user/repo https://<workspace>/api/repocheck -o repo_report.html
```

```r
library(httr2)
api <- "https://<workspace>/api"
request(paste0(api, "/report")) |>
  req_body_multipart(file = curl::form_file("paper.pdf")) |>
  req_timeout(1800) |>
  req_perform(path = "report.html")

res <- request(paste0(api, "/check")) |>
  req_body_multipart(file = curl::form_file("paper.pdf"), modules = "power,stat_check") |>
  req_timeout(1800) |> req_perform() |> resp_body_json()
```

```python
import requests
api = "https://<workspace>/api"
with open("paper.pdf", "rb") as f:
    r = requests.post(f"{api}/report", files={"file": f}, timeout=1800)
open("report.html", "wb").write(r.content)
```

```powershell
# Windows PowerShell 5.1 and PowerShell 7
Add-Type -AssemblyName System.Net.Http
$client = New-Object System.Net.Http.HttpClient
$client.Timeout = [TimeSpan]::FromMinutes(30)
$form = New-Object System.Net.Http.MultipartFormDataContent
$file = New-Object System.Net.Http.ByteArrayContent(,[System.IO.File]::ReadAllBytes("C:\papers\paper.pdf"))
$file.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse("application/pdf")
$disp = New-Object System.Net.Http.Headers.ContentDispositionHeaderValue("form-data")
$disp.Name = '"file"'; $disp.FileName = '"paper.pdf"'
$file.Headers.ContentDisposition = $disp
$form.Add($file)
$r = $client.PostAsync("https://<workspace>/api/report", $form).Result
[System.IO.File]::WriteAllBytes("C:\papers\report.html", $r.Content.ReadAsByteArrayAsync().Result)
```

(Windows also has `curl.exe`, which takes the curl lines above unchanged.)

With a job, in R and Python:

```r
library(httr2)
api <- "https://<workspace>/api"
job <- request(paste0(api, "/jobs")) |>
  req_body_multipart(file = curl::form_file("paper.pdf"), kind = "report") |>
  req_error(is_error = \(r) FALSE) |> req_perform() |> resp_body_json()
repeat {
  st <- request(job$status_url) |> req_perform() |> resp_body_json()
  message(st$status, ": ", st$step)
  if (st$status %in% c("done", "failed")) break
  Sys.sleep(5)
}
request(job$result_url) |> req_perform(path = "report.html")
```

```python
import time, requests
api = "https://<workspace>/api"
with open("paper.pdf", "rb") as f:
    job = requests.post(f"{api}/jobs", files={"file": f}, data={"kind": "report"}).json()
while (st := requests.get(job["status_url"]).json())["status"] not in ("done", "failed"):
    print(st["status"], st["step"]); time.sleep(5)
open("report.html", "wb").write(requests.get(job["result_url"]).content)
```

### How the interface is built

The interface reuses metacheck's own API helper code (`inst/plumber/utils`, copied from
the same metacheck branch by `fetch-api-helpers.sh`, since it is not part of the
installed package) for running modules and building the report, and metacheck's
repository check app for folder checks. It reads uploads with its own reader
(`.parse_upload()`, with `webutils`), because it needs the bytes, not a temporary file,
to tell the kinds of file apart and apply each one's size limit, and because it reports
a broken upload instead of treating it as no upload. It handles uploads from .NET and
PowerShell, which send the `Content-Type` line of a part before its
`Content-Disposition` line.

`api.R`, `worker.R` and the website also serve the metacheck Docker installation
(scienceverse/metacheck_platform_docker), which runs them on someone's own computer.
Environment variables switch its behaviour on: `METACHECK_LOCAL=true` (texts for "this
computer"; the server's keys are the user's own), `METACHECK_SANDBOX=process` (code runs
as a process inside that container, which is then the boundary),
`METACHECK_CONVERT_BACKUP=surf` (a PDF goes to this SURF server, through
`metacheck::convert_bibr()`, when the installation's external GROBID fails) and
`GROBID_LOCAL_URL`. None of them is set on a SURF workspace.

---

## 8. What a job does, step by step

Each job runs `do_job()` of `api/worker.R` in its own R process, in its own folder:

| File in the job folder | What |
|---|---|
| `job.json` | what to do: kind, modules, input, flags, names |
| `status.json` | status, step, times, error, `converter`, `files`, `rocrate`, `database` (written atomically, since the interface reads it at any time) |
| `input.<kind>` | the upload, or the link or id (deleted once read) |
| `input.downloaded.zip` | the field `downloaded` |
| `progress.txt` | metacheck's progress messages, which the interface shows as the step |
| `worker.log` | the worker's printed output (deleted when the job ends) |
| `result.html` / `result.json` | the result |
| `files.zip`, `rocrate.zip` | with `keep_files`, `rocrate` |

### A paper (report, check, convert)

0. **Keys and limits.** The sender's own keys replace the server's for this job
   (`metacheck::api_keys_use()`); the time limits for downloads and reading data files
   are set (below). The language model is set up (`.setup_llm()`: metacheck's answer
   cache off, the local model through metacheck's OpenAI-compatible "vllm" route, at
   most 200 model calls, `METACHECK_LLM_MAX_TOKENS`, and the models tried first).
1. **Fetching**, when the input is a PsyArXiv id or a link (see
   [Kinds of input](#kinds-of-input)).
2. **Reading the paper**: a `.docx` or XML file with `metacheck::read()`; a PDF or
   `.doc` with bibr, else GROBID (a `.doc` first made into a PDF by LibreOffice); bibr
   JSON as it is. For `kind=convert` the result is written now and the job ends. A file
   without paper text fails with a clear message; a paper without a title gets "(no title
   found in the file)", because a missing title makes metacheck's report lose its layout
   (metacheck #497).
3. **The earlier downloads**, when the job brought `downloaded`.
4. **The checks.** With `run_code` or `rocrate`, everything runs as one chain
   (`metacheck::report_module_run()`), so each check gets the results of the ones before
   it: first the chosen modules, then `repo_check`, `code_check`, `data_check`,
   `codebook_check` (when asked, or with `rocrate` or `scale_check`; it runs after
   `data_check` and `code_check` and uses their results, so the data are read once),
   `scale_check` (when asked) and `reproducibility_check` (with `run_code`), which runs
   the code in the sandbox and compares the statistics it prints with those in the
   paper. The repositories are fetched as for a link (100 MB per file, 500 MB per
   repository). Then the RO-Crate is written (with `rocrate`), and `files.zip` is made
   (with `keep_files`). Without either, the modules run one by one (`module_run()`),
   each shown as "running module i of n"; a module that fails gives a red "Error running
   module" result instead of failing the job.
5. **The report** (`kind=report`, or `check` with `report=true`): built in a child
   process with a time limit (below), with metacheck's full report
   (`render_report_html()`) or the checklist report (`render_checklist_html()`, drawn
   from the results that already ran, with the pandoc that Quarto brings). A line at its
   top says what converted the PDF. A `report` job whose report could not be built fails
   ("The checks finished, but the report was too large to build within 15 minutes. Ask
   for the results as JSON (kind = check) instead."); a `check` job keeps its results
   and says `report_timed_out`.
6. **The result**: `result.html` for `report`, `result.json` for `check` (and the same
   JSON for a `report` with `database`).
7. **Storing on pCloud**, with `database`, before the job is marked done, so its status
   says what was stored.

When anything fails, the job's inputs and unpacked files are deleted and the status
gets `failed` with the error.

Running a paper's code with the checks of column 1 of the website (or `run_code=true`)
can take ten minutes or more, mostly for listing OSF projects. Tested on two PLOS ONE
papers with OSF repositories: their code was fetched and run; scripts failed on a
package missing from the image (`preregr`) and on values the authors had blanked out.

### A repository check (repocheck)

1. The link is normalised and fetched, or the .zip is checked, unpacked into `repo/`
   (named after the upload) and deleted; for `tue_datamanager_check` with
   `input_source=zip`, a copy of the .zip is staged instead.
2. With an installed module: that module runs, without a language model, and writes its
   checklist report.
3. Otherwise: `repo_check`, `code_check`, `data_check`, and with `run_code`
   `reproducibility_check`, with progress; the brief report, or the checklist report
   with `report_type=checklist`.
4. The unpacked files, the cache and the progress file are deleted.

### Time limits within a job

| Limit | Value | Where |
|---|---|---|
| the whole job | 30, 70 or 150 minutes (see [the queue](#the-queue-the-limits-and-how-long-results-are-kept)) | `api.R`, `.job_timeout()` |
| downloading the files of one repository, and reading the data files of one paper (metacheck's options `metacheck.max_download_time`, `metacheck.max_read_time`) | a fifth of the job's limit, at most 15 minutes: 6 minutes without a code run, 14 with; 30 minutes for a job with `database`. The checks then go on with the files they have, and the report names the files left out | `worker.R`, `.check_minutes()` |
| one script | 5 minutes | `timeout = 300` |
| all scripts together (`reproducibility_check`'s `total_timeout`, as a clock time) | done 10 minutes before the job's limit minus its 10-minute margin: 50 minutes after the start for a 70-minute job, 130 for a 150-minute job. Then a running script is stopped and the rest are not started, so the report still comes back with what ran. Copying the repository and installing packages keep to that time too, and when the checks before leave less than 15 minutes, the code is not copied, installed or run at all; the report says so | `worker.R`, `CODE_REPORT_MINUTES`; `api.R`, `JOB_GRACE_MINUTES` |
| building the report | at most 15 minutes, and done 2 minutes before the job's limit; with less than 30 s left, no report is built | `worker.R`, `REPORT_MAX_MINUTES`, `REPORT_MARGIN_MINUTES` |
| zipping `files.zip` / `rocrate.zip` | 4 minutes / 60 s | `KEEP_FILES_ZIP_SECONDS`, `ROCRATE_ZIP_SECONDS` |
| writing `code.jsonl.gz` | 10 minutes | `EXTRACT_CODE_SECONDS` |
| uploading one file to pCloud | 30 minutes | `PCLOUD_UPLOAD_SECONDS` |
| a LibreOffice conversion | 5 minutes | `.word_to_pdf()` |

The interface stops a job only 10 minutes after the limit its code keeps to, because a
job it stops returns nothing, not even the report on what did run.

---

## 9. Running code: the sandbox

A *container* is a program run by Docker in a closed space of its own, from an
*image* (a packed set of files with an operating system and programs). The sandbox is
the arrangement of containers, limits and checks in which papers' and repositories'
code runs on the server.

### How a code run works

The repository check (column 2 of the website, `kind=repocheck`) runs the uploaded R and
Python code with metacheck's reproducibility check
(`reproducibility_check(execute = TRUE, sandbox = "docker")`), unless the request says
`run_code=false`. A paper job runs its repositories' code with `run_code=true`. The report
then shows, per script, whether it ran, failed or ran out of time, with its output.

- **Packages.** Packages the images lack are installed first
  (`install_missing = TRUE`), in a container of their own: the only container with the
  network, running only the guard's own install script, for packages from CRAN (ready
  built, from Posit's package manager; a package CRAN no longer has comes from
  Bioconductor or, built from source, from the CRAN Archive) and PyPI (wheels only).
  Packages from GitHub or other links are not installed. They go into the guard's
  packages folder for the job (`/var/lib/metacheck-sandbox-lib`, on the large disk,
  because the sandbox file system does not allow loading compiled code), which the code
  may also write in (a package can keep data in its own folder, as
  `zipcodeR::download_zip_data()` does). The code itself runs without the network.
- **Operating system libraries.** Some R packages need libraries of the operating system
  that the images lack (tesseract, libgit2, libjq, ...). metacheck asks the image which
  of the Ubuntu packages Posit's list names for them it lacks (a probe without the
  network), and builds an image with them from a Dockerfile of five fixed lines:
  `FROM` an allowed image, `USER root`, `ENV DEBIAN_FRONTEND=noninteractive`,
  `apt-get install` of the missing packages, and `USER 1000:1000`. The packages then
  install and the code runs in that image. The guard builds only that exact Dockerfile,
  with valid Ubuntu package names (at most 100), from an allowed image, under the name
  metacheck gives it (`metacheck_run_` and the first 12 characters of the Dockerfile's
  MD5 hash, so a later job with the same needs finds it built), and labels it
  `metacheck-derived`; the build has the network and root inside it only. The reap timer
  removes such an image 3 hours after it was built when no container uses it.
- **The worker's settings** (`.sandbox_options()` in `api/worker.R`, used by every
  function that runs code): `metacheck.docker_resource_limits` (the job's processors and
  memory), `metacheck.docker_user = "1000:1000"` (the only user the guard accepts) and
  `metacheck.docker_lib_volume = FALSE` (the guard refuses `docker volume` and mounts its
  own folder instead). The worker also sets `Sys.umask("000")`, so the sandbox's user (an
  unused number on the server) can write in the folders metacheck makes for it, inside
  the job's own folder, which only `shiny` and root can reach.

### The images

`metacheck_sandbox_images`:

- `ghcr.io/scienceverse/metacheck_r_large`: about 750 R packages, JAGS, a JDK, the
  geospatial libraries;
- `ghcr.io/scienceverse/metacheck_py_large`: the common data-science packages plus about
  70 more, and torch and tensorflow for processors only. metacheck asks for the small
  Python image (`metacheck_py_small`); the guard serves the large one instead;
- `python:2.7-slim`: the official image for code written for Python 2 (214 MB, no fixes
  since 2020), with its packages in a folder apart from Python 3's.

The playbook downloads them; when it cannot (they need a GitHub login while they are not
public), it says so, and code is not run until they are all present and the playbook has
run again, for example after building them on the workspace from
[metacheck_docker_reproducibility](https://github.com/scienceverse/metacheck_docker_reproducibility)
under the same names (the large R image takes hours to build).

### How the server is protected

`tasks/sandbox.yml` and `files/metacheck/metacheck-sandbox` (the guard):

1. **No direct Docker access.** The `shiny` user, which runs the public website, web
   interface and app, is not in the `docker` group (that would make it equal to root). A
   job finds a `docker` command (`/opt/metacheck-component/sandbox-bin/docker`, first on
   its `PATH`) that calls `/usr/local/sbin/metacheck-sandbox --job <job id> docker ...`
   through one sudo rule. The guard accepts only:
   - `docker info`;
   - `docker stop --time N repro_...` of a container of the same job;
   - `docker run` exactly as metacheck builds it: `--rm`, `--read-only`,
     `--network none`, a `/tmp` of 2 GB, a name `repro_...`, a process limit, a working
     folder; one of the allowed images (or one the guard built); `Rscript` or `python` on
     a file in `/sandbox`; mounts only of the job's own sandbox folder at `/sandbox` and
     the guard's packages folders at `/rlib` and `/pylib`; only the environment variables
     metacheck sets (`PWD`, `PYTHONPATH`, `HOME=/tmp`, `JAVA_TOOL_OPTIONS`,
     `NUMBA_CACHE_DIR`, `MPLCONFIGDIR`, `XDG_CACHE_HOME`, `MPLBACKEND=Agg`,
     `QT_QPA_PLATFORM=offscreen`, each with a fixed rule for its value);
   - metacheck's install request (`Rscript /sandbox/install.R`, `sh /sandbox/install.sh`),
     replaced by the guard's own install script for the checked CRAN and PyPI names;
   - the probe, build, `image inspect` and `rmi -f` of an image with operating system
     libraries (above), only for images the guard built.

   It refuses every other option, image, mount or command, rebuilds the command from the
   checked parts, replaces the limits metacheck asks for with its own, and logs every
   decision (`journalctl -t metacheck-sandbox`).
2. **Locked-down containers.** No network (`--network none`; `--pull never`, so no images
   are downloaded while code runs), a read-only system, all capabilities dropped, no new
   privileges, user 1000:1000, at most 512 processes, the job's processors and memory
   without swap (4 processors and 16 GB by default; see
   [12](#12-smaller-workspaces-and-workspaces-without-a-gpu)), files of at most 10 GB, no
   core dumps, and a `/tmp` of 2 GB. Programs may run from `/tmp` when metacheck asks
   (`/tmp:exec`), because code compiled while a script runs (rstan's models,
   `Rcpp::sourceCpp()`, TMB) is loaded from there; the code can already run any machine
   code through R or Python, so this lets in nothing new. The only writable mounts are the
   job's own sandbox and packages folders. The one exception is the install container: it
   has the network and may write into the job's packages folder (with a `/tmp` of 4 GB),
   but it runs only the guard's own install script, with names the guard has checked,
   never a file the job wrote.
3. **User remapping.** Docker runs with `userns-remap`: users inside a container, root
   included, are unused numbers on the host, never a host account. No new privileges, no
   communication between containers (`icc: false`), AppArmor and seccomp profiles on.
4. **A separate, size-limited disk.** Each job's folder lies on its own 60 GB file system
   (`/srv/metacheck-sandbox`, a file on the volume mounted as a disk), mounted without
   device files, privilege changes or program execution (`nodev`, `nosuid`, `noexec`), so
   code that fills it cannot fill anything else. The job's R temporary folder (`TMPDIR`)
   is there too.
5. **Cleanup.** When a job ends or is stopped, the interface runs
   `metacheck-sandbox cleanup <job>`, which stops the job's containers and deletes its
   sandbox and packages folders. Every 5 minutes, `metacheck-sandbox reap` stops any
   sandbox container running longer than 45 minutes, deletes sandbox folders, packages
   folders, install scripts and Dockerfiles of finished jobs older than 3 hours, and
   removes built images older than 3 hours.
6. **Limits only root can change.** The guard reads `/etc/metacheck-sandbox.conf`
   (`cpus=`, `memory_mb=`) only when root owns it and nobody else can write it, so a job
   cannot raise its own limits.

The sandbox is not set up on a workspace that also runs bibr (bibr's containers need
other Docker settings); `metacheck_run_code = false` switches it off. `GET /api/health`
says whether this server runs code (`run_code`); where it does not, `run_code=true` is
ignored.

---

## 10. Language models

### Which checks use the language model

Three checks use the language model on this server for every paper, in the paper report app
and in the web interface: the power check (`power`, `LLM_MODULES`) and the two checks in
`LLM_EXTRA_MODULES`, `stat_p_nonsig` and `ethics_check` (since 28 December 2026; before, the
two used it only for a job that asked with `llm_checks=stat_p_nonsig,ethics_check`, a field
that the preprint sites still send and that is no longer needed). Every other check works by
rules only, also when the model is available. The two were validated with gpt-oss:120b, from which the percentages in their reports come; they use whichever model the job has, as people run metacheck on their own computer with any model. metacheck has one switch for all checks (`llm_use()`), so
`app/llm_modules.R` sets it at the start of every check, through a trace (an instruction
R runs at the start of a function) on metacheck's `module_run()`, which runs every check,
also the ones a module such as `tue_datamanager_check` runs itself: on for the checks in
`LLM_MODULES` when the job has a model, off for the rest. The checks that would otherwise
use it are `codebook_check`, `data_check`, `repo_check`, `psychds_check` and
`reproducibility_check`; on processors only (`ollama-cpu`) the codebook check alone took
most of an hour. Installed modules get no model at all in the web interface, also not for
their own calls (the worker clears the model): `tue_datamanager_check` then checks the
README by its headings and labels and drafts a revised README with `[TO ADD]` placeholders.
To let another check use the model for every paper, add it to `LLM_MODULES`, or to
`LLM_EXTRA_MODULES`.

The power check asks the model one question per paragraph that may describe a power
analysis; the website shows these as "Extracting data (...) 1/2".

### The local model

Ollama (`tasks/ollama.yml`) listens only on the workspace: on Docker's bridge address
`172.17.0.1` when Docker is already installed when this step runs (bibr on the same
workspace, or a repeat run of `metacheck.yml` after the sandbox installed Docker), which
bibr's container reaches as `host.docker.internal` and other workspaces cannot;
otherwise on `127.0.0.1`. It keeps its models on the storage volume when there is one.
Its settings: `OLLAMA_CONTEXT_LENGTH` (16,384), `OLLAMA_KEEP_ALIVE`,
`OLLAMA_MAX_LOADED_MODELS=2`; on processors only, `CPUWeight=50` (half the processor
weight of other programs, so the website and code runs keep theirs) and
`OOMScoreAdjust=1000` (when the workspace runs out of memory, Linux stops the model,
which loads again at its next question, instead of a job's R process).

bibr reaches Ollama through its OpenAI-compatible provider
(`LLM_BASE_URL=http://host.docker.internal:11434/v1`), because only that provider passes
`reasoning_effort`. It is set to `none`: Qwen 3.5's hidden reasoning step made each call
5 to 10 times slower with the same output. `LLM_INSTRUCTOR_MODE=json` is set because
under the strict output format the 4B model returned no author affiliations.
`LLM_TIMEOUT_SECONDS=120` allows for queueing. Ollama's context window is 16,384 tokens:
with the default 4,096, bibr's title step for a real paper (3,602 tokens of input) was cut
off and the paper got no title.

The app and the web interface reach the model through metacheck's OpenAI-compatible
("vllm") route (`metacheck.llm.vllm.base_url = OLLAMA_BASE_URL/v1`), because metacheck's
Ollama route made every structured extraction run out of tokens (metacheck issue
[#494](https://github.com/scienceverse/metacheck/issues/494), fixed in pull request
[#496](https://github.com/scienceverse/metacheck/pull/496)).

### A metacheck workspace that uses the bibr workspace's model

The metacheck workspace needs a GPU only for the power check's model. bibr's workspace
already has that model loaded, so a metacheck workspace on the same private network can
use it and run without a GPU, which halves the GPU-hours of the pair.

- `bibr.yml` (`bibr_share_llm = true`, the default) adds an nginx entrance on the bibr
  workspace's private network address, port 11435
  (`templates/bibr/bibr-llm-share-nginx.conf.j2`). It requires bibr's token and passes on
  only the two OpenAI-compatible requests metacheck makes (`/v1/chat/completions`,
  `/v1/models`); everything else, such as downloading or deleting models, gets HTTP 404.
  Ollama itself still listens only on the workspace.
- `metacheck.yml` with `metacheck_llm = ollama` uses a local model when the workspace has
  a GPU and otherwise the bibr workspace's model (when `metacheck_bibr_url` is an
  address); `metacheck_llm = bibr` always uses the bibr workspace's model.
  `metacheck_llm_model` must be the model bibr serves (`qwen3.5:4b`). The playbook checks
  that the model answers.

Tested: with `metacheck_llm = bibr`, the power check of a PLOS ONE paper took 8 s and gave
the same results as the local model; without the token the entrance answers HTTP 401.

### A model on the processors (ollama-cpu)

`metacheck_llm = ollama-cpu` runs Ollama with `metacheck_llm_model` on the processors. On
a 2-core workspace the power check of a text with three power analyses took 36 to 51 s and
found all three; the model keeps about 4.3 GB of memory while loaded (30 minutes after its
last use with `metacheck_ollama_keep_alive = auto`).

### A model on another server

With `metacheck_llm = url`, the power check (in the app and the web interface) uses the
model of another server, through its OpenAI-compatible address (`/v1/chat/completions`;
vLLM, Ollama, LiteLLM and similar gateways all offer one):

```
metacheck_llm=url
metacheck_llm_url=https://spike-gateway-runai-aiteam.inference.spike.tue.nl/v1
metacheck_llm_api_key=<the key>
metacheck_llm_model=DeepSeek-V41-Flash-1017-FP8
metacheck_llm_name=TU/e's SPIKE-1
metacheck_llm_max_tokens=16000
```

The playbook asks the server for its models (`/v1/models`) and says whether it answers and
lists `metacheck_llm_model`; it goes on either way. The app names the server in its privacy
note and says the paragraphs are sent there. Name only a server you trust with what people
upload.

TU/e's SPIKE-1 answers only on TU/e's network or VPN. From the metacheck workspace on SURF
Research Cloud its gateway does not answer (no connection within 20 s), while other TU/e
servers do. It does answer through the SPIKE relay on TU/e's Shiny server (below), which is
how "Models tried first" uses it.

### Models tried first

With `metacheck_llm_first_url` and `metacheck_llm_first_models`, the power check (in the app
and the web interface) first tries the models of another server, and uses the model of
`metacheck_llm` only when none of them is available:

```
metacheck_llm_first_url=https://shiny.ieis.tue.nl/spike_relay
metacheck_llm_first_models=qwen3-8-27b-fp8,DeepSeek-V41-Flash-1017-FP8
metacheck_llm_first_api_key=<the relay's key>
metacheck_llm_first_name=TU/e's SPIKE-1
```

`app/llm_first.R` does this through a wrapper around metacheck's `module_run()`, so
metacheck itself is not changed:

- When a paper's power check starts, it asks the server for its models (`<url>/models`, at
  most 30 s) and uses the first model of the list that the server lists with the status
  `running`. SPIKE-1 also lists a model that is still loading as running
  (`running: true`, status "initializing (loading onto GPU)"), and that model does not
  answer yet, so only the status `running` counts. A server that gives no status counts
  every model it lists.
- When none is running, the check uses this server's model, and the first model of the
  list is sent a one-word question without waiting for the answer: SPIKE-1 then loads it
  for the next paper (SPIKE-1 unloads a model after 15 to 60 minutes without use). The
  relay answers one request at a time, and SPIKE-1 answers this question only after about
  45 s, so the question carries the header `X-Relay-Wait: no`, on which the relay sends it
  on by itself and answers at once.
- When the check on the first server could not check every paragraph, or failed as a
  whole, it runs again on this server's model.
- Each request to the first server may take at most 60 s, with one retry; SPIKE-1 itself
  ends requests after about 30 s.

metacheck switches the model's thinking off only for Qwen 3 models, so DeepSeek thinks
before it answers: in a test it answered 39 of 40 paragraphs, most in 1 to 5 s, one in
21 s, and one ran out of answer length (which this server's model then checked again).

Each power check writes one line to `/var/lib/metacheck-watch/llm-first.log`
(`METACHECK_LLM_FIRST_LOG`): the time, `app` or `web`, the model (`local` for this
server's) and why, but nothing about the paper. The server watch posts a summary of it to
Discord once a day and keeps the last 30 days. It also reports when the first server does
not answer or offers none of the chosen models (`llm_first`), but not when none of them is
running, which is normal.

### A GPU workspace that is asked first

A GPU workspace of your own that runs only now and then (it is paused when
nobody needs it, because it uses GPU hours while it runs) can be asked before
the models tried first. When it is switched on, the power check runs on its
model; when it is paused, it does not answer, and the check goes on to the
models tried first and then to the model of `metacheck_llm`. Nothing has to be
changed on the metacheck workspace when the GPU workspace is started or paused,
and metacheck never starts it.

On the GPU workspace (Ubuntu with Ollama, attached to the same SRC private
network as the metacheck workspace), once:

```
sudo bash files/gpu/gpu-share-model.sh        # prints the address; the key: sudo cat /etc/metacheck-gpu-share.key
```

This installs nginx, which listens only on the workspace's private network
address (port 11435), asks for a key, and passes on only `/v1/models` and
`/v1/chat/completions` to Ollama. Ollama itself keeps listening on 127.0.0.1
only. On the metacheck workspace, add to the settings and run the playbook:

```
metacheck_llm_gpu_url=http://10.10.10.13:11435/v1
metacheck_llm_gpu_models=gpt-oss:120b-capped
metacheck_llm_gpu_api_key=<the key>
metacheck_llm_gpu_name=SURF's GPU workspace
```

- For each paper with a power check, the GPU workspace is asked for its models
  (at most 5 s, which is how long a paper waits when the workspace is paused);
  the first model of the list that it has is used. A model that is not loaded
  is not asked to load, unlike on the first server.
- A request to that model may take 180 s, with one retry: Ollama loads a model
  that is not in memory at the first request.
- With Ollama, choose a model variant with its own limit on the length of an
  answer (`PARAMETER num_predict`): Ollama's OpenAI-compatible address ignores
  the limit metacheck sends.
- When the check there could not check every paragraph, or failed as a whole, it
  runs again on this server's model (not on the models tried first).
- The log and the daily summary name the checks done on the GPU workspace. That
  it does not answer is not reported as a problem.

Tests: `Rscript tests/test-llm-first.R`.

### Comparing a paper with its preregistration

The module `reg_check` compares a paper with its preregistration through
[RegCheck](https://github.com/JamieCummins/regcheck). `tasks/regcheck.yml` runs the
RegCheck server that comes with metacheck as the service `metacheck-regcheck`. It is not
ready for visitors: it runs only when a job sent to `POST /api/jobs` names `reg_check` in
`modules`, and it is not in the website, the paper report app or `GET /api/modules`
(`UNLISTED_MODULES`, `api/api.R`). There is no key: anyone who knows the name can ask for it.

- The language model is the first of `metacheck_llm_gpu_models`, on the GPU workspace.
  When that workspace is paused, `reg_check` reports that the comparison was not done;
  the other checks go on. The workspace's own model is not used: it reads at most 16,384
  tokens at a time, and a question of RegCheck was 23,000 tokens on average for a paper
  with a long registration.
- The embedding model (`bge-m3`) runs in this workspace's Ollama. No text leaves SURF.
- All comparisons of one job together may take 30 minutes (`REGCHECK_MINUTES`,
  `app/llm_first.R`), and such a job may take 70 minutes instead of 30.
- The judgements are often wrong: of 90 judgements by gpt-oss:120b-capped, 48 were
  correct (graded by an AI model, not by a person). They are passages to read.
- The image is built from the installed metacheck when the playbook runs, so a newer
  RegCheck in metacheck needs a playbook run. The settings, with the GPU workspace's
  key, are in `/etc/metacheck-regcheck.env` (root only).

### The SPIKE relay

`spike_relay/app.R` is the relay through which the SURF workspace reaches TU/e's SPIKE-1.
It is not part of a workspace: it runs as a Shiny app on TU/e's Shiny server
(`shiny-op01.ieis.tue.nl`, folder `ShinyApps/spike_relay/`, address
`https://shiny.ieis.tue.nl/spike_relay`), which SPIKE-1 does answer. It answers on every
address under the app (`https://shiny.ieis.tue.nl/spike_relay/chat/completions` goes to
`<SPIKE_GATEWAY>/chat/completions`), accepts POST, checks the caller's key
(`Authorization: Bearer <RELAY_KEY>`) and passes the request on with the SPIKE-1 key,
returning SPIKE-1's answer unchanged. Nothing is stored or logged. Shiny Server runs one R
process per app, so the relay answers one request at a time.

Its settings go in a `.Renviron` file next to `app.R`, readable only by its owner and the
group `shiny` (`chmod 640`, `chgrp shiny`), never in this repository:

```
RELAY_KEY=<a long random key; the same as metacheck_llm_first_api_key>
SPIKE_API_KEY=<the SPIKE-1 key>
# SPIKE_GATEWAY=<optional; default https://spike-gateway-runai-aiteam.inference.spike.tue.nl/v1>
```

To update it, copy `app.R` into that folder and `touch restart.txt` there. The Shiny server
can be reached only from TU/e's network.

---

## 11. A workspace without bibr

A metacheck workspace can convert PDFs and run the power check without a GPU and without
bibr (the server `metacheckserve` runs this way):

```
metacheck_bibr_url=none
metacheck_grobid_url=local
metacheck_docx_converter=local
metacheck_llm=ollama-cpu
```

- **`metacheck_grobid_url = local`** runs GROBID on the workspace (`tasks/grobid.yml`):
  the image without deep learning models (`grobid/grobid:0.9.1-crf`, about 0.5 GB), in
  Docker as the service `metacheck-grobid`, reachable only from the workspace
  (`127.0.0.1:8070`), with at most 6 GB of memory, half of it for Java's data (with 4 GB
  and three quarters, a long paper made it run out of memory). The web interface converts
  every PDF with it (and says so in the report), and the paper report app offers it first
  ("Use GROBID on this server"). GROBID reads PDFs only, and its conversion is less
  complete than bibr's.
- **`metacheck_docx_converter = local`** runs LibreOffice on the workspace
  (`tasks/docx.yml`): Gotenberg's image with LibreOffice only
  (`gotenberg/gotenberg:8.38.1-libreoffice`, about 0.45 GB), in Docker as the service
  `metacheck-docx`, reachable only from the workspace (`127.0.0.1:3000`), with at most 2
  GB of memory. Without bibr, the web interface sends it an old Word file (`.doc`; a
  `.docx` metacheck reads itself), gives the PDF it returns to GROBID, and says so at the
  top of the report (`converter`: `word+grobid`).
- **`metacheck_llm = ollama-cpu`**: see [10](#a-model-on-the-processors-ollama-cpu).

GROBID and LibreOffice run in Docker, which the playbook installs for the sandbox
(`metacheck_run_code`); without Docker they are skipped with a note.

---

## 12. Smaller workspaces and workspaces without a GPU

What the workspace needs is set by how many jobs run at once and by what the code of one
job may use in the sandbox:

- **`metacheck_api_workers`**: jobs at a time. With `1`, the others wait in the queue (at
  most 20). A new 16-page paper takes about 60 s.
- **`metacheck_sandbox_cpus`** and **`metacheck_sandbox_memory`** (both `auto`): what one
  job's code may use. `auto` gives 4 processors and 16 GB, and less on a small workspace:
  never more processors than it has (Docker refuses a container that asks for more), and
  memory = (the workspace's memory − the reserve) ÷ `metacheck_api_workers`, rounded down
  to a multiple of 256 MB, at most 16 GB and at least 1 GB. The reserve is 4 GB for the
  rest (web interface, app, jobs' R processes, Docker), plus 6 GB for a local GROBID,
  2 GB for LibreOffice and 4.5 GB for a model on the processors. Docker stops code that
  needs more memory. The playbook writes the limits to `/etc/metacheck-sandbox.conf`
  (read by the guard) and to the web interface's service (`METACHECK_SANDBOX_CPUS`,
  `METACHECK_SANDBOX_MEMORY_MB`), and its summary shows them.
- **`metacheck_psyarxiv_reports = 0`** (the default): no hourly PsyArXiv reports, which
  would otherwise keep the queue busy.
- **A model elsewhere**: the bibr workspace's or another server's model; the metacheck
  workspace then needs no GPU.

With all three local services on `4 Core - 32 GB RAM`, a code run gets about 14.7 GB with
one job at a time and about 7.2 GB with two; on `2 Core - 16 GB RAM` only 1 GB, too little
for most code. With the defaults and no local services, 8 or more cores and 32 GB or more
are advisable, since a sandbox container may use 4 cores and 16 GB and two jobs can run at
once. The rest needs little: while a job ran on an 8-core, 64 GB workspace, the web
interface's R process used 0.15 GB, the job's R process 0.6 GB, Shiny Server and Docker
0.2 GB together. The disk needs do not change: the sandbox's 60 GB file system and the
images.

For a workspace without a GPU, use a catalog item like "metacheck server" without the CUDA
component and with processor-only flavours.

---

## 13. Keys and secrets

### Where each secret is kept

| Secret | Kept in | Readable by | Risk when it leaks |
|---|---|---|---|
| bibr's token, the OCR token, the Redis password | `/etc/bibr/api_key`, `ocr_api_key`, `redis_password` | root | anyone on the private network can use bibr (and the shared model) |
| bibr's token, again | `/opt/bibr/.env` (0600), `/opt/bibr-component/nginx/bibr-public.conf` and `/etc/nginx/conf.d/bibr-llm-share.conf` (0600) | root | as above |
| bibr's address and token, on a metacheck workspace | `/home/shiny/.Renviron` | `shiny` | as above |
| the kept parameters (including mail password, cloud model keys, `metacheck_llm_*_api_key`) | `/etc/metacheck-settings.json` | root | the services those keys open |
| the keys of the data repositories, OpenAlex and pCloud | `/etc/metacheck-keys/<VARIABLE>` and `/home/shiny/.Renviron` | root; `shiny` | see below |
| the Discord webhook | `/etc/metacheck-discord-webhook` and `/home/shiny/.Renviron` (`DISCORD_WEBHOOK_URL`) | root; `shiny` | anyone can post to the channel |
| the PsyArXiv reports' delete-link key | `/opt/metacheck-component/psyarxiv-reports.secret` and `.Renviron` (`PSYARXIV_REPORTS_SECRET`) | root; `shiny` | anyone could delete PsyArXiv reports |
| the use counts' day secret | `<usage folder>/.daily-secret` | `shiny` | the day's visitor codes could be traced to addresses |
| the SPIKE relay's keys | `.Renviron` next to `spike_relay/app.R` on TU/e's Shiny server | owner, group `shiny` | use of SPIKE-1 |

Nothing secret is kept in this repository. bibr's tokens are made on the workspace. Keys
given as catalog item or workspace parameters are kept by SRC with those settings, and a
parameter's value appears in plain text in the workspace's "Logs" tab when a component
fails. So pass a key as a parameter only where the workspace logs are not read by others,
or put it in its file on the workspace yourself and run the playbook with `keep`:

```
sudo sh -c 'umask 077; cat > /etc/metacheck-keys/GITHUB_PAT'
```

Every key and the webhook are written to the `shiny` user's `~/.Renviron` by each playbook
run, from their files; a key added to `~/.Renviron` by hand is gone after the next run. With
`none`, the file and the key are removed.

### API keys for the data repositories

metacheck reads the data and code repositories a paper links to. Some need a key, or allow
far more requests with one, and all visitors of this server share its internet address:

| Parameter | Variable | Service | Without a key | With a key |
|---|---|---|---|---|
| `metacheck_dryad_client_id`, `metacheck_dryad_client_secret` | `DRYAD_CLIENT_ID`, `DRYAD_CLIENT_SECRET` | Dryad | files cannot be downloaded | downloads work (100 per hour) |
| `metacheck_researchbox_api_key` | `RESEARCHBOX_API_KEY` | ResearchBox | the web page, which asks for a captcha after a few downloads | its API |
| `metacheck_github_pat` | `GITHUB_PAT` | GitHub | 60 requests per hour | 5,000 per hour |
| `metacheck_osf_pat` | `OSF_PAT` | OSF | 100 requests per hour | 10,000 per day |
| `metacheck_gitlab_pat` | `GITLAB_PAT` | GitLab | 500 per minute (GitLab has announced 60 per hour) | 2,000 per minute |
| `metacheck_openalex_api_key` | `OPENALEX_API_KEY` | OpenAlex | US$0.10 of searches per day | US$1 per day |
| `metacheck_pcloud_token`, `metacheck_pcloud_host` | `PCLOUD_TOKEN`, `PCLOUD_HOST` | pCloud | `database=true` stores nothing (`skipped`) | jobs store studies in the Scienceverse Database |

Zenodo, Figshare, Dataverse and the other repositories gave no gain for public records, so
they get no key here.

**A key gives every visitor what its account can read.** An OSF key needs the
`osf.full_read` scope, which opens its owner's private projects, so use an OSF account that
belongs to no projects; the same holds for GitLab, and for Dryad and ResearchBox accounts
with unpublished datasets. For GitHub, a fine-grained token with "Public repositories"
access and no permissions reads only public repositories. Dryad gives client ids for
services at help@datadryad.org. The pCloud key can write everything in the Scienceverse
Database's folder on pCloud, but it is used only by jobs sent with `database=true`.
When a key must be replaced, the server watch's message says where: make a new one (see
`secrets.md` in the bus_factor repository) and give it to the playbook.

When a key is refused (expired or withdrawn) or reaches its limit, metacheck records that
in `METACHECK_STATE_DIR` (`/var/lib/metacheck-state`), which the app, the web interface's
jobs and the PsyArXiv reports share (see `metacheck::api_key_status()`). Then:

- a refused key is left out, so requests go without a key, and it is tried again after an
  hour;
- the paper report app shows the message (such as "The Dryad key provided by metacheck has
  reached Dryad's limit until 15:00 UTC. Please provide your own Dryad key to continue (you
  can make one at ...)"), and its Options tab has a folded box "Your own API keys
  (optional)";
- `GET /api/health` lists the problems in `key_problems` (`service`, `label`, `message`,
  `url`, `problem` (`rejected` or `limit`), `source`, `until`), and the website then shows
  the message and a field for the visitor's own key;
- the server watch posts the problem on Discord, and also when the GitHub key expires within
  two weeks (GitHub gives the date with each answer; the watch asks `/rate_limit`, which
  does not count towards the limit).

### Visitors' own keys

A visitor's own key (the app's box, the website's field, or the web interface's fields
`key_github`, `key_osf`, `key_dryad`, `key_researchbox`, `key_gitlab`, `key_openalex`) is
used for that visitor's job only. The app passes it to the job's own R process; the web
interface keeps it in memory until the job starts (and while it runs, for a restart after
running out of memory) and never writes it to the job's folder. A job still waiting when the
interface restarts runs with the server's keys. The server's keys stay in place for everyone
else.

---

## 14. Opening the servers to anyone

### A public metacheck app

The website, the paper report app and the web interface can be opened to anyone, without the
SRAM login. On the metacheck workspace (or with `metacheck_public = true`):

```
sudo metacheck-public on       # open:   https://<workspace>/, /metacheck/ and /api/ without login
sudo metacheck-public off      # SRAM login required again
metacheck-public status
```

The component keeps two variants of the nginx file, made from one template, in
`/opt/metacheck-component/nginx/`; the switch copies one to
`/etc/nginx/app-location-conf.d/metacheck.conf`, restores the previous one if nginx rejects
it, and writes `metacheck_public` into `/etc/metacheck-settings.json`, so a later playbook run
keeps the choice. While open, POST requests to the app (uploads, and Shiny's second way of
sending data when its permanent connection fails) are limited to 20 per minute per visitor,
with up to 40 more at once; the web interface to 6 per minute, with up to 6 more; the app
itself runs at most 4 reports at once and makes each session wait 20 s between reports. The
progress page `/metacheck-status` always requires the SRAM login. The search API is always
open.

### A public bibr

A bibr workspace can also be opened to anyone, so people can convert papers and get bibr's
JSON back. It is the same bibr: metacheck workspaces on the private network keep using it.
On the bibr workspace (or with `bibr_public = true`):

```
sudo bibr-public on       # open:   https://<workspace>/docs and /papers/extract
sudo bibr-public off      # closed: SRAM login only (/bibr/docs)
bibr-public status
```

While open:

- **In a browser:** `https://<workspace>/docs` (bibr's API page): open
  `POST /papers/extract`, "Try it out", choose a PDF, "Execute"; the JSON appears below and
  can be downloaded.
- **From a script:** `curl -F file=@paper.pdf https://<workspace>/papers/extract > paper.json`,
  or the job addresses (`/papers/jobs`) for long papers.
- nginx adds bibr's token to every request (replacing any `Authorization` header a visitor
  sends); visitors need none and never see it (the nginx file holding it is readable by root
  only).
- At most 6 uploads per minute per visitor (with up to 10 more at once), answered with HTTP
  429 beyond that; nginx accepts at most 55 MB; bibr itself refuses files over 50 MB and work
  beyond its queue.
- The workspace root goes to the public `/docs` (unless it points to metacheck); the progress
  page and `/bibr/` stay behind the SRAM login.

Before opening it, check SURF Research Cloud's acceptable use policy and who is responsible
for what visitors upload. Public use slows down the metacheck app that uses the same bibr; a
separate public bibr workspace avoids that. Reference lookups at Crossref are made with
`bibr_crossref_email` as contact address.

---

## 15. The websites (site/)

The website is static files served by nginx (`location /site/`; the root is passed to it by
`00-root.conf`), so it needs nothing on the server beyond the web interface. The font is
[Cabin](https://github.com/impallari/Cabin), a humanist sans serif (SIL Open Font License,
`site/fonts/OFL-Cabin.txt`), served from the workspace, so visitors' browsers contact no
other site. The colours are metacheck's logo green and a light grey.

### The main page

The workspace address (`https://<workspace>/`) shows one page in three columns, for the
three things the web interface does:

1. **Run Metacheck on a Paper**: a PDF, Word, XML or bibr JSON file, or a link to the paper's
   file ("Or paste a link to the paper's file", field `paper_url`; a link and a chosen file
   replace each other), in; metacheck's report out, with the default checks ticked and the
   others (which contact other services, such as Reference Accuracy and PubPeer Comments) to
   choose. A box "Also run the code in the paper's repository" (unticked) sends
   `run_code=true`.
2. **Run Metacheck on a Repository**: a folder, chosen or dropped onto the page, a .zip, or a
   link to an online repository (GitHub, OSF, Zenodo, Dataverse, Dryad, ...). The browser
   packs a folder into a .zip ([JSZip](https://stuk.github.io/jszip/), served from the
   workspace) and leaves out `.git`, `.svn` and `.hg` folders and `.DS_Store`, `Thumbs.db`
   and `desktop.ini`; it refuses a folder over 1000 MB or 20,000 files, and a .zip over 500
   MB, before uploading. A box "Also run the R and Python code" (ticked) sends `run_code`.
3. **Convert a Paper with bibr**: a PDF in, bibr's JSON out.

Columns 1 and 2 ask for metacheck's checklist report (`report_type=checklist`): every check
sorted by its result, and for a repository also its file tree, under "Files in the
repository". Scripts that call the web interface without `report_type` get the full report of
a paper and the brief report of a repository.

Columns 1 and 3 have an unticked box "Look up the references at Crossref". Only when it is
ticked does the paper's reference list go to Crossref; with the default settings nothing
leaves the server for the conversion.

While a job runs, the page shows the upload, the place in the queue and each step; the report
then opens in a new tab or can be downloaded. For a paper, each check is shown with its number
("Power Analysis Check (step 1 of 7)") and the bar moves on after each; the power check also
counts its questions to the language model. The other checks take about a second each, so the
page, which asks every 2 seconds, mostly skips them. Every job the page sends carries
`source=website`. When `GET /api/health` says the server runs no code, the code boxes are
switched off; when it lists `key_problems`, the page shows the message and fields for the
visitor's own keys.

Before packing a folder, the page tries every file, because the browser lists some files it
cannot read: on Windows, files whose full path is longer than 260 characters (the browser
lists them as empty, or leaves them out without a word), files OneDrive keeps online only, and
files opened or moved since. The page names such files and says what to do (move the folder to
a short path, keep it on the device, or pack it with 7-Zip).

Tested in Edge (Playwright): a PDF report, a conversion and a folder check at the same time, a
chosen .zip, a wrong file, the list of checks, the layout at 375, 500 and 1400 pixels wide, and
folders with long paths. Not tested: dropping a folder onto the page (the browser's drag and
drop cannot be scripted with real folders).

### Check pages

Three more pages, each at a short address (rewritten by `00-root.conf` to `site/<page>/`, so
they follow the same login or public setting as the website). The main page links to the
ResearchBox and Data Manager pages under "More checks"; the PsyArXiv page is reached at its
address.

| Address | Page | What it sends | Report |
|---|---|---|---|
| `/psyarxiv/` | `site/psyarxiv/` | `kind=report`, `psyarxiv=<id>`, `report_type=checklist`, every module in `allowed` of `GET /api/modules`, `crossref`, `run_code` (both as ticked) | metacheck's checklist report on the paper, after the page's own checks of the PsyArXiv record (open data reachable, preregistration, licence, conflict of interest, ORCID iDs), read in the browser from PsyArXiv's API |
| `/researchbox/` | `site/researchbox/` | `kind=repocheck`, `url=https://researchbox.org/<n>`, `report_type=checklist`, `run_code` (ticked by default) | metacheck's checklist report on the box's data and code |
| `/datamanager/` | `site/datamanager/` | `kind=repocheck`, `modules=tue_datamanager_check`, `input_source`, `human_participants`, `run_code` | the TU/e module's own checklist report |

`site/datamanager/` is a copy of `web/` in
[Lakens/tue_datamanager_check](https://github.com/Lakens/tue_datamanager_check), with
`www/config.js` pointing at this server (`location.origin + "/api"`); copy it again when the
page changes there. The PsyArXiv and ResearchBox pages share `site/check-link.js` (send,
follow, offer the report; a 502, 503 or 504 while the server restarts for an update is
explained and tried again) and `site/check-pages.css`. A page address with `?api=<address>`
uses another server, for testing. Tested in Edge: link parsing, the PsyArXiv record and its
checks, an unknown id, and the layout.

### Texts for the metacheck Docker installation

`site/local.js`, loaded first by every page, hides the texts marked `local-only` and shows
those marked `server-only`, unless `GET /api/health` says `local: true` (the metacheck Docker
installation on someone's own computer). Within the local texts, an element with
`data-when="..."` is shown only when every word matches the installation (`grobid-local` or
`grobid-remote`, `backup-surf` or `backup-none`, `llm-ollama`, `llm-mistral` or `llm-none`).
On the SURF server the server texts are shown.

### PsyArXiv reports (prototype)

The prototype makes metacheck's checklist report on new PsyArXiv preprints in advance, for a
page PsyArXiv could link to. It is switched off by default (`metacheck_psyarxiv_reports: "0"`):
no reports are made, and the timer is stopped.

When switched on, every hour `metacheck-psyarxiv-reports.timer` runs
`api/psyarxiv-reports-generate.R` as the `shiny` user: for each of the
`metacheck_psyarxiv_reports` newest PsyArXiv preprints without a report for its current
version (and not deleted through a delete link), it asks this server's web interface for a
report (`POST /jobs`, `kind=report`, `psyarxiv=<id>`, `report_type=checklist`, every allowed
module, `run_code=true` so the code of the paper's repository runs in the sandbox,
`crossref=true`), one at a time, and keeps it in `<reports folder>/reports/<id>.html` with the
preprint's details in `<id>.json`. Set `bibr_crossref_email` on the bibr server so Crossref
answers at its faster rate.

- **Older preprints.** When none of the newest needs a report, the run makes one for an older
  preprint instead: the newest one without a report, going back
  `metacheck_psyarxiv_reports_back_days` (730, two years) by the date of its current version;
  `0` keeps to the newest. One older preprint per run, so new preprints still come first. The
  script pages back through PsyArXiv's list 100 preprints at a time and keeps the page it got
  to in `<reports folder>/older.json`.
- **Failures.** When the full report fails (for example because a repository is so large that
  the checks do not finish in time), a second try leaves out the repository checks
  (`repo_check`, `code_check`, `data_check`, `codebook_check`) and running the code, and the
  report says so at its top. When that fails too (for example for an old `.doc` file), a page
  saying the automated check failed is stored instead, with both reasons, so that version is
  not tried again; a new version gets a new attempt. `<id>.json` records which of the three it
  was (`outcome`: `full`, `without_repository_checks` or `failed`) and the `errors`. Errors of
  the server itself (the queue is full, the web interface or GROBID is restarting or does not
  answer) leave nothing behind and are tried again at the next run.
- **Discord** gets one message per preprint (which of the three it was, with a link and the
  time it took; reports on older preprints are named as such), and a message when a run could
  not start because PsyArXiv or the web interface did not answer.
- **`PSYARXIV_REPORTS_ONLY`** (preprint ids, separated by commas) makes the script handle only
  those preprints, for testing or to redo one. The script logs to `<reports folder>/generate.log`.
- **`/psyarxiv-reports/`** (`site/psyarxiv-reports/`) lists the reports;
  **`/psyarxiv-reports/?id=<id>`** shows one, under a bar with the preprint's title, version and
  date, the metacheck version, and "If the report contains mistakes, let us know." with two
  links: **Report a mistake by email** (to metacheck.scienceverse@gmail.com) and **Report a
  mistake on GitHub** (a new issue on scienceverse/metacheck), both with the preprint and the
  report's address filled in (`MISTAKE_MAIL` and `MISTAKE_ISSUES` in
  `site/psyarxiv-reports/reports.js`). The report itself is a static file at
  `/psyarxiv-reports-files/<id>.html`.
- **Messages and deleting** (not in use: no mail account is set up, and the page has no form
  for it). The web interface can take a message (`POST /api/psyarxiv-reports/<id>/feedback`,
  fields `message` and `email`, at most 5 an hour per visitor), save it in `feedback/`, post it
  to Discord without the e-mail address, and, with `metacheck_mail_to` and `metacheck_smtp_url`
  set, mail it with the report attached and a red **Delete this report** button. That button
  opens **`/psyarxiv-reports/?delete=<id>&key=<key>`**, which asks for confirmation
  (`POST /api/psyarxiv-reports/<id>/delete`). The key is an HMAC (a keyed SHA-256 hash) of the
  id with the workspace's secret, so only links from those mails can delete. A deleted report
  leaves `deleted/<id>.json` and is not made again. To use it, set the mail settings and bring
  back the form (git history of `site/psyarxiv-reports/`).

| Address | Answer |
|---|---|
| `GET /api/psyarxiv-reports` | the reports, newest first (`id`, `version`, `title`, `authors`, `posted`, `generated`, `metacheck_version`); HTTP 404 when switched off |
| `GET /api/psyarxiv-reports/<id>` | one report's details and `report_url`; with `?key=`, also `key_valid`; HTTP 404 with `deleted` when there is none |
| `POST /api/psyarxiv-reports/<id>/feedback` | HTTP 202, `saved`, `mailed` |
| `POST /api/psyarxiv-reports/<id>/delete` | `deleted`, `id`, `title`; HTTP 403 for a wrong key |

Tested with a local plumber server and the real helpers, addresses and page: list, report view,
unknown id, message saved, wrong and right delete keys, delete and its marker, deleting twice,
the mail (built and checked, with the report attached, not sent), and fetching a Word and a PDF
preprint. Not tested: sending mail through a real mail server, and the timer.

---

## 16. The paper report app (app/)

`app/` is this repository's edition of metacheck's paper report app, the Shiny Server edition
in `inst/app/shiny_app` (the one deployed at TU/e), taken from metacheck `dev` at commit
532a84d (0.3.3.8). It runs at `/metacheck/` under Shiny Server. The header of `app/app.R`
lists what differs:

- **bibr.** "Use bibr on this server", or "Use the bibr server of this research
  collaboration" when bibr is on another workspace, is offered first and chosen in advance.
  The app calls bibr through its own small client (`app/bibr_client.R`), because metacheck's
  bibr route had open bugs ([#489](https://github.com/scienceverse/metacheck/issues/489),
  [#490](https://github.com/scienceverse/metacheck/issues/490),
  [#491](https://github.com/scienceverse/metacheck/issues/491); fixed in
  [#496](https://github.com/scienceverse/metacheck/pull/496)).
- **GROBID on this server.** With a local GROBID, "Use GROBID on this server" is offered
  first.
- **Local model.** "This server (local model)" is offered first, and chosen in advance, for
  the optional LLM power check; with `METACHECK_LLM_NAME` the model is on another server, which
  the app names instead, and with `METACHECK_LLM_SHARED` it is the bibr workspace's. The models
  tried first (`app/llm_first.R`) apply here too.
- **Missing title.** A paper without a title gets "(no title found in the PDF)", because a
  missing title makes metacheck's report lose its whole layout
  ([#497](https://github.com/scienceverse/metacheck/issues/497)).
- **Nothing on disk.** Report jobs switch off metacheck's LLM answer cache.
- **Repository switch.** Unticking "Query Data Repositories" also skips the preregistration
  check, which contacts the OSF ([#495](https://github.com/scienceverse/metacheck/issues/495)).
- **One R process per report** (`app/background_job.R`), so one report does not stop the app
  for other visitors, with step-by-step progress (`app/shiny_progress.R`); at most 4 reports
  at once across all sessions, and 20 s between reports per session.
- **Visitors' own keys** (`app/api_keys.R`), and the notice when a server key ran out.
- **Anonymous use counts** (`shiny_app_usage.csv`, metacheck's `usage_record()`).

These are switched on by environment variables the metacheck component writes for the
`shiny` user (`BIBR_API_URL`, `BIBR_API_KEY`, `BIBR_REMOTE`, `GROBID_LOCAL_URL`,
`OLLAMA_BASE_URL`, `METACHECK_LLM_MODEL`, `METACHECK_LLM_NAME`, `METACHECK_LLM_MAX_TOKENS`,
`METACHECK_LLM_FIRST_*`, `METACHECK_LLM_SHARED`); without them the app behaves like
metacheck's own. To take over later changes from metacheck, compare `inst/app/shiny_app` at
commit 532a84d with its current version and carry the differences over.

Tested on an A10 workspace (`Ubuntu 2204 with CUDA`) with metacheck `dev` 0.3.3.8, bibr
0.7.3, Ollama 0.40.5 and `qwen3.5:4b`:

- both components on one workspace: a report through the app in a browser without a screen
  (6-page paper: 111 s including a fresh bibr extraction with Crossref);
- metacheck using bibr at a network address with its token, as on a private network (the
  workspace's own internal address stood in for a `10.10.10.x` address): bibr refuses
  requests without the token, the app labels and describes the remote bibr, report in 45 s;
- metacheck without bibr and without a local model: the app offers only the GROBID servers
  and the cloud providers, and a report through TU/e's GROBID took 15 s;
- repeat runs, and a reboot.

Not tested: two separate workspaces on a real SRC private network.

---

## 17. The Scienceverse Database search API

With `metacheck_scienceverse_api = true` the metacheck workspace serves the Scienceverse
Database (scienceverse/scienceverse-database) at `https://<workspace>/scienceverse-api/`,
open to anyone, with [Datasette](https://datasette.io) (a program that serves an SQLite
database as web pages and JSON), version 1.0a48 (`tasks/scienceverse_api.yml`, service
`scienceverse-api`, `127.0.0.1:8001`, user `scienceverse-api`, on Python 3.12 from the
deadsnakes archive, which supplies newer Python versions for Ubuntu). The database is one
read-only SQLite file (about 0.5 GB to download, 2 GB unpacked, in `/var/lib/scienceverse-api/`)
with every study, file, variable, scale, code file and reference; the database repository's
`scripts/build_api_db.py` describes its tables.

```
https://<workspace>/scienceverse-api/scienceverse/variables.json?_search=self-esteem&_shape=array
https://<workspace>/scienceverse-api/scienceverse/scales.json?study_id=researchbox-3048
https://<workspace>/scienceverse-api/scienceverse/search_variables.json?q=rosenberg
https://<workspace>/scienceverse-api/scienceverse/-/query.json?sql=select+count(*)+from+variables
```

- Every table page gives JSON with `.json` (`_shape=array` for a plain list of rows),
  searches with `?_search=` where the table has a full-text index (studies, variables,
  scales, works, code_texts), and filters by any column (`?study_id=...`, `?n__gt=100`).
  Pages hold 100 rows; `next_url` gives the next.
- `search_studies`, `search_variables`, `search_scales`, `search_code` and
  `search_references` (`files/scienceverse-api/datasette.yml`) search with `?q=` and add the
  study each result belongs to. `q` is words, phrases in double quotation marks
  (`"strongly agree"`; one without its closing mark runs to the end) and prefixes (`anx*`,
  words that start with `anx`); a result has every word, phrase and prefix; an empty `q`
  finds nothing. A word is letters and digits, so `stroop` also finds `stroop_RT` and
  `naming_stroop` (the rule of the database's indexes since scienceverse-database's issue
  #7; before it, `_` was part of a word).
- Read-only SQL is allowed (`/scienceverse/-/query.json?sql=`); a query is stopped after 5
  seconds, and at most 1000 rows are returned (`"truncated": true` when there are more).
  `_extra=columns` adds the column names to an answer (needed when it has no rows).
  Downloading the whole file is switched off here: it is on the database repository's
  release `api-database`. Answers may be kept by browsers for 10 minutes.
- Only GET requests (and POST and DELETE for MCP, below), 120 a minute per address, with up
  to 60 more at once; more get HTTP 429 in JSON. Any web page may use it
  (`Access-Control-Allow-Origin: *`). While Datasette restarts, nginx answers HTTP 503 in JSON
  with `Retry-After: 60`.
- AI assistants connect to `https://<workspace>/scienceverse-api/-/mcp` (MCP, the Model
  Context Protocol, a standard way for AI assistants to call tools; Streamable HTTP; the
  plugin [datasette-mcp](https://github.com/datasette/datasette-mcp) 0.4), with tools that give
  the tables' schema, run read-only SQL and run the five searches. These requests count
  towards the same limit.

The timer `scienceverse-api-update` looks every two hours whether the release `api-database`
has a new file (made each night by the database's site build).
`/usr/local/sbin/scienceverse-api-update` downloads it only when its checksum file differs
from the one in place, checks there is room (seven times the packed size), and puts it in
place only when its checksum matches, SQLite's `quick_check` finds nothing wrong, its
`schema_version` is the one `datasette.yml`'s queries were written for
(`scienceverse_api_schema`, `1`), and it has studies; then it restarts Datasette (a few
seconds of 503 answers). Otherwise the file in place stays and the command fails, so its log
shows why. The first playbook run downloads the database at once.

```
sudo scienceverse-api-update --force        # download now
journalctl -u scienceverse-api-update       # what it did
journalctl -u scienceverse-api -n 50        # Datasette
```

---

## 18. Watching the server: messages to Discord and the status file

### The server watch

`api/watch.R` runs every 15 minutes (`metacheck-watch.timer`, as the `shiny` user; only with a
Discord webhook). It checks:

| Short name | Problem |
|---|---|
| `web` | the web interface does not answer `/health` |
| `bibr` | bibr does not answer `/ready` |
| `grobid` | GROBID does not answer `/api/isalive` |
| `docx` | LibreOffice does not answer `/health` |
| `llm` | the server's model does not answer `/v1/models` |
| `llm_first` | the server of the models tried first does not answer, or offers none of the chosen models |
| `disk` | less than 15 GB free where the jobs are kept (the web interface refuses new jobs below 10 GB) |
| `update` | metacheck could not be updated (`/var/lib/metacheck-watch/update-failed`) |
| `key_<service>` | a server key was refused or reached its limit |
| `key_github_expiry` | the GitHub key expires within two weeks |

It posts when a problem starts and when it is over, not while it lasts, in plain words for
whoever looks after the server: what stopped working, what that means for visitors, and what
to do. What was wrong at the last check is kept in `/var/lib/metacheck-watch/state.json`.
While the web interface does not answer, the keys' problems are not known and stay as they
were. With models tried first, it also posts once a day from 08:00 Dutch time how many power
checks of the day before used them and how many this server's own model, and why.

### Messages to Discord

With `metacheck_discord_webhook` set to a Discord channel's webhook address (channel settings,
Integrations, Webhooks, New Webhook, Copy Webhook URL), the server posts short messages there
(`api/notify.R`): the server watch's problems, the daily model summary, and the PsyArXiv
reports' messages. A message is cut to 1,900 characters, mentions nobody (no `@everyone`,
whatever a title contains), and a message that cannot be sent is only logged. The address is
kept in `/etc/metacheck-discord-webhook` (root only) and written to the `shiny` user's
`~/.Renviron` as `DISCORD_WEBHOOK_URL`; a later run with the default `keep` keeps it, and
`none` removes it (and stops the watch's timer). Anyone who has the address can post to the
channel.

### The public status file

For a dashboard outside the server (the Uptime Kuma dashboard on the EOSC computer), the
server watch also writes what is wrong now to `/var/lib/metacheck-watch-public/status.json`,
which nginx serves at `/server-status.json` (with the same login as the website; open to
anyone when the app is public):

```
{"checked":"2026-12-18T06:15:00Z","problems":["grobid","disk"]}
```

`problems` holds the short names above, without the messages; `checked` is the time of the
last check (UTC), so a time more than 30 minutes ago means the watch itself has stopped. The
file is written under another name first, so a reader never gets half a file, and does not
exist (HTTP 404) until the watch has run once.

---

## 19. Use counts

Every finished job of the web interface (from the website or from code) adds one line to
`api_usage.csv` in `METACHECK_USAGE_DIR` (`<volume>/metacheck-usage`, or
`/var/lib/metacheck-usage`), with the columns of metacheck's own app counts plus three:
`date, event, reports, modules, status, source, visitor`. `event` is the kind of job
(`report`, `repocheck`, `convert`, `check`), `status` is `done` or `failed`, `source` is
`website` or `code`. No file names, titles or contents are kept.

`visitor` counts unique visitors per day: a 16-character code made from the visitor's
internet address, browser name and a random secret that is replaced every day
(`.daily-secret`, readable by `shiny` only). Within a day the same visitor gets the same
code; once the secret is replaced, a code cannot be traced back to an address. A visitor who
returns on another day counts again, and people sharing one address and browser on one day
count as one. The paper report app writes its own counts (`shiny_app_usage.csv`, metacheck's
`usage_record()`: sessions and reports, no identifier) to the same folder.

```
sudo metacheck-usage           # per month: jobs per tool, succeeded, website/code, visitors
sudo metacheck-usage --daily   # per day
```

---

## 20. Operating and repairing a workspace

### Looking at the state

```
curl -s http://127.0.0.1:2005/health                       # the web interface's own state
curl -s https://<workspace>/server-status.json             # what the watch finds wrong
sudo systemctl status metacheck-api shiny-server docker ollama metacheck-grobid metacheck-docx scienceverse-api
systemctl list-timers 'metacheck-*' 'scienceverse-*'
cat /var/log/metacheck/status.txt                          # install progress
sudo journalctl -u metacheck-api -n 50                     # the web interface
sudo journalctl -t metacheck-sandbox -n 50                 # the guard's decisions ("refused" lines)
tail -n 30 /var/log/metacheck/auto-update.log              # the automatic update
sudo ls -t /var/log/shiny-server/ | head                   # the app's logs
sudo ls -t /data/*/metacheck-api-jobs | head               # recent job folders (status.json, worker.log)
df -h /data/* /srv/metacheck-sandbox                       # free space for jobs and code runs
```

On a bibr workspace:

```
sudo systemctl status bibr-stack ollama docker
cat /var/log/bibr/status.txt
cd /opt/bibr && sudo docker compose --profile serve --profile ocr ps
sudo docker logs --tail 50 bibr-bibr-serve-1
sudo journalctl -u ollama -n 50
TOKEN=$(sudo cat /etc/bibr/api_key)
curl -X POST http://127.0.0.1:8000/papers/extract -H "Authorization: Bearer $TOKEN" -F "file=@paper.pdf"
```

### Common problems

| What you see | Where to look | What to do |
|---|---|---|
| Code runs fail, reports say scripts could not run | `journalctl -t metacheck-sandbox` shows `refused` | a new metacheck sends a Docker option the guard does not know: change the guard, test with `tests/guard/run.sh`, run the playbook (see [6](#before-a-metacheck-change-reaches-the-server)) |
| `run_code: false` in `/api/health` | the playbook's note "Not all sandbox images could be downloaded" | download or build the images, run the playbook again |
| The server checks with an old metacheck | Discord `update` message; `/var/log/metacheck/auto-update.log` | fix the cause (often a new dependency), then `sudo metacheck-auto-update --force` |
| Jobs stay `queued` | `"draining":true` in `/api/health` | an update is waiting for running jobs; or a drain file left by hand: `sudo rm /run/metacheck-api.drain` |
| HTTP 503 "The queue is full" | `jobs_waiting` | wait; or raise `metacheck_api_workers` if the workspace has room |
| HTTP 503 "short of disk space" | `df -h` of the jobs folder | remove what fills it; jobs need 10 GB free |
| HTTP 503 "The server is being updated or restarted" | `systemctl status metacheck-api` | wait two minutes; if it stays, `journalctl -u metacheck-api` |
| Jobs fail with "took longer than N minutes" | the error's "Its last step was" | the step named took too long; very large deposits need `database=true` (150 minutes) or `kind=check` without a report |
| Jobs fail with "The check stopped unexpectedly" | `worker.log` is deleted at the end; the message says whether R crashed | a crash is a fault in metacheck or a package: report it with the files; a stopped process usually means the server ran out of memory |
| The search API answers 503 | `journalctl -u scienceverse-api` | Datasette restarts after a new database; if it stays, `sudo scienceverse-api-update --force` |
| `database` says `skipped` | `/etc/metacheck-keys/PCLOUD_TOKEN` | give `metacheck_pcloud_token` and `metacheck_pcloud_host` and run the playbook |
| `database` gives `code_error` | `/opt/metacheck-component/api/extract_code.py` | run the playbook again (it downloads the script); the nightly build fills in missing `code.jsonl.gz` files meanwhile |

---

## 21. Tests

Run them from the repository's root folder.

```
Rscript tests/test-repocheck-inputs.R
METACHECK_EXTRACT_CODE=/path/to/scienceverse-database/scripts/extract_code.py Rscript tests/test-database.R
Rscript tests/test-llm-first.R
tests/guard/run.sh /path/to/metacheck
```

- **`tests/test-repocheck-inputs.R`** takes functions out of `api/api.R` and `api/worker.R`
  by name (without running the interface) and checks: bare DOIs and `doi:` links become
  `https://doi.org/...`; links with port numbers and private hosts are refused;
  `input_source` accepts only `zip`, `folder` or nothing; query strings and fragments are cut
  from addresses shown in reports; uploads are staged as they should be (a .zip passed whole
  for `tue_datamanager_check` with `input_source=zip`, unpacked otherwise, never into a folder
  called `modules`); and the download and reading time limits. Needs R with `jsonlite`; for
  the staging part also metacheck.
- **`tests/test-database.R`** checks jobs with `database=true`: the fields
  (`.parse_database()`), the time limits (`.job_timeout()`: 30, 70, 70, 150, 150;
  `.check_minutes()`), and the storing on pCloud (`.store_in_database()`), with pCloud's API
  replaced by a stand-in that records each call (the files, their order, the removal of
  `openscales/`, three tries, `skipped` without a key). It needs `python3` and
  scienceverse-database's `scripts/extract_code.py` (with its `--zip` mode), whose path is
  given in `METACHECK_EXTRACT_CODE`; without it, the part that writes `code.jsonl.gz` is
  skipped. Needs R with `jsonlite`, `httr2`, `withr`.
- **`tests/test-llm-first.R`** checks `app/llm_first.R`: the order of the servers (the
  GPU workspace, then the first server), which model is picked, the reason written to
  the log, the settings a pick puts in place, and which checks have the model on (with and
  without `llm_checks`). The servers are replaced by stand-in
  answers (`httr2::with_mocked_responses()`), so no request leaves the computer.
- **`tests/guard/run.sh /path/to/metacheck`** checks that the guard lets through the Docker
  commands a metacheck version sends, with this server's worker settings, and still refuses
  what it must. Needs Docker; on Windows it runs in Git Bash.
  1. `capture.R` loads that metacheck in the R image, with the worker's own settings
     (`.sandbox_options()` taken from `api/worker.R`; it stops when a function of the worker
     runs code without them), and calls its Docker functions (installing R and Python
     packages, running R and Python scripts, one in a folder "Analysis (final)", the probe and
     build of an image with operating system libraries), with a stand-in `docker`
     (`tests/guard/bin/docker`) that records each command.
  2. `replay.py` sends those commands through the guard's checks, as root in a Python image,
     and then changed commands the guard must refuse.
  3. The guard's own Python install script runs with the internet in Python 2.7 and 3: `six`
     is installed, a package PyPI does not have and one from GitHub are not.
  4. The guard's own R install script runs in the R image: `Smisc`, which left CRAN, is
     installed from the CRAN Archive; a package CRAN never had and one from GitHub are not.

  Run it after changing the guard, and before a new metacheck version reaches the server.

---

## 22. learnings.md

`learnings.md` records why the server once ran no code for several days after a metacheck
change, and what follows from it. Its points, as they apply now:

- A merge into metacheck's `dev` is a release to the server (within 15 minutes), while the
  guard and the worker live in this repository and change separately. A change to
  metacheck's Docker code that the guard does not know stops every code run without an error
  anyone sees. Run `tests/guard/run.sh` before such a change is merged.
- Docker Desktop on Windows and macOS lets a container write in every shared folder; on Linux
  a container's user may write only where it is allowed. Test Docker code on Linux, with R
  running as a user other than 1000. The server's guard requires 1000:1000 with user
  remapping, so `api/worker.R` sets `metacheck.docker_user = "1000:1000"` and
  `Sys.umask("000")`.
- A failure can look like success (`download.file()` into a folder it may not write in only
  warns). Reproduce a surprising failure in the same setting before reading the code for a
  cause.
- metacheck's tests must run before code reaches `main` (`full-tests.yaml` runs every test,
  with Docker and Python, on every push to `dev` and every pull request into it).
- New tool versions change what code means (Python 3.14 reads Python 2's `except E, e:` as two
  exception types).
- Tests must not depend on the computer's speed.
- The playbook keeps its parameters (`/etc/metacheck-settings.json`), so a run without them
  leaves the workspace as it is.
- Ansible's check mode does not show what this playbook will do; compare real runs' summaries.
- Read before concluding: a symbolic link always shows mode `0777`; a web-address check that
  times out on a large file does not mean the address is wrong; `exists("cov")` finds R's own
  `stats::cov`.
- The four checks before a metacheck change reaches the server (see
  [6](#before-a-metacheck-change-reaches-the-server)).

---

## 23. Licence

The files in `app/` are derived from metacheck and are therefore under AGPL-3.0.
`site/fonts/` holds Cabin under the SIL Open Font License 1.1 (`OFL-Cabin.txt`), and
`site/vendor/jszip.min.js` (and its copy `site/datamanager/www/jszip.min.js`) is JSZip
3.10.1 under the MIT licence (or GPLv3). No licence has been chosen yet for the other files in
this repository. bibr and metacheck are AGPL-3.0 and are installed from their own
repositories.
