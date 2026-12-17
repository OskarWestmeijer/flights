#!/usr/bin/env bash
# Post-deployment smoke test against the live system.
#
# Each check is retried until it passes or the shared deadline runs out, so containers
# that are still warming up (reverse proxy restart, first requests) don't fail the deploy.
#
#   SMOKE_TIMEOUT  seconds until giving up (default 60)
#   SMOKE_INTERVAL seconds between attempts (default 5)
set -uo pipefail

TIMEOUT="${SMOKE_TIMEOUT:-60}"
INTERVAL="${SMOKE_INTERVAL:-5}"
DEADLINE=$((SECONDS + TIMEOUT))

# Page answers 200 and carries the expected <title>. The title proves the reverse proxy
# routed to this site (another site's shell would also be valid HTML) and nginx served it.
# (Body is captured first: piping curl into grep -q would kill curl with SIGPIPE on the
# first match, and pipefail would turn that into a failed check.)
check_page() {
	local body
	body=$(curl -fsS -m 10 "$1") && grep -qF "<title>$2" <<<"$body"
}

# Endpoint answers 200 with a non-empty JSON array under the given key.
check_api_list() {
	curl -fsS -m 10 "$1" | jq -e --arg key "$2" '.[$key] | length > 0' >/dev/null
}

# Browsers enforce CORS, curl doesn't: assert the header the frontend relies on.
check_cors() {
	local headers
	headers=$(curl -fsS -m 10 -o /dev/null -D - -H "Origin: $2" "$1") &&
		grep -qiE '^access-control-allow-origin: (\*|'"$2"')' <<<"$headers"
}

run_check() {
	local name="$1"
	shift
	local attempt=1
	until "$@"; do
		if ((SECONDS >= DEADLINE)); then
			echo "FAIL  $name (gave up after ${TIMEOUT}s, $attempt attempts)"
			return 1
		fi
		echo "retry $name (attempt $attempt failed, next in ${INTERVAL}s)"
		sleep "$INTERVAL"
		attempt=$((attempt + 1))
	done
	echo "ok    $name"
}

failed=0
FRONTEND_URL="${1:-https://flights.oskar-westmeijer.com}"
API_URL="${2:-https://api.flights.oskar-westmeijer.com}"

run_check "frontend /"            check_page "$FRONTEND_URL/" "Flights | Hamburg airport" || failed=1
run_check "frontend /network"     check_page "$FRONTEND_URL/network" "Flights | Hamburg airport" || failed=1
run_check "frontend /connections" check_page "$FRONTEND_URL/connections" "Flights | Hamburg airport" || failed=1
run_check "api docs /"            check_page "$API_URL/" "Flights-Api docs" || failed=1
run_check "api /connections"      check_api_list "$API_URL/connections" connections || failed=1
run_check "api CORS for frontend" check_cors "$API_URL/connections" "$FRONTEND_URL" || failed=1

if ((failed)); then
	echo "Smoke test failed."
	exit 1
fi
echo "Smoke test passed."
