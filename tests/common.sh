#!/bin/sh
# Tests every python-minimal variant must pass. Expects $IMAGE and $IMAGE_KEY.
set -eu

: "${IMAGE:?IMAGE must be set}"
: "${IMAGE_KEY:?IMAGE_KEY must be set}"

readonly EXPECTED_UID=10001
readonly VERSION_LABEL=org.opencontainers.image.version
readonly BASE_NAME_LABEL=org.opencontainers.image.base.name
readonly BASE_DIGEST_LABEL=org.opencontainers.image.base.digest
# What the Dockerfile puts into the base labels when no build arg is given.
readonly UNSET_LABEL=unknown

fail() {
  echo "FAIL (common): $*" >&2
  exit 1
}

pass() {
  echo "ok (common): $*"
}

# No -i: a container that reads stdin would swallow the caller's input. Only py_stdin passes it on.
py() {
  docker run --rm "$IMAGE" python3 "$@"
}

py_stdin() {
  docker run --rm -i "$IMAGE" python3 -
}

uid=$(docker run --rm "$IMAGE" id -u)
[ "$uid" = "$EXPECTED_UID" ] || fail "runs as uid $uid, expected $EXPECTED_UID"
pass "runs as uid $EXPECTED_UID"

label=$(docker inspect --format "{{ index .Config.Labels \"$VERSION_LABEL\" }}" "$IMAGE")
actual=$(py -c 'import platform; print(platform.python_version())')
[ "$label" = "$actual" ] || fail "label $VERSION_LABEL=$label but python3 reports $actual"
line=${IMAGE_KEY%-dev}
case "$actual" in
  "$line".*) ;;
  *) fail "image key $IMAGE_KEY expects Python $line.x, got $actual" ;;
esac
pass "Python $actual matches label and line $line"

# CI passes the base image as build args. A local build keeps "unknown" and skips this check; in CI
# (GitHub Actions sets CI=true) "unknown" means the build args never arrived.
base_name=$(docker inspect --format "{{ index .Config.Labels \"$BASE_NAME_LABEL\" }}" "$IMAGE")
base_digest=$(docker inspect --format "{{ index .Config.Labels \"$BASE_DIGEST_LABEL\" }}" "$IMAGE")
alpine_release=$(docker run --rm "$IMAGE" cat /etc/alpine-release)
if [ "$base_name" = "$UNSET_LABEL" ] && [ "$base_digest" = "$UNSET_LABEL" ] && [ "${CI:-}" != true ]; then
  pass "base image labels not set (local build), check skipped"
else
  printf '%s\n' "$base_digest" | grep -Eq '^sha256:[0-9a-f]{64}$' \
    || fail "label $BASE_DIGEST_LABEL=$base_digest is not a sha256 digest"
  # The base tag is the full Alpine version (alpine-minimal) or its minor version (images built on it).
  base_tag=${base_name##*:}
  case "$alpine_release" in
    "$base_tag" | "$base_tag".*) ;;
    *) fail "label $BASE_NAME_LABEL=$base_name but /etc/alpine-release is $alpine_release" ;;
  esac
  pass "base image labels set and matching Alpine $alpine_release"
fi

docker run --rm "$IMAGE" python --version > /dev/null || fail "python symlink missing"
pass "python points to python3"

py_stdin <<'PY' || fail "a standard library module is missing or broken"
import bz2, ctypes, decimal, hashlib, lzma, readline, sqlite3, ssl, uuid, zlib

context = ssl.create_default_context()
assert context.cert_store_stats()["x509_ca"] > 0, "no CA certificates loaded"
assert sqlite3.connect(":memory:").execute("select 1").fetchone() == (1,)
assert hashlib.sha256(b"x").hexdigest().startswith("2d711642")
assert lzma.decompress(lzma.compress(b"data")) == b"data"
assert bz2.decompress(bz2.compress(b"data")) == b"data"
assert zlib.decompress(zlib.compress(b"data")) == b"data"
assert decimal.Decimal("0.1") + decimal.Decimal("0.2") == decimal.Decimal("0.3")
assert ctypes.sizeof(ctypes.c_int) == 4
PY
pass "ssl with CA certificates, sqlite3, ctypes, decimal, compression, readline, uuid"

if py -c 'import test.support' > /dev/null 2>&1; then
  fail "test suite was not removed"
fi
pass "no test suite"
