#!/usr/bin/env bash

# Copyright The Kubernetes Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -o errexit
set -o nounset
set -o pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
UPDATER=${SCRIPT_DIR}/update-kind-image.sh
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "${TEST_ROOT}"' EXIT

mkdir -p "${TEST_ROOT}/bin"
cat >"${TEST_ROOT}/bin/curl" <<'EOF'
#!/usr/bin/env bash
if [[ "${KIND_TEST_CURL_FAILURE:-}" == "1" ]]; then
  exit 42
fi
cat "${KIND_TEST_RELEASES_FILE}"
EOF
chmod +x "${TEST_ROOT}/bin/curl"

cat >"${TEST_ROOT}/releases.json" <<'EOF'
[
  {"body": "* v1.37.0: `kindest/node:v1.37.0@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa`"},
  {"body": "* v1.37.1: `kindest/node:v1.37.1@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb`"},
  {"body": "* v1.36.4: `kindest/node:v1.36.4@sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc`"}
]
EOF

base_config() {
  cat <<'EOF'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
featureGates:
  DynamicResourceAllocation: true
nodes:
  - role: control-plane
    image: kindest/node:v1.37.0
EOF
}

run_updater() {
  GO_MOD_FILE=${1} KIND_CONFIG_FILE=${2} KIND_TEST_RELEASES_FILE=${TEST_ROOT}/releases.json \
    PATH=${TEST_ROOT}/bin:${PATH} "${UPDATER}"
}

assert_contains() {
  grep -Fq -- "$1" "$2" || { echo "expected '$1' in $2" >&2; exit 1; }
}

assert_same() {
  cmp -s "$1" "$2" || { echo "files differ: $1 and $2" >&2; exit 1; }
}

# A newer compatible patch image is selected.
mkdir -p "${TEST_ROOT}/available"
printf 'module example\n\nrequire k8s.io/kubernetes v1.37.1\n' >"${TEST_ROOT}/available/go.mod"
base_config >"${TEST_ROOT}/available/kind-config.yaml"
run_updater "${TEST_ROOT}/available/go.mod" "${TEST_ROOT}/available/kind-config.yaml"
assert_contains 'image: kindest/node:v1.37.1@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' "${TEST_ROOT}/available/kind-config.yaml"
assert_contains 'DynamicResourceAllocation: true' "${TEST_ROOT}/available/kind-config.yaml"

# Matching versions are idempotent, including a second invocation.
cp "${TEST_ROOT}/available/kind-config.yaml" "${TEST_ROOT}/available/first.yaml"
run_updater "${TEST_ROOT}/available/go.mod" "${TEST_ROOT}/available/kind-config.yaml"
assert_same "${TEST_ROOT}/available/first.yaml" "${TEST_ROOT}/available/kind-config.yaml"

# A new Kubernetes minor without an image leaves the previous configuration intact.
mkdir -p "${TEST_ROOT}/unavailable"
printf 'module example\n\nrequire k8s.io/kubernetes v1.38.0-rc.1\n' >"${TEST_ROOT}/unavailable/go.mod"
base_config >"${TEST_ROOT}/unavailable/kind-config.yaml"
cp "${TEST_ROOT}/unavailable/kind-config.yaml" "${TEST_ROOT}/unavailable/expected.yaml"
run_updater "${TEST_ROOT}/unavailable/go.mod" "${TEST_ROOT}/unavailable/kind-config.yaml" >/dev/null 2>&1
assert_same "${TEST_ROOT}/unavailable/expected.yaml" "${TEST_ROOT}/unavailable/kind-config.yaml"

# Invalid input and network failures are diagnosable and never partially rewrite YAML.
mkdir -p "${TEST_ROOT}/invalid"
printf 'module example\n\nrequire k8s.io/kubernetes vnot-a-version\n' >"${TEST_ROOT}/invalid/go.mod"
base_config >"${TEST_ROOT}/invalid/kind-config.yaml"
cp "${TEST_ROOT}/invalid/kind-config.yaml" "${TEST_ROOT}/invalid/expected.yaml"
if run_updater "${TEST_ROOT}/invalid/go.mod" "${TEST_ROOT}/invalid/kind-config.yaml" >/dev/null 2>&1; then exit 1; fi
assert_same "${TEST_ROOT}/invalid/expected.yaml" "${TEST_ROOT}/invalid/kind-config.yaml"

mkdir -p "${TEST_ROOT}/network"
printf 'module example\n\nrequire k8s.io/kubernetes v1.37.1\n' >"${TEST_ROOT}/network/go.mod"
base_config >"${TEST_ROOT}/network/kind-config.yaml"
cp "${TEST_ROOT}/network/kind-config.yaml" "${TEST_ROOT}/network/expected.yaml"
if KIND_TEST_CURL_FAILURE=1 run_updater "${TEST_ROOT}/network/go.mod" "${TEST_ROOT}/network/kind-config.yaml" >/dev/null 2>&1; then exit 1; fi
assert_same "${TEST_ROOT}/network/expected.yaml" "${TEST_ROOT}/network/kind-config.yaml"

echo "update-kind-image tests passed"
