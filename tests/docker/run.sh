#!/usr/bin/env bash
#
# The one supported way to run the test suites.
#
# It scrubs whatever a previous run left behind, brings a disposable stack up, runs the unit and the integration suites
# inside it under the client PHP version, and tears the stack down again. A run which fails or is interrupted never
# leaves a stack behind in an unknown state.
#
# It runs on this machine or, entirely, on a remote E2E host (--host, E2E_DOCKER_HOST or e2e.docker.host); see "Remote
# E2E hosts" in ../buildfiles/README.md.
#
# Runs under the Bash 3.2 macOS ships.
#
# @package    AkeebaJsonBackupAPI
# @copyright  Copyright (c)2008-2026 Nicholas K. Dionysopoulos / Akeeba Ltd
# @license    AGPL-3.0-or-later

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${HERE}/../.." && pwd)"

# ---------------------------------------------------------------------------------------------------------------
# Local or remote host. In remote mode everything below runs on that host instead, and e2e_remote exits with its
# status. This comes before anything which needs Docker or sets a trap. On the host the run gets a slot: its own
# staging tree, Compose project (COMPOSE_PROJECT_NAME) and ports, which load_env applies over .env.
# ---------------------------------------------------------------------------------------------------------------

# A linked worktree nested elsewhere has no ../buildfiles of its own: use the one next to the main repository.
buildfiles_script()
{
	local path="${PROJECT_ROOT}/../buildfiles/docker/e2e/$1"

	[ -f "${path}" ] || path="$(dirname "$(git -C "${PROJECT_ROOT}" rev-parse --path-format=absolute --git-common-dir)")/../buildfiles/docker/e2e/$1"

	if [ ! -f "${path}" ]; then
		echo "[run.sh] ERROR: buildfiles not found. Check out akeeba/buildfiles next to this repository." >&2
		exit 1
	fi

	printf '%s' "${path}"
}

E2E_REMOTE_SH="$(buildfiles_script remote.sh)"
E2E_IMAGES_SH="$(buildfiles_script images.sh)"

# shellcheck disable=SC1090
. "${E2E_REMOTE_SH}"

# shellcheck disable=SC2034  # read by remote.sh
E2E_HARNESS_DIR="${HERE}"
# shellcheck disable=SC2034
E2E_CONFIG_FILE="${HERE}/.env"
# shellcheck disable=SC2034
E2E_PORTS=(E2E_HTTP_PORT E2E_SINK_HTTP_PORT)
# shellcheck disable=SC2034
E2E_VERSION_FLAGS=("--php=" "--matrix")
# Both leave the stack up on purpose.
# shellcheck disable=SC2034
E2E_KEEP_FLAGS=(--keep-containers --no-tests)
# shellcheck disable=SC2034
E2E_RESULTS=(tests/reports)

# The version matrix, for a run which runs its entries at the same time (--parallel): the entries are the
# arguments which select them. The list is read here as well as below: the client needs the entries before
# the run starts, and the run itself reads it from the same files, after .env, which overrides it.
# The list is read in a subshell: the configuration files' variables must not leak into this run.
E2E_MATRIX_ARGS=()
while IFS= read -r entry; do
	[ -n "${entry}" ] || continue
	E2E_MATRIX_ARGS+=("${entry}")
done < <(
	(
		if [ -f "${HERE}/.env" ]; then . "${HERE}/.env"; fi
		if [ -z "${E2E_PHP_MATRIX:-}" ]; then . "${HERE}/env.dist"; fi
		for version in ${E2E_PHP_MATRIX:-8.1 8.2 8.3 8.4 8.5 8.6}; do
			echo "--php=${version}"
		done
	)
)

e2e_remote "${BASH_SOURCE[0]}" "$@"

cd "${HERE}"

# ---------------------------------------------------------------------------------------------------------------
# Options
# ---------------------------------------------------------------------------------------------------------------

PHP_OVERRIDE=""
RUN_MATRIX=0
SKIP_BUILD=0
KEEP_CONTAINERS=0
DOWN_ONLY=0
NO_TESTS=0
SUITE="all"
FILTER=""

usage()
{
	cat <<'USAGE'
Usage: tests/docker/run.sh [options]

  --php <version>     Run under this client PHP version (default: E2E_PHP_VERSION from .env).
  --matrix            Run once under every client PHP version in E2E_PHP_MATRIX.
  --parallel N        With --matrix, run up to N entries at the same time, each in a slot of its own.
                      Needs a remote host; see ../buildfiles/README.md.
  --suite <name>      unit, integration or all (default: all).
  --filter <pattern>  Passed straight through to PHPUnit.
  --skip-build        Do not ask images.sh to check the shared images; use them as they are.
  --keep-containers   Leave the stack up afterwards, and reuse it if it is already up.
  --no-tests          Bring the stack up and leave it up, but do not run anything.
  --down              Tear the stack down and exit.
  --host <dest>       Run on this E2E host (an SSH destination), or "local". See ../buildfiles/README.md.
  --slot <n>          On a remote host, use (or with --down, take down) this slot.
  -h, --help          This message.

With no options: scrub, bring the stack up, run both suites under the default PHP version, tear down.
USAGE
}

