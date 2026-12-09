#!/usr/bin/env bash
# Shared helpers for .github/workflows/build.yml (IGDD-3801).
#
# Source this file; it only defines functions. The build, publish, and fallback
# update steps all use the same helpers so they cannot disagree about what a valid
# version is, how two versions compare, or how an image's versions are read.
#
# Test locally with: .github/scripts/test-release-lib.sh

# RESOLVED_*, PROBE_* and GH_API_* are results read by the caller.
# shellcheck disable=SC2034

RELEASE_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

# ---------------------------------------------------------------- versions ---

# valid_version <version>
# True for a plain numeric X.Y.Z release version with no leading zeros.
valid_version() {
  [[ "${1:-}" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]
}

# valid_component_version <openssl|beats> <version>
# OpenSSL must additionally be in the 3.5 series.
valid_component_version() {
  valid_version "${2:-}" || return 1
  if [ "$1" = openssl ]; then
    [[ "$2" == 3.5.* ]] || return 1
  fi
  return 0
}

# version_cmp <a> <b>
# Prints "older", "equal", or "newer" (a relative to b). Numeric per part, so
# 3.5.10 is newer than 3.5.9. Returns 2 if either input is not a valid version.
version_cmp() {
  local lowest
  valid_version "${1:-}" && valid_version "${2:-}" || return 2
  if [ "$1" = "$2" ]; then
    echo equal
    return 0
  fi
  lowest=$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)
  if [ "$lowest" = "$1" ]; then echo older; else echo newer; fi
}

# ------------------------------------------------------------------ lookup ---

# _gh_api_request <url>
# One authenticated GET against the GitHub API. Sets GH_API_STATUS (HTTP status)
# and GH_API_BODY. Returns 1 only on a transport failure or timeout; callers
# decide what each HTTP status means.
_gh_api_request() {
  local out args=(-sS --max-time "${LOOKUP_ATTEMPT_SECONDS:-10}" -H "Accept: application/vnd.github+json" -w '\n%{http_code}')
  GH_API_STATUS=""
  GH_API_BODY=""
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    args+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  out=$(curl "${args[@]}" "$1") || return 1
  GH_API_STATUS="${out##*$'\n'}"
  GH_API_BODY="${out%$'\n'*}"
  return 0
}

# lookup_openssl_once
# Prints the highest published stable OpenSSL 3.5.x release.
#
# The full release list is several megabytes over many pages, so this reads the
# small, complete list of 3.5.x tags instead and then confirms that the highest
# one has a published, stable release (the Dockerfile downloads the tarball from
# that release). A tag whose release is not published yet is skipped in favour of
# the next lower tag; any other failure fails the attempt, so a version is never
# chosen from a partial or unconfirmed list.
lookup_openssl_once() {
  local api="${GITHUB_API_URL:-https://api.github.com}" count version checked=0
  _gh_api_request "${api}/repos/openssl/openssl/git/matching-refs/tags/openssl-3.5.?per_page=100" || return 1
  [ "$GH_API_STATUS" = 200 ] || { echo "OpenSSL tag list returned HTTP ${GH_API_STATUS}" >&2; return 1; }
  count=$(jq -e 'if type == "array" then length else error("not a tag list") end' <<<"$GH_API_BODY") || return 1
  # A full page could mean more tags on a later page; refuse to choose from it.
  if [ "$count" -ge 100 ]; then return 1; fi
  for version in $(jq -r '.[].ref' <<<"$GH_API_BODY" \
      | sed -n 's|^refs/tags/openssl-\(3\.5\.[0-9][0-9]*\)$|\1|p' | sort -rV); do
    valid_component_version openssl "$version" || continue
    checked=$((checked + 1))
    if [ "$checked" -gt 3 ]; then return 1; fi
    _gh_api_request "${api}/repos/openssl/openssl/releases/tags/openssl-${version}" || return 1
    case "$GH_API_STATUS" in
      200)
        if jq -e --arg tag "openssl-${version}" \
            '.tag_name == $tag and .draft == false and .prerelease == false' <<<"$GH_API_BODY" >/dev/null; then
          printf '%s\n' "$version"
          return 0
        fi
        ;;
      404) ;;  # tagged but not released yet: try the next lower tag
      *) echo "OpenSSL release check returned HTTP ${GH_API_STATUS}" >&2; return 1 ;;
    esac
  done
  return 1
}

