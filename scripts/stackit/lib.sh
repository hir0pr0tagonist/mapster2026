#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_FILE="${STATE_FILE:-$SCRIPT_DIR/state.json}"

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing required command: $1" >&2
    exit 2
  }
}

require_env() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    echo "Missing required env var: $name" >&2
    exit 2
  fi
}

now_utc_compact() {
  date -u +%Y%m%d%H%M%S
}

rand_hex() {
  python3 - <<'PY'
import secrets
print(secrets.token_hex(4))
PY
}

ensure_python_module() {
  local module="$1"
  python_with_module "$module" >/dev/null
}

python_with_module() {
  # Print a python executable path that can import the given module.
  # Prefers system python3, but falls back to a local venv to avoid PEP 668 issues.
  local module="$1"
  if python3 - <<PY >/dev/null 2>&1
import ${module}
PY
  then
    echo "python3"
    return 0
  fi

  local venv_dir="$SCRIPT_DIR/.venv-${module}"
  local venv_py="$venv_dir/bin/python"

  # A venv stops working when the system Python is upgraded.
  if ! "$venv_py" -m pip --version >/dev/null 2>&1; then
    echo "Creating venv for Python module '${module}' at: $venv_dir" >&2
    python3 -m venv --clear "$venv_dir"
  fi

  echo "Installing Python module '${module}' into venv..." >&2
  "$venv_py" -m pip install -q "${module}"

  if ! "$venv_py" - <<PY >/dev/null 2>&1
import ${module}
PY
  then
    echo "ERROR: Failed to import Python module '${module}' even after venv install." >&2
    exit 2
  fi

  echo "$venv_py"
}

stackit_base_args() {
  # NOTE: kept for backward compatibility; returns JSON output args.
  stackit_base_args_json
}

stackit_base_args_common_array() {
  # Populates an argv array with the common STACKIT CLI args.
  # Usage: stackit_base_args_common_array out_array_name
  # shellcheck disable=SC2034  # nameref is used via side-effects (populating caller's array)
  local -n out="$1"
  # shellcheck disable=SC2034  # assigned for side-effects into caller via nameref
  out=(
    --project-id "${STACKIT_PROJECT_ID}"
    --verbosity info
    --assume-yes
    --region "${STACKIT_REGION}"
  )
}

stackit_base_args_common() {
  # project-id is mandatory for almost everything
  local -a args
  stackit_base_args_common_array args
  printf '%s ' "${args[@]}"
  printf '\n'
}

stackit_base_args_json() {
  local -a args
  stackit_base_args_common_array args
  printf '%s ' "${args[@]}"
  printf '%s\n' --output-format json
}

stackit_json() {
  local -a args
  stackit_base_args_common_array args
  stackit "${args[@]}" --output-format json "$@"
}

stackit_cmd() {
  # Like stackit_json, but doesn't force output format (needed for kubeconfig writing).
  local -a args
  stackit_base_args_common_array args
  stackit "${args[@]}" "$@"
}

state_init() {
  if [[ ! -f "$STATE_FILE" ]]; then
    printf '%s\n' '{"createdAt": null, "projectId": null, "region": null}' >"$STATE_FILE"
  fi
}

state_write() {
  local key="$1"
  local value_json="$2"  # must be JSON, e.g. '"abc"' or '123' or '{...}'
  state_init
  python3 - "$STATE_FILE" "$key" "$value_json" <<'PY'
import json
import sys

path, key, value_json = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, 'r', encoding='utf-8') as f:
    data = json.load(f)

try:
    value = json.loads(value_json)
except json.JSONDecodeError:
    # fallback: treat as string
    value = value_json

data[key] = value

with open(path, 'w', encoding='utf-8') as f:
    json.dump(data, f, indent=2, sort_keys=True)
    f.write('\n')
PY
}

state_get() {
  local key="$1"
  state_init
  python3 - "$STATE_FILE" "$key" <<'PY'
import json
import sys

path, key = sys.argv[1], sys.argv[2]
with open(path, 'r', encoding='utf-8') as f:
    data = json.load(f)

val = data.get(key)
if val is None:
    sys.exit(1)
if isinstance(val, (dict, list)):
    print(json.dumps(val))
else:
    print(val)
PY
}

json_find_first_string() {
  # Best-effort extraction of a hostname/endpoint from a JSON document.
  # Usage: json_find_first_string "$json" endpoint host hostname fqdn
  local json="$1"; shift
  python3 - "$json" "$@" <<'PY'
import json
import sys

doc = json.loads(sys.argv[1])
keys = sys.argv[2:]

found = None

def walk(obj):
    global found
    if found is not None:
        return
    if isinstance(obj, dict):
        for k, v in obj.items():
            if found is not None:
                return
            if isinstance(v, (str, int)) and not isinstance(v, bool) and k in keys and v != "":
                found = v
                return
            walk(v)
    elif isinstance(obj, list):
        for it in obj:
            if found is not None:
                return
            walk(it)

walk(doc)

if found is None:
    sys.exit(1)
print(found)
PY
}