while [ $# -gt 0 ]; do
	case "$1" in
		--php)             PHP_OVERRIDE="$2"; shift 2 ;;
		--php=*)           PHP_OVERRIDE="${1#*=}"; shift ;;
		--matrix)          RUN_MATRIX=1; shift ;;
		--suite)           SUITE="$2"; shift 2 ;;
		--suite=*)         SUITE="${1#*=}"; shift ;;
		--filter)          FILTER="$2"; shift 2 ;;
		--filter=*)        FILTER="${1#*=}"; shift ;;
		--skip-build)      SKIP_BUILD=1; shift ;;
		--keep-containers) KEEP_CONTAINERS=1; shift ;;
		--no-tests)        NO_TESTS=1; shift ;;
		--down)            DOWN_ONLY=1; shift ;;
		# Read by e2e_remote above.
		--host|--slot|--parallel) shift 2 ;;
		--host=*|--slot=*|--parallel=*) shift ;;
		-h|--help)         usage; exit 0 ;;
		*)                 echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
done

case "${SUITE}" in
	unit|integration|all) ;;
	*) echo "Unknown suite: ${SUITE}. Use unit, integration or all." >&2; exit 2 ;;
esac

if [ "${RUN_MATRIX}" -eq 1 ] && [ -n "${PHP_OVERRIDE}" ]; then
	echo "--matrix and --php cannot be used together." >&2
	exit 2
fi

# ---------------------------------------------------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------------------------------------------------

if [ ! -f .env ]; then
	echo "==> Creating .env from env.dist"
	cp env.dist .env
fi

set -a
# shellcheck disable=SC1091
. ./.env
set +a

# On a remote host: this run's ports, over whatever .env says.
e2e_apply_overrides

# A .env from before the shared images may lack these.
E2E_SERVER_PHP_VERSION="${E2E_SERVER_PHP_VERSION:-8.4}"
E2E_PHP_MATRIX="${E2E_PHP_MATRIX:-8.1 8.2 8.3 8.4 8.5 8.6}"
export E2E_SERVER_PHP_VERSION E2E_PHP_MATRIX

if [ -n "${PHP_OVERRIDE}" ]; then
	E2E_PHP_VERSION="${PHP_OVERRIDE}"
fi

E2E_PHP_VERSION="${E2E_PHP_VERSION:-8.6}"
export E2E_PHP_VERSION

compose()
{
	docker compose "$@"
}

# ---------------------------------------------------------------------------------------------------------------
# Teardown. Every exit path (success, failure, an error under set -e, Ctrl-C, kill) ends here.
# ---------------------------------------------------------------------------------------------------------------

FINISHED=0
# Set just before this invocation brings a stack up, so that an interrupted `compose up` is still cleaned up, and an
# early exit (--help, a bad option, --down) never touches a stack it did not start.
STACK_UP=0

finish()
{
	FINISHED=1
	exit "$1"
}

# shellcheck disable=SC2329  # the EXIT trap
on_exit()
{
	local status=$?

	trap - EXIT INT TERM

	# Bash 3.2 hands the EXIT trap $? = 0 after a fatal shell error, such as a failed ${VAR:?} check, and then exits
	# with the trap's own status: a run which did not end through finish() has failed.
	[ "${status}" -ne 0 ] || [ "${FINISHED}" -eq 1 ] || status=1

	if [ "${STACK_UP}" -eq 0 ]; then
		exit "${status}"
	fi

	if [ "${KEEP_CONTAINERS}" -eq 1 ] || [ "${NO_TESTS}" -eq 1 ]; then
		echo "==> Leaving the stack up."
		echo "    Fixture:   http://127.0.0.1:${E2E_HTTP_PORT:-18080}/"
		echo "    Sink:      http://127.0.0.1:${E2E_SINK_HTTP_PORT:-18081}/"
		echo "    Re-run:    tests/docker/run.sh --keep-containers --skip-build [--filter ...]"
		echo "    Tear down: tests/docker/run.sh --down"

		exit "${status}"
	fi

	echo "==> Tearing the stack down"
	compose down --volumes --remove-orphans --timeout 5 >/dev/null 2>&1 \
		|| echo "==> docker compose down failed; the next run scrubs it." >&2

	exit "${status}"
}

trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

scrub()
{
	echo "==> Scrubbing any previous stack"
	compose down --volumes --remove-orphans --timeout 5 >/dev/null 2>&1 || true
}

