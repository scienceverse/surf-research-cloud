#!/bin/bash
# Managed by the metacheck SURF Research Cloud component.
# Brings the component's own code from GitHub to the server: the web interface
# (api/*.R, with the three files of app/ that it reads), the paper report app
# (app/) and the website (site/), to the places where the playbook puts them.
# Used by metacheck-auto-update, so that a merge in this repository reaches
# the server without a playbook run. Before 28 December 2026 only metacheck
# itself was updated: pull request 70 (the language model for two more
# checks) was merged and the server went on without it.
#
# Not brought: everything else in the repository (services, settings, nginx,
# the playbook, this script and metacheck-auto-update). Those change only
# with a playbook run; the script prints "playbook <hash>", a hash of these
# other files, so that metacheck-auto-update can tell when they changed.
#
# Usage: fetch-component-code.sh <owner/repo> <git ref> <component dir> [app dir]
#        fetch-component-code.sh --restore <component dir> [app dir]
# The files that are replaced are kept in <component dir>/code-backup;
# --restore puts them back and removes the files that were new.
# Prints "installed <commit>" when done.
set -euo pipefail

restore=false
if [ "${1:-}" = "--restore" ]; then restore=true; shift; component_dir=$1; app_dir=${2:-/srv/shiny-server/metacheck}
else repo=$1; ref=$2; component_dir=$3; app_dir=${4:-/srv/shiny-server/metacheck}; fi
backup="$component_dir/code-backup"

# owner of the copied files, as in the playbook; without root (a test) the
# files keep the owner of the person who runs this
owned() { if [ "$(id -u)" = 0 ]; then chown "$1" "$2"; fi; }

place() {   # part of the backup, its folder on the server, owner
  case $1 in
    api) echo "$component_dir/api root:root" ;;
    app) echo "$app_dir shiny:shiny" ;;
    site) echo "$component_dir/site root:root" ;;
  esac
}

if $restore; then
  [ -d "$backup" ] || { echo "no backup in $backup"; exit 1; }
  if [ -f "$backup/new-files" ]; then while IFS= read -r f; do rm -f "$f"; done < "$backup/new-files"; fi
  for part in api app site; do
    [ -d "$backup/$part" ] || continue
    read -r dest own <<< "$(place "$part")"
    (cd "$backup/$part" && find . -type f) | while IFS= read -r f; do
      f=${f#./}; cp -p "$backup/$part/$f" "$dest/$f"; owned "$own" "$dest/$f"
    done
  done
  echo "restored"
  exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git clone -q --depth 1 -b "$ref" "${COMPONENT_URL:-https://github.com/$repo.git}" "$tmp/c"
src="$tmp/c"
sha=$(git -C "$src" rev-parse HEAD)

# nothing is copied unless the main files are there and every R file is
# complete R code
for f in api/api.R api/worker.R app/app.R app/llm_modules.R app/llm_first.R app/bibr_client.R site/index.html; do
  [ -s "$src/$f" ] || { echo "not found in $repo@$ref: $f"; exit 1; }
done
Rscript -e 'for (f in commandArgs(TRUE)) invisible(parse(f))' "$src"/api/*.R "$src"/app/*.R

# the web interface's folder: api/*.R and the files of app/ that it reads
mkdir "$tmp/api"
cp "$src"/api/*.R "$src/app/bibr_client.R" "$src/app/llm_modules.R" "$src/app/llm_first.R" "$tmp/api/"

rm -rf "$backup"; mkdir -p "$backup"
changed=0
put() {   # part, folder with the new files
  local part=$1 from=$2 dest own f
  read -r dest own <<< "$(place "$part")"
  while IFS= read -r f; do
    f=${f#./}
    if [ -e "$dest/$f" ]; then
      cmp -s "$from/$f" "$dest/$f" && continue
      mkdir -p "$backup/$part/$(dirname "$f")"; cp -p "$dest/$f" "$backup/$part/$f"
    else
      echo "$dest/$f" >> "$backup/new-files"
    fi
    mkdir -p "$(dirname "$dest/$f")"; owned "$own" "$(dirname "$dest/$f")"
    cp "$from/$f" "$dest/$f"; chmod 0644 "$dest/$f"; owned "$own" "$dest/$f"
    changed=$((changed + 1))
  done < <(cd "$from" && find . -type f)
}
put api "$tmp/api"
put app "$src/app"
put site "$src/site"

echo "files replaced or added: $changed"
# a hash of the names and contents of all other files, apart from texts and tests
echo "playbook $(git -C "$src" ls-tree -r HEAD | awk -F'\t' '$2 !~ /^(api|app|site|tests|docs)\// && $2 !~ /^[^\/]*\.md$/' | sha1sum | cut -c1-12)"
echo "installed $sha"
