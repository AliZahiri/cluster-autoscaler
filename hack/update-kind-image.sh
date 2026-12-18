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

KUBE_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
GO_MOD_FILE=${GO_MOD_FILE:-${KUBE_ROOT}/go.mod}
KIND_CONFIG_FILE=${KIND_CONFIG_FILE:-${KUBE_ROOT}/kind-config.yaml}
KIND_RELEASES_URL=${KIND_RELEASES_URL:-https://api.github.com/repos/kubernetes-sigs/kind/releases?per_page=100}
CURL_BIN=${CURL_BIN:-curl}
JQ_BIN=${JQ_BIN:-jq}

if ! command -v "${CURL_BIN}" >/dev/null 2>&1; then
  echo "error: ${CURL_BIN} is required to query Kind releases" >&2
  exit 1
fi
if ! command -v "${JQ_BIN}" >/dev/null 2>&1; then
  echo "error: ${JQ_BIN} is required to parse Kind release notes" >&2
  exit 1
fi

if [[ ! -f "${GO_MOD_FILE}" ]]; then
  echo "error: Go module file not found: ${GO_MOD_FILE}" >&2
  exit 1
fi
if [[ ! -f "${KIND_CONFIG_FILE}" ]]; then
  echo "error: Kind configuration file not found: ${KIND_CONFIG_FILE}" >&2
  exit 1
fi

kubernetes_version=$(sed -nE \
  's/^[[:space:]]*(require[[:space:]]+)?k8s\.io\/kubernetes[[:space:]]+v([0-9]+\.[0-9]+\.[0-9]+)([-+][^[:space:]]*)?([[:space:]]*\/\/.*)?$/\2/p' \
  "${GO_MOD_FILE}" | head -n 1)
if [[ -z "${kubernetes_version}" ]]; then
  echo "error: could not find a semantic k8s.io/kubernetes version in ${GO_MOD_FILE}" >&2
  exit 1
fi

kubernetes_minor=${kubernetes_version%.*}
image_prefix="kindest/node:v${kubernetes_minor}."

if ! releases=$("${CURL_BIN}" --fail --silent --show-error --location \
  --retry 2 --connect-timeout 10 --max-time 60 "${KIND_RELEASES_URL}"); then
  echo "error: unable to retrieve Kind releases from ${KIND_RELEASES_URL}; leaving ${KIND_CONFIG_FILE} unchanged" >&2
  exit 1
fi

# shellcheck disable=SC2016 # $prefix is a jq variable, not a shell variable.
if ! matching_images=$(printf '%s' "${releases}" | "${JQ_BIN}" -r \
  --arg prefix "${image_prefix}" \
  '.. | strings | scan("kindest/node:v[0-9]+\\.[0-9]+\\.[0-9]+@sha256:[0-9a-fA-F]{64}") | select(startswith($prefix))' \
  2>/dev/null | sort -Vu); then
  echo "error: invalid Kind release response from ${KIND_RELEASES_URL}; leaving ${KIND_CONFIG_FILE} unchanged" >&2
  exit 1
fi

if [[ -z "${matching_images}" ]]; then
  echo "Kind image update deferred: no published kindest/node image matches Kubernetes minor ${kubernetes_minor}." >&2
  echo "The existing image in ${KIND_CONFIG_FILE} was preserved; retry after Kind publishes a compatible image." >&2
  exit 0
fi

kind_image=$(printf '%s\n' "${matching_images}" | tail -n 1)
if ! grep -Eq '^[[:space:]]*image:[[:space:]]*kindest/node:v[0-9]+\.[0-9]+\.[0-9]+(@sha256:[0-9a-fA-F]{64})?[[:space:]]*$' "${KIND_CONFIG_FILE}"; then
  echo "error: no kindest/node image field found in ${KIND_CONFIG_FILE}; refusing to rewrite YAML" >&2
  exit 1
fi

temporary_config=$(mktemp "${KIND_CONFIG_FILE}.tmp.XXXXXX")
trap 'rm -f "${temporary_config}"' EXIT
sed -E "s#^([[:space:]]*image:[[:space:]]*)kindest/node:v[0-9]+\.[0-9]+\.[0-9]+(@sha256:[0-9a-fA-F]{64})?[[:space:]]*\$#\1${kind_image}#" \
  "${KIND_CONFIG_FILE}" >"${temporary_config}"

if cmp -s "${KIND_CONFIG_FILE}" "${temporary_config}"; then
  echo "Kind image already matches the latest published image for Kubernetes minor ${kubernetes_minor}: ${kind_image}"
else
  mv "${temporary_config}" "${KIND_CONFIG_FILE}"
  echo "Updated ${KIND_CONFIG_FILE} to ${kind_image} for Kubernetes ${kubernetes_version}"
fi
