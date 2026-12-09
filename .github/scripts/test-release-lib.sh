#!/usr/bin/env bash
# Local tests for release-lib.sh. Uses stub `curl` and `docker` commands, so it
# needs no network, registry, or Docker daemon. Requires bash, jq, and timeout.
#
#   .github/scripts/test-release-lib.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STUB_DIR="$(mktemp -d "${TMPDIR:-/tmp}/release-lib-test.XXXXXX")" || { echo "cannot create a temporary directory" >&2; exit 1; }
trap 'rm -rf "$STUB_DIR"' EXIT
export STUB_DIR
mkdir -p "$STUB_DIR/bin"

# curl stub: answers like `curl -w "\n%{http_code}"`. It serves
#   $STUB_DIR/openssl.refs.json            for the 3.5.x tag list
#   $STUB_DIR/openssl.release.<X.Y.Z>.json for a release (HTTP 404 if absent)
#   $STUB_DIR/beats.releases.json          for the Beats release list
# The first <name>.failcount calls for a component return HTTP 403, or fail as a
# transport error when <name>.failmode contains "transport".
cat >"$STUB_DIR/bin/curl" <<'EOF'
#!/usr/bin/env bash
url="${!#}"
case "$url" in
  *openssl/openssl/*) name=openssl ;;
  *elastic/beats/releases*) name=beats ;;
  *) exit 6 ;;
esac
calls=$(cat "$STUB_DIR/$name.calls" 2>/dev/null || echo 0)
echo $((calls + 1)) >"$STUB_DIR/$name.calls"
fail=$(cat "$STUB_DIR/$name.failcount" 2>/dev/null || echo 0)
if [ "$calls" -lt "$fail" ]; then
  if [ "$(cat "$STUB_DIR/$name.failmode" 2>/dev/null)" = transport ]; then
    echo "curl: (28) stub timeout" >&2; exit 28
  fi
  printf '{"message":"API rate limit exceeded"}\n403'; exit 0
fi
case "$url" in
  *matching-refs/tags/openssl-3.5.*) file="$STUB_DIR/openssl.refs.json" ;;
  *releases/tags/openssl-*) file="$STUB_DIR/openssl.release.${url##*/openssl-}.json" ;;
  *) file="$STUB_DIR/beats.releases.json" ;;
esac
if [ -f "$file" ]; then cat "$file"; printf '\n200'; else printf '{"message":"Not Found"}\n404'; fi
EOF

# docker stub: `run` prints $STUB_DIR/<entrypoint>-<first arg>.out and exits with
# the matching .rc; `push` prints push.out; `tag` succeeds.
cat >"$STUB_DIR/bin/docker" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  run)
    entry=""; shift
    while [ $# -gt 0 ]; do
      case "$1" in
        --rm) shift ;;
        --entrypoint) entry="$2"; shift 2 ;;
        *) break ;;
      esac
    done
    shift  # image
    key="$entry-$1"
    cat "$STUB_DIR/$key.out" 2>/dev/null
    exit "$(cat "$STUB_DIR/$key.rc" 2>/dev/null || echo 0)"
    ;;
  tag) exit 0 ;;
  push) cat "$STUB_DIR/push.out" 2>/dev/null; exit "$(cat "$STUB_DIR/push.rc" 2>/dev/null || echo 0)" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$STUB_DIR/bin/curl" "$STUB_DIR/bin/docker"
export PATH="$STUB_DIR/bin:$PATH"
export LOOKUP_WAITS="0 0" GITHUB_API_URL="https://stub.invalid" GITHUB_TOKEN="stub"
unset GITHUB_STEP_SUMMARY

# shellcheck source=.github/scripts/release-lib.sh
source "$HERE/release-lib.sh"

pass=0
fail=0
check() { # <description> <expected> <actual>
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL: $1: expected '$2', got '$3'"
  fi
}
status() { "$@" >/dev/null 2>&1; echo $?; }