# lookup_beats_once
# Prints the highest published stable Beats release.
#
# Elastic ships several release lines at once (for example 9.5.x, 9.4.x, 8.19.x),
# so the newest release is not always the highest version. This reads the most
# recent 100 releases (newest first, so they include the highest) and picks the
# highest stable X.Y.Z.
lookup_beats_once() {
  local api="${GITHUB_API_URL:-https://api.github.com}" version
  _gh_api_request "${api}/repos/elastic/beats/releases?per_page=100" || return 1
  [ "$GH_API_STATUS" = 200 ] || { echo "Beats release list returned HTTP ${GH_API_STATUS}" >&2; return 1; }
  jq -e 'type == "array"' <<<"$GH_API_BODY" >/dev/null || return 1
  version=$(jq -r '.[] | select(.draft == false and .prerelease == false) | .tag_name' <<<"$GH_API_BODY" \
    | sed 's/^v//' | while read -r v; do valid_component_version beats "$v" && printf '%s\n' "$v"; done \
    | sort -V | tail -n1)
  [ -n "$version" ] || return 1
  printf '%s\n' "$version"
}

# lookup_with_retry <openssl|beats>
# Up to 3 attempts, each capped at LOOKUP_ATTEMPT_SECONDS (default 10) including
# connection time and pagination, with waits of LOOKUP_WAITS (default "5 15")
# seconds between them. Prints the version, or returns 1 after the last attempt.
lookup_with_retry() {
  local component="$1" attempt version
  local waits
  read -r -a waits <<<"${LOOKUP_WAITS:-5 15}"
  for attempt in 1 2 3; do
    # shellcheck disable=SC2016  # $1/$2 are expanded by the inner bash
    if version=$(timeout "${LOOKUP_ATTEMPT_SECONDS:-10}" \
          bash -c 'source "$1" && "lookup_${2}_once"' _ "$RELEASE_LIB" "$component") \
        && valid_component_version "$component" "$version"; then
      printf '%s\n' "$version"
      return 0
    fi
    echo "Upstream lookup for ${component}: attempt ${attempt} of 3 did not return a valid version" >&2
    if [ "$attempt" -lt 3 ]; then sleep "${waits[$((attempt - 1))]:-5}"; fi
  done
  return 1
}

# resolve_component <openssl|beats> <fallback value> <fallback variable name> <force fallback: true|false>
# Sets RESOLVED_VERSION and RESOLVED_SOURCE (upstream|fallback). When the fallback
# is used it emits a warning annotation and a job-summary line. Returns 1 with an
# error annotation when the lookup fails and the fallback is missing or invalid.
resolve_component() {
  local component="$1" fallback="$2" var="$3" force="${4:-false}" version reason
  RESOLVED_VERSION=""
  RESOLVED_SOURCE=""
  if [ "$force" = true ]; then
    reason="the force_fallback drill skipped the upstream lookup"
  elif version=$(lookup_with_retry "$component"); then
    RESOLVED_VERSION="$version"
    RESOLVED_SOURCE=upstream
    return 0
  else
    reason="the upstream lookup failed after 3 attempts"
  fi
  if ! valid_component_version "$component" "$fallback"; then
    echo "::error title=Fallback unavailable::${component}: ${reason}, and repository variable ${var} is missing, empty, or not a valid release version (value: '${fallback}'). Set ${var} in repository settings."
    return 1
  fi
  RESOLVED_VERSION="$fallback"
  RESOLVED_SOURCE=fallback
  echo "::warning title=Fallback version used::${component} is using fallback version ${fallback} from ${var} because ${reason}."
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "- :warning: **${component}** used fallback version \`${fallback}\` from \`${var}\` because ${reason}." >>"$GITHUB_STEP_SUMMARY"
  fi
  return 0
}

# ------------------------------------------------------------ image probes ---