if [ "${DOWN_ONLY}" -eq 1 ]; then
	scrub
	finish 0
fi

# ---------------------------------------------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------------------------------------------

if ! docker info >/dev/null 2>&1; then
	echo "Docker is not running. Start Docker and try again." >&2
	finish 1
fi

# A fresh checkout has no vendor folder, and a remote host's slot keeps the one of an earlier run, which may not match
# composer.lock any more: the suites run from it, inside the client container. composer.json pins the platform, so what
# is installed does not depend on this machine's PHP.
if command -v composer >/dev/null 2>&1; then
	echo "==> Installing the Composer dependencies"
	(cd "${PROJECT_ROOT}" && composer install --no-interaction --no-progress) || finish 1
elif [ ! -f "${PROJECT_ROOT}/vendor/autoload.php" ] || [ ! -f "${PROJECT_ROOT}/vendor/bin/phpunit" ]; then
	echo "Composer dependencies are not installed, and there is no composer here to install them." >&2
	finish 1
fi

# Every PHP version used must be ready before anything is brought up. images.sh builds an image only when it is
# missing or its inputs changed, so this costs nothing once the images exist. The fixture and the client are
# ensured separately: they are different tags whenever their PHP versions differ.
ensure_images()
{
	local version

	if [ "${SKIP_BUILD}" -eq 1 ]; then
		for version in "${E2E_SERVER_PHP_VERSION}" "$@"; do
			docker image inspect "akeeba-e2e/php-apache:${version}" >/dev/null 2>&1 && continue

			echo "akeeba-e2e/php-apache:${version} does not exist; run once without --skip-build." >&2

			return 1
		done

		return 0
	fi

	echo "==> Ensuring the shared images"
	"${E2E_IMAGES_SH}" ensure php-apache "${E2E_SERVER_PHP_VERSION}" || return 1

	for version in "$@"; do
		"${E2E_IMAGES_SH}" ensure php-apache "${version}" || return 1
	done
}

# The suite reads its connection details from here. It is generated, and git-ignored, so that the committed
# config.dist.php stays the documentation of what the settings are.
write_config()
{
	cat > "${PROJECT_ROOT}/tests/config.php" <<CONFIG
<?php
/**
 * GENERATED by tests/docker/run.sh. Do not edit: your changes will be overwritten on the next run.
 *
 * Edit tests/docker/.env instead, or tests/config.dist.php for the defaults.
 */

return [
	'joomla'          => 'http://www.example.test',
	'joomlaAncestor'  => 'http://api.example.test',
	'solo'            => 'http://www.example.test/remote.php',
	'wordpress'       => 'http://www.example.test/wp-admin/admin-ajax.php',
	'sink'            => 'http://evil.test',
	'secret'          => '${E2E_SECRET}',
	'token'           => '${E2E_TOKEN}',
	'restrictedToken' => '${E2E_RESTRICTED_TOKEN}',
];
CONFIG
}

# service_runs <service> <image>: the service is running, from that image.
service_runs()
{
	[ "$(compose ps --status running --format '{{.Image}}' "$1" 2>/dev/null)" = "$2" ]
}

# A kept stack is reused only if it runs the PHP versions this run asks for.
stack_is_up()
{
	service_runs web "akeeba-e2e/php-apache:${E2E_SERVER_PHP_VERSION}" \
		&& service_runs evil "akeeba-e2e/php-apache:${E2E_SERVER_PHP_VERSION}" \
		&& service_runs client "akeeba-e2e/php-apache:${E2E_PHP_VERSION}"
}

# ---------------------------------------------------------------------------------------------------------------
# One run, under one client PHP version
# ---------------------------------------------------------------------------------------------------------------

REPORTS_DIR="${PROJECT_ROOT}/tests/reports"
SUMMARY=""
# Whether any suite ran a test. With --filter, a suite the pattern does not reach runs nothing, which is fine as long as
# some other suite ran something.
ANY_RAN=0
# PHPUnit colours its summary on a terminal. BSD sed has no \x1b.
ESC="$(printf '\033')"