release_json() { # <version> [draft] [prerelease]
  jq -n --arg t "openssl-$1" --argjson d "${2:-false}" --argjson p "${3:-false}" \
    '{tag_name:$t, draft:$d, prerelease:$p}' >"$STUB_DIR/openssl.release.$1.json"
}
reset_lookup() {
  rm -f "$STUB_DIR"/*.calls "$STUB_DIR"/*.failcount "$STUB_DIR"/*.failmode "$STUB_DIR"/*.json
  jq -n '[
    "refs/tags/openssl-3.5.0-alpha1", "refs/tags/openssl-3.5.0-beta1", "refs/tags/openssl-3.5.0",
    "refs/tags/openssl-3.5.8", "refs/tags/openssl-3.5.9", "refs/tags/openssl-3.5.10"
  ] | map({ref: .})' >"$STUB_DIR/openssl.refs.json"
  release_json 3.5.9
  release_json 3.5.10
  beats_releases v9.4.10 v8.19.26 v9.5.7 v9.5.6
}
beats_releases() { # <tag>... (newest first); a tag ending in :draft or :pre is flagged
  printf '%s\n' "$@" | jq -R '(split(":")) as $p
    | {tag_name:$p[0], draft:($p[1] == "draft"), prerelease:($p[1] == "pre")}' \
    | jq -s . >"$STUB_DIR/beats.releases.json"
}
calls() { cat "$STUB_DIR/$1.calls" 2>/dev/null || echo 0; }

# --- versions ---------------------------------------------------------------
check "valid 3.5.10" 0 "$(status valid_version 3.5.10)"
check "invalid empty" 1 "$(status valid_version '')"
check "invalid prerelease" 1 "$(status valid_version 3.5.0-beta1)"
check "invalid leading v" 1 "$(status valid_version v9.5.7)"
check "invalid leading zero" 1 "$(status valid_version 3.05.1)"
check "openssl must be 3.5" 1 "$(status valid_component_version openssl 3.6.1)"
check "openssl 3.5 ok" 0 "$(status valid_component_version openssl 3.5.1)"
check "beats any series ok" 0 "$(status valid_component_version beats 10.0.0)"
check "cmp numeric newer" newer "$(version_cmp 3.5.10 3.5.9)"
check "cmp older" older "$(version_cmp 9.4.2 9.4.4)"
check "cmp equal" equal "$(version_cmp 9.5.7 9.5.7)"
check "cmp major" older "$(version_cmp 9.9.9 10.0.0)"
check "cmp invalid input" 2 "$(status version_cmp 9.5 9.5.7)"

# --- lookup -----------------------------------------------------------------
reset_lookup
check "openssl picks highest stable 3.5.x (numeric, not 3.5.9)" 3.5.10 "$(lookup_with_retry openssl 2>/dev/null)"
check "openssl needs two requests" 2 "$(calls openssl)"
check "beats picks highest, not newest" 9.5.7 "$(lookup_with_retry beats 2>/dev/null)"

reset_lookup
rm "$STUB_DIR/openssl.release.3.5.10.json"
check "tag without a published release is skipped" 3.5.9 "$(lookup_with_retry openssl 2>/dev/null)"

reset_lookup
release_json 3.5.10 true false
check "draft release is skipped" 3.5.9 "$(lookup_with_retry openssl 2>/dev/null)"
release_json 3.5.10 false true
check "prerelease is skipped" 3.5.9 "$(lookup_with_retry openssl 2>/dev/null)"

reset_lookup
echo 2 >"$STUB_DIR/beats.failcount"
check "transient HTTP failure recovers" 9.5.7 "$(lookup_with_retry beats 2>/dev/null)"
check "transient used three attempts" 3 "$(calls beats)"

reset_lookup
echo 1 >"$STUB_DIR/openssl.failcount"; echo transport >"$STUB_DIR/openssl.failmode"
check "transient transport failure recovers" 3.5.10 "$(lookup_with_retry openssl 2>/dev/null)"

reset_lookup
echo 999 >"$STUB_DIR/openssl.failcount"
check "exhaustion returns failure" 1 "$(status lookup_with_retry openssl)"
check "exhaustion stops after three attempts" 3 "$(calls openssl)"

reset_lookup
echo '{"message":"something else"}' >"$STUB_DIR/openssl.refs.json"
check "non-list body is a failed attempt" 1 "$(status lookup_with_retry openssl)"

reset_lookup
jq -n '[range(100) | {ref: ("refs/tags/openssl-3.5." + tostring)}]' >"$STUB_DIR/openssl.refs.json"
release_json 3.5.99
check "full page of tags is refused (possibly partial list)" 1 "$(status lookup_with_retry openssl)"

reset_lookup
jq -n '[{ref:"refs/tags/openssl-3.5.0-beta1"}]' >"$STUB_DIR/openssl.refs.json"
check "no stable tag is a failed attempt" 1 "$(status lookup_with_retry openssl)"

reset_lookup
beats_releases v9.6.0-rc1 v9.6.0:pre v9.6.0:draft v9.5.7
check "beats skips non-numeric, prerelease, and draft" 9.5.7 "$(lookup_with_retry beats 2>/dev/null)"
beats_releases v9.6.0-rc1 v9.6.0:pre
check "no stable beats release is a failed attempt" 1 "$(status lookup_with_retry beats)"
echo '{"message":"something else"}' >"$STUB_DIR/beats.releases.json"
check "non-list beats body is a failed attempt" 1 "$(status lookup_with_retry beats)"

# --- resolve ----------------------------------------------------------------
reset_lookup
resolve_component openssl 3.5.8 FALLBACK_VERSION_OPENSSL false >/dev/null 2>&1
check "resolve upstream version" 3.5.10 "$RESOLVED_VERSION"
check "resolve upstream source" upstream "$RESOLVED_SOURCE"

reset_lookup
echo 999 >"$STUB_DIR/beats.failcount"
out=$(resolve_component beats 9.4.4 FALLBACK_VERSION_BEATS false 2>/dev/null)
resolve_component beats 9.4.4 FALLBACK_VERSION_BEATS false >/dev/null 2>&1
check "mixed: beats falls back" "9.4.4 fallback" "$RESOLVED_VERSION $RESOLVED_SOURCE"
check "fallback emits warning" 1 "$(grep -c '^::warning title=Fallback version used::beats is using fallback version 9.4.4 from FALLBACK_VERSION_BEATS' <<<"$out")"
resolve_component openssl 3.5.8 FALLBACK_VERSION_OPENSSL false >/dev/null 2>&1
check "mixed: openssl still upstream" "3.5.10 upstream" "$RESOLVED_VERSION $RESOLVED_SOURCE"

summary="$STUB_DIR/summary.md"
GITHUB_STEP_SUMMARY="$summary" resolve_component beats 9.4.4 FALLBACK_VERSION_BEATS false >/dev/null 2>&1
check "fallback writes summary" 1 "$(grep -c 'beats.*9.4.4.*FALLBACK_VERSION_BEATS' "$summary")"

out=$(resolve_component beats "" FALLBACK_VERSION_BEATS false 2>/dev/null); rc=$?
check "missing fallback fails" 1 "$rc"
check "missing fallback names variable" 1 "$(grep -c '^::error.*FALLBACK_VERSION_BEATS' <<<"$out")"
check "invalid fallback fails" 1 "$(status resolve_component beats latest FALLBACK_VERSION_BEATS false)"
check "openssl fallback outside 3.5 fails" 1 "$(status resolve_component openssl 3.6.0 FALLBACK_VERSION_OPENSSL true)"

reset_lookup
resolve_component openssl 3.5.8 FALLBACK_VERSION_OPENSSL true >/dev/null 2>&1
check "drill uses fallback" "3.5.8 fallback" "$RESOLVED_VERSION $RESOLVED_SOURCE"
check "drill makes no upstream call" 0 "$(calls openssl)"
: >"$summary"
out=$(resolve_component openssl 3.5.10 FALLBACK_VERSION_OPENSSL false 2>/dev/null)
check "upstream path emits no warning" 0 "$(grep -c '::warning' <<<"$out")"

# --- probes -----------------------------------------------------------------
reset_probe() {
  rm -f "$STUB_DIR"/*.out "$STUB_DIR"/*.rc
  echo "OpenSSL 3.5.10 1 Jul 2026 (Library: OpenSSL 3.5.10 1 Jul 2026)" >"$STUB_DIR/openssl-version.out"
  echo "filebeat version 9.5.7 (amd64), libbeat 9.5.7 [abc built 2026-11-01]" >"$STUB_DIR/filebeat-version.out"
  echo "metricbeat version 9.5.7 (amd64), libbeat 9.5.7 [abc built 2026-11-01]" >"$STUB_DIR/metricbeat-version.out"
  printf 'Providers:\n  fips\n    name: OpenSSL FIPS Provider\n    version: 3.5.10\n    status: active\n' >"$STUB_DIR/openssl-list.out"
}
reset_probe
probe_image img 2>/dev/null
check "probe reads versions" "3.5.10 9.5.7" "$PROBE_OPENSSL $PROBE_BEATS"
check "fips active" 0 "$(status fips_provider_active img)"

echo "OpenSSL 3.5.10 1 Jul 2026 (Library: OpenSSL 3.5.9 1 May 2026)" >"$STUB_DIR/openssl-version.out"
check "probe rejects exe/library mismatch" 1 "$(status probe_image img)"
reset_probe
echo "metricbeat version 9.5.6 (amd64), libbeat 9.5.6" >"$STUB_DIR/metricbeat-version.out"
check "probe rejects filebeat/metricbeat mismatch" 1 "$(status probe_image img)"
reset_probe
echo "metricbeat version 9.5.7-SNAPSHOT (amd64), libbeat 9.5.7-SNAPSHOT" >"$STUB_DIR/metricbeat-version.out"
check "probe rejects a SNAPSHOT metricbeat next to a stable filebeat" 1 "$(status probe_image img)"
echo "filebeat version 9.5.7-SNAPSHOT (amd64), libbeat 9.5.7-SNAPSHOT" >"$STUB_DIR/filebeat-version.out"
check "probe rejects SNAPSHOT beats" 1 "$(status probe_image img)"
reset_probe
echo 1 >"$STUB_DIR/filebeat-version.rc"
check "probe rejects failing command despite output" 1 "$(status probe_image img)"
reset_probe
echo "garbage" >"$STUB_DIR/openssl-version.out"
check "probe rejects unreadable version" 1 "$(status probe_image img)"

reset_probe
printf 'Providers:\n  default\n    name: OpenSSL Default Provider\n    version: 3.5.10\n    status: active\n' >"$STUB_DIR/openssl-list.out"
check "fips absent (only default active)" 1 "$(status fips_provider_active img)"
printf 'Providers:\n  fips\n    name: OpenSSL FIPS Provider\n    status: inactive\n  default\n    name: OpenSSL Default Provider\n    status: active\n' >"$STUB_DIR/openssl-list.out"
check "fips present but inactive" 1 "$(status fips_provider_active img)"
reset_probe
echo 1 >"$STUB_DIR/openssl-list.rc"
check "fips check fails when command fails" 1 "$(status fips_provider_active img)"

# --- guard ------------------------------------------------------------------
check "guard passes equal" 0 "$(status check_not_older ECR OpenSSL 3.5.10 3.5.10)"
check "guard passes newer (numeric)" 0 "$(status check_not_older ECR OpenSSL 3.5.10 3.5.9)"
check "guard blocks older" 1 "$(status check_not_older GHCR Beats 9.4.4 9.5.7)"
out=$(check_not_older GHCR Beats 9.4.4 9.5.7)
check "guard error names registry, component, versions" 1 "$(grep -c '^::error.*Beats 9.4.4 .* Beats 9.5.7 .* GHCR' <<<"$out")"
check "guard blocks uncomparable" 1 "$(status check_not_older ECR Beats 9.4.4 '')"

# --- push -------------------------------------------------------------------
reset_probe
digest="sha256:$(printf 'a%.0s' $(seq 64))"
printf 'The push refers to repository [x]\nlatest: digest: %s size: 1234\n' "$digest" >"$STUB_DIR/push.out"
check "push returns digest" "$digest" "$(push_and_digest img repo:latest 2>/dev/null)"
echo "no digest here" >"$STUB_DIR/push.out"
check "push without digest fails" 1 "$(status push_and_digest img repo:latest)"
echo 1 >"$STUB_DIR/push.rc"
check "failed push fails" 1 "$(status push_and_digest img repo:latest)"

# --- fallback update --------------------------------------------------------
check "update: absent -> set" set "$(fallback_update_action beats false '' 9.5.7)"
check "update: empty -> set" set "$(fallback_update_action beats true '' 9.5.7)"
check "update: older -> set" set "$(fallback_update_action openssl true 3.5.9 3.5.10)"
check "update: equal -> keep" keep "$(fallback_update_action beats true 9.5.7 9.5.7)"
check "update: newer stored -> keep" keep "$(fallback_update_action beats true 9.6.0 9.5.7)"
check "update: invalid stored -> invalid" invalid "$(fallback_update_action beats true latest 9.5.7)"
check "update: openssl stored outside 3.5 -> invalid" invalid "$(fallback_update_action openssl true 3.4.9 3.5.10)"

echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
