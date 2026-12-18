#!/usr/bin/env bash
# Moonfin AAOS weekly published-release sync. Host-only; no reset/abort/rebase.
# sync/status/conflicts/commit/release/run. Exit: 0 ready/success, 10 current,
# 20 conflict left in progress, 30 source/build failure, 40 upload/push failure.
set -euo pipefail
WS=/mnt/Temp/Hermes_Work
REPO=${MOONFIN_REPO:-$WS/moonfin-aaos}
SIGN=${MOONFIN_SIGN:-$WS/_signing}
BRANCH=${MOONFIN_BRANCH:-aaos-deploy}
UPSTREAM=${MOONFIN_UPSTREAM:-Moonfin-Client/Moonfin-Core}
PKG=com.blazelink.moonfin.aaos
TRACK=automotive:internal
PLAYPY=${MOONFIN_PLAYPY:-/home/lance/.local/play-api-venv/bin/python}
GH=${MOONFIN_GH:-gh}
GIT=(git -c user.name='Lance Moss' -c user.email='3811110+mossyhub@users.noreply.github.com')

cd "$REPO" || { echo "FATAL: repo missing: $REPO"; exit 30; }
[[ $(git branch --show-current) == "$BRANCH" ]] || { echo "FATAL: wrong branch; expected $BRANCH"; exit 30; }

latest_tag() {
  if [[ -n ${MOONFIN_TAG:-} ]]; then printf '%s\n' "$MOONFIN_TAG"; return; fi
  "$GH" release view --repo "$UPSTREAM" --json tagName,isPrerelease,isDraft,publishedAt |
    python3 -c 'import json,sys; d=json.load(sys.stdin); assert d.get("tagName") and not d.get("isPrerelease") and not d.get("isDraft"), "latest public stable release unavailable"; print(d["tagName"])'
}

clean() { [[ -z $(git status --porcelain) ]]; }
merge_active() { git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; }

cmd_sync() {
  clean || { echo 'FATAL: dirty canonical worktree; preserve before sync'; exit 30; }
  if merge_active; then echo 'FATAL: merge already active; resolve before sync'; exit 30; fi
  git fetch origin --quiet || { echo 'FATAL: origin fetch failed'; exit 30; }
  git fetch upstream --tags --quiet || { echo 'FATAL: upstream fetch failed'; exit 30; }
  if git merge-base --is-ancestor HEAD "origin/$BRANCH"; then
    git merge --ff-only "origin/$BRANCH" || exit 30
  elif ! git merge-base --is-ancestor "origin/$BRANCH" HEAD; then
    echo 'FATAL: fork diverged; reconcile without reset'; exit 30
  fi
  local tag; tag=$(latest_tag) || { echo 'FATAL: latest published tag unavailable'; exit 30; }
  git rev-parse "$tag^{commit}" >/dev/null || { echo "FATAL: tag missing: $tag"; exit 30; }
  local behind; behind=$(git rev-list --count HEAD.."$tag")
  echo "latest_tag=$tag behind=$behind"
  if [[ $behind -eq 0 ]]; then
    if [[ $(git rev-list --count "origin/$BRANCH"..HEAD) -gt 0 ]]; then
      echo 'RESULT: unpublished fork commits ready for release'; exit 0
    fi
    echo 'RESULT: current'; exit 10
  fi
  if "${GIT[@]}" merge --no-edit "$tag"; then
    echo "RESULT: merged-clean $(git rev-parse --short HEAD)"; exit 0
  else
    echo 'RESULT: conflict; merge left in progress'
    git diff --name-only --diff-filter=U
    exit 20
  fi
}

cmd_status() {
  local tag=''; tag=$(latest_tag 2>/dev/null) || true
  echo "latest_tag=$tag"
  if [[ -n $tag ]] && git rev-parse "$tag^{commit}" >/dev/null 2>&1; then
    echo "behind_latest=$(git rev-list --count HEAD.."$tag")"
  fi
  echo "merge_in_progress=$(merge_active && echo yes || echo no)"
  echo "unmerged_count=$(git diff --name-only --diff-filter=U | wc -l | tr -d ' ')"
  echo "head=$(git rev-parse HEAD)"
  echo "origin_ahead=$(git rev-list --count "origin/$BRANCH"..HEAD 2>/dev/null || echo unknown)"
}

cmd_commit() {
  if ! merge_active; then echo 'note: no merge in progress'; exit 0; fi
  if [[ -n $(git diff --name-only --diff-filter=U) ]]; then
    echo 'ERROR: unmerged paths remain'; git diff --name-only --diff-filter=U; exit 21
  fi
  if git grep -nE '^(<<<<<<<|=======|>>>>>>>)' -- . >/dev/null 2>&1; then
    echo 'ERROR: conflict markers remain'; git grep -nE '^(<<<<<<<|=======|>>>>>>>)' -- .; exit 21
  fi
  git add -A
  "${GIT[@]}" commit --no-edit -m "Merge published Moonfin upstream release into $BRANCH" || exit 21
  echo "RESULT: committed $(git rev-parse HEAD)"
}