# run_suite <label> <phpunit configuration>: runs it in the client container, and fails a run which ran nothing.
run_suite()
{
	local label="$1" configuration="$2" php_version="${E2E_PHP_VERSION}" log status=0 line tests assertions skipped
	local -a phpunit_args=(php vendor/bin/phpunit --configuration "${configuration}"
		--log-junit "tests/reports/${label}-php${php_version}.xml")

	[ -n "${FILTER}" ] && phpunit_args+=(--filter "${FILTER}")

	log="${REPORTS_DIR}/${label}-php${php_version}.log"

	echo "==> The ${label} suite under PHP ${php_version}"
	# Never a terminal: the output goes through tee, and a remote run has none to give.
	compose exec -T client "${phpunit_args[@]}" 2>&1 | tee "${log}" || status=$?

	# "OK (12 tests, 34 assertions)", or "Tests: 12, Assertions: 34, Skipped: 1." after anything but a clean pass.
	line="$(sed "s/${ESC}\[[0-9;]*m//g" "${log}" | grep -E '^(OK \([0-9]+ tests?, [0-9]+ assertions?\)|Tests: [0-9]+, Assertions: [0-9]+)' | tail -n 1 || true)"
	tests="$(printf '%s' "${line}" | sed -nE 's/^OK \(([0-9]+) tests?.*/\1/p; s/^Tests: ([0-9]+),.*/\1/p')"
	assertions="$(printf '%s' "${line}" | sed -nE 's/.*[ (]([0-9]+) assertions?\).*/\1/p; s/.*Assertions: ([0-9]+).*/\1/p')"
	skipped="$(printf '%s' "${line}" | sed -nE 's/.*Skipped: ([0-9]+).*/\1/p')"

	# A --filter aimed at one suite matches nothing in the other: PHPUnit says so and exits 0.
	if [ "${status}" -eq 0 ] && [ -n "${FILTER}" ] && [ -z "${line}" ] && grep -q 'No tests executed!' "${log}"; then
		SUMMARY="${SUMMARY}    PHP ${php_version} ${label}: no tests match --filter"$'\n'

		return 0
	fi

	[ -z "${tests}" ] || [ "${tests}" -eq 0 ] || ANY_RAN=1

	if [ "${status}" -eq 0 ] && { [ -z "${tests}" ] || [ "${tests}" -eq 0 ] || [ "${assertions:-0}" -eq 0 ] \
		|| [ "${skipped:-0}" -ge "${tests}" ]; }; then
		echo "==> The ${label} suite ran nothing under PHP ${php_version}; that is not a pass." >&2
		status=1
	fi

	SUMMARY="${SUMMARY}    PHP ${php_version} ${label}: $([ "${status}" -eq 0 ] && echo passed || echo FAILED) — ${line:-no PHPUnit summary}"$'\n'

	return "${status}"
}

run_one()
{
	local php_version="$1" status=0

	echo ""
	echo "============================================================"
	echo "  PHP ${php_version}"
	echo "============================================================"

	export E2E_PHP_VERSION="${php_version}"

	# Reuse a stack only when explicitly asked to, and only when it is genuinely up. Otherwise scrub, always.
	if [ "${KEEP_CONTAINERS}" -eq 1 ] && stack_is_up; then
		echo "==> Reusing the stack which is already up"
	else
		scrub

		echo "==> Bringing the stack up"
		STACK_UP=1
		compose up --detach --wait web evil client || return 1
	fi

	STACK_UP=1
	write_config

	if [ "${NO_TESTS}" -eq 1 ]; then
		echo "==> The stack is up. Not running anything (--no-tests)."

		return 0
	fi

	mkdir -p "${REPORTS_DIR}"

	if [ "${SUITE}" != "integration" ]; then
		run_suite unit phpunit.xml || status=1
	fi

	if [ "${SUITE}" != "unit" ]; then
		run_suite integration phpunit-integration.xml || status=1
	fi

	return "${status}"
}

print_summary()
{
	[ -n "${SUMMARY}" ] || return 0

	echo ""
	echo "==> Summary"
	printf '%s' "${SUMMARY}"
}

# A --filter which matches nothing in any suite is a mistyped pattern, not a pass.
filter_matched()
{
	[ "${NO_TESTS}" -eq 0 ] && [ -n "${FILTER}" ] && [ "${ANY_RAN}" -eq 0 ] || return 0

	echo ""
	echo "==> No test in any suite matches --filter ${FILTER}; that is not a pass." >&2

	return 1
}

# ---------------------------------------------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------------------------------------------

if [ "${RUN_MATRIX}" -eq 1 ]; then
	# shellcheck disable=SC2086  # a space-separated list
	ensure_images ${E2E_PHP_MATRIX} || finish 1

	failed=""

	# The legs run one after the other, in this process and on this machine: on a remote host the whole matrix is one
	# run in one slot.
	for version in ${E2E_PHP_MATRIX}; do
		run_one "${version}" || failed="${failed} ${version}"
	done

	print_summary
	filter_matched || failed="${failed} (filter)"

	if [ -n "${failed}" ]; then
		echo ""
		echo "==> FAILED under PHP:${failed}"
		finish 1
	fi

	echo ""
	echo "==> The whole matrix passed: ${E2E_PHP_MATRIX}"
	finish 0
fi

ensure_images "${E2E_PHP_VERSION}" || finish 1

rc=0
run_one "${E2E_PHP_VERSION}" || rc=$?
print_summary
filter_matched || rc=1
finish "${rc}"