# probe_image <image reference>
# Reads the installed versions from an image and sets PROBE_OPENSSL and
# PROBE_BEATS. Fails if a command fails, a version cannot be read, the OpenSSL
# executable and loaded library disagree, or Filebeat and Metricbeat disagree.
probe_image() {
  local image="$1" out exe lib filebeat metricbeat
  PROBE_OPENSSL=""
  PROBE_BEATS=""

  if ! out=$(docker run --rm --entrypoint openssl "$image" version 2>&1); then
    echo "probe: 'openssl version' failed in ${image}: ${out}" >&2
    return 1
  fi
  exe=$(sed -n 's/^OpenSSL \([0-9][0-9.]*\) .*/\1/p' <<<"$out" | head -n1)
  lib=$(sed -n 's/.*(Library: OpenSSL \([0-9][0-9.]*\) .*/\1/p' <<<"$out" | head -n1)
  if ! valid_version "$exe" || ! valid_version "$lib"; then
    echo "probe: could not read the OpenSSL executable and library versions in ${image}: ${out}" >&2
    return 1
  fi
  if [ "$exe" != "$lib" ]; then
    echo "probe: OpenSSL executable ${exe} and loaded library ${lib} differ in ${image}" >&2
    return 1
  fi

  if ! out=$(docker run --rm --entrypoint filebeat "$image" version 2>&1); then
    echo "probe: 'filebeat version' failed in ${image}: ${out}" >&2
    return 1
  fi
  # Take the whole version token, so a suffix such as -SNAPSHOT fails
  # valid_version instead of being read as the stable version.
  filebeat=$(sed -n 's/^filebeat version \([^ ]*\) .*/\1/p' <<<"$out" | head -n1)
  if ! out=$(docker run --rm --entrypoint metricbeat "$image" version 2>&1); then
    echo "probe: 'metricbeat version' failed in ${image}: ${out}" >&2
    return 1
  fi
  metricbeat=$(sed -n 's/^metricbeat version \([^ ]*\) .*/\1/p' <<<"$out" | head -n1)
  if ! valid_version "$filebeat" || ! valid_version "$metricbeat"; then
    echo "probe: could not read the Filebeat ('${filebeat}') and Metricbeat ('${metricbeat}') versions in ${image}" >&2
    return 1
  fi
  if [ "$filebeat" != "$metricbeat" ]; then
    echo "probe: Filebeat ${filebeat} and Metricbeat ${metricbeat} differ in ${image}" >&2
    return 1
  fi

  PROBE_OPENSSL="$exe"
  PROBE_BEATS="$filebeat"
  return 0
}

# fips_provider_active <image reference>
# True only if `openssl list -providers` succeeds and the provider named exactly
# "fips" reports "status: active".
fips_provider_active() {
  local out
  out=$(docker run --rm --entrypoint openssl "$1" list -providers 2>&1) || return 1
  awk '
    !/:/ && NF == 1 { in_fips = ($1 == "fips") }
    in_fips && $1 == "status:" && $2 == "active" && NF == 2 { ok = 1 }
    END { exit !ok }
  ' <<<"$out"
}

# --------------------------------------------------------- promotion guard ---

# check_not_older <registry label> <component> <candidate version> <published version>
# Returns 1 with an error annotation if the candidate is older than what the
# registry currently serves as :latest.
check_not_older() {
  local label="$1" component="$2" candidate="$3" published="$4" result
  if ! result=$(version_cmp "$candidate" "$published"); then
    echo "::error title=Downgrade guard::Cannot compare ${component} candidate '${candidate}' with '${published}' published in ${label}. Nothing was pushed."
    return 1
  fi
  if [ "$result" = older ]; then
    echo "::error title=Downgrade blocked::${component} ${candidate} in this build is older than ${component} ${published} currently published as :latest in ${label}. Nothing was pushed. An intentional downgrade requires the separate authorized rollback procedure; editing a fallback variable does not bypass this guard."
    return 1
  fi
  echo "${label}: ${component} candidate ${candidate} is ${result} relative to published ${published}"
  return 0
}

# push_and_digest <local image> <target reference>
# Tags and pushes, shows the push output on stderr, and prints the manifest digest
# reported by the registry. Fails if the push fails or no digest is reported.
push_and_digest() {
  local out digest
  docker tag "$1" "$2" || return 1
  if ! out=$(docker push "$2" 2>&1); then
    echo "$out" >&2
    return 1
  fi
  echo "$out" >&2
  digest=$(sed -n 's/.*digest: \(sha256:[0-9a-f]\{64\}\).*/\1/p' <<<"$out" | tail -n1)
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
  printf '%s\n' "$digest"
}

# --------------------------------------------------------- fallback update ---

# fallback_update_action <openssl|beats> <variable present: true|false> <stored value> <published version>
# Prints what to do with the fallback variable:
#   set     - variable is absent, empty, or strictly older than the published version
#   keep    - variable is equal to or newer than the published version
#   invalid - variable holds a non-empty value that is not a valid release version
fallback_update_action() {
  local component="$1" present="$2" stored="$3" published="$4"
  if [ "$present" != true ] || [ -z "$stored" ]; then
    echo set
    return 0
  fi
  if ! valid_component_version "$component" "$stored"; then
    echo invalid
    return 0
  fi
  if [ "$(version_cmp "$stored" "$published")" = older ]; then echo set; else echo keep; fi
}