cmd_release() {
  clean || { echo 'FATAL: release requires clean canonical worktree'; exit 30; }
  if merge_active; then echo 'FATAL: release requires no active merge'; exit 30; fi
  local tag version current next hash source receipt
  tag=$(latest_tag) || { echo 'FATAL: latest published tag unavailable'; exit 30; }
  version=$(python3 -c 'import re; from pathlib import Path; s=Path("pubspec.yaml").read_text(); print(re.search(r"^version:\s*([^+\s]+)",s,re.M).group(1))')
  current=$(python3 -c 'import re; from pathlib import Path; s=Path("pubspec.yaml").read_text(); print(re.search(r"^version:\s*[^+\s]+\+(\d+)",s,re.M).group(1))')
  next=$("$PLAYPY" "$SIGN/play-tracks.py" "$PKG" | sed -nE 's/^NEXT_SAFE_VERSIONCODE:[[:space:]]*//p' | tail -1)
  [[ $next =~ ^[0-9]+$ && $current =~ ^[0-9]+$ ]] || { echo 'FATAL: invalid version code'; exit 40; }
  if (( current > next )); then next=$current; fi
  source=$(git rev-parse HEAD)
  receipt="$SIGN/evidence/moonfin-aaos-release-$next.json"
  local tracks; tracks=$("$PLAYPY" "$SIGN/play-tracks.py" "$PKG") || exit 40
  if printf '%s\n' "$tracks" | "$PLAYPY" -c 'import ast,sys; n=sys.argv[1]; rows=sys.stdin.read().splitlines(); sys.exit(0 if any(r.startswith("automotive:internal:") and " status=completed " in r and n in ast.literal_eval(r.split("versionCodes=",1)[1]) for r in rows) else 1)' "$next"; then
    [[ -f $receipt ]] || { echo 'FATAL: exact code already published without matching local receipt'; exit 40; }
    python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["source"]==sys.argv[2] and d["versionCode"]==int(sys.argv[3]), "release receipt mismatch"' "$receipt" "$source" "$next" || exit 40
    echo "RESULT: exact release already completed; publishing source only"
  else
    MOONFIN_VERSION="$version" MOONFIN_VERSION_CODE="$next" MOONFIN_NOTES="Weekly Moonfin sync: $tag" \
      bash tools/build_aaos.sh --upload || { echo 'RESULT: build/upload failed; source not pushed'; exit 30; }
    tracks=$("$PLAYPY" "$SIGN/play-tracks.py" "$PKG") || exit 40
    if ! printf '%s\n' "$tracks" | "$PLAYPY" -c 'import ast,sys; n=sys.argv[1]; rows=sys.stdin.read().splitlines(); assert any(r.startswith("automotive:internal:") and " status=completed " in r and n in ast.literal_eval(r.split("versionCodes=",1)[1]) for r in rows), "exact automotive release unverified"' "$next"; then exit 40; fi
    hash=$(sha256sum build/app/outputs/bundle/aaosRelease/app-aaos-release.aab | cut -d' ' -f1)
    mkdir -p "$SIGN/evidence"
    python3 -c 'import json,sys; d={"package":sys.argv[1],"track":sys.argv[2],"versionCode":int(sys.argv[3]),"versionName":sys.argv[4],"source":sys.argv[5],"sha256":sys.argv[6],"upstreamTag":sys.argv[7]}; open(sys.argv[8],"w").write(json.dumps(d,indent=2)+"\n")' "$PKG" "$TRACK" "$next" "$version" "$source" "$hash" "$tag" "$receipt"
  fi
  git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push origin "$BRANCH" || { echo 'ERROR: release landed but source push failed'; exit 40; }
  [[ $(git ls-remote origin "refs/heads/$BRANCH" | cut -f1) == "$source" ]] || { echo 'ERROR: remote HEAD unverified'; exit 40; }
  echo "RESULT: SUCCESS tag=$tag versionCode=$next track=$TRACK source=$source"
}

case "${1:-run}" in
  sync) cmd_sync ;;
  status) cmd_status ;;
  conflicts) git diff --name-only --diff-filter=U ;;
  commit) cmd_commit ;;
  release) cmd_release ;;
  run) set +e; cmd_sync; rc=$?; set -e; if [[ $rc -eq 0 ]]; then cmd_release; else exit "$rc"; fi ;;
  *) echo 'usage: moonfin_weekly_sync.sh {sync|status|conflicts|commit|release|run}'; exit 2 ;;
esac
