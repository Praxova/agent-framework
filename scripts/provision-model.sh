#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────
# provision-model.sh — put a GGUF model into the LLM server volume.
#
# Runs ON the Docker host (uploaded/piped by `make pull-model` and by the
# OpenTofu docker-bootstrap). One mechanism for both, so manual and
# OpenTofu paths behave identically.
#
# Target: /models/model.gguf inside the `llm-models` volume
#         (docker volume `praxova-llm-models`), which is where the llm
#         service (docker/llama-server) expects it.
#
# Exactly ONE source is required:
#   MODEL_URL     GGUF URL; downloaded inside the volume (curl, resumable)
#   MODEL_STAGED  path of a GGUF file already on this host (copied in)
#
# Optional:
#   MODEL_SHA256  expected sha256; verified, mismatch = failure
#   STACK_DIR     compose project dir (default /opt/praxova)
#
# Idempotent: if the target already exists with the expected sha256 (when
# given) or the expected size, nothing is transferred.
# Last line of stdout is RESULT=present or RESULT=installed.
# ─────────────────────────────────────────────────────────────────
set -euo pipefail

STACK_DIR="${STACK_DIR:-/opt/praxova}"
MODEL_URL="${MODEL_URL:-}"
MODEL_STAGED="${MODEL_STAGED:-}"
MODEL_SHA256="${MODEL_SHA256:-}"

if [[ -n "$MODEL_URL" && -n "$MODEL_STAGED" ]] || [[ -z "$MODEL_URL" && -z "$MODEL_STAGED" ]]; then
  echo "ERROR: set exactly one of MODEL_URL or MODEL_STAGED" >&2
  exit 2
fi
if [[ -n "$MODEL_STAGED" && ! -f "$MODEL_STAGED" ]]; then
  echo "ERROR: staged model file not found: $MODEL_STAGED" >&2
  exit 2
fi

cd "$STACK_DIR"

run_args=(run --rm --no-deps --entrypoint '' -e "MODEL_URL=$MODEL_URL" -e "MODEL_SHA256=$MODEL_SHA256")
if [[ -n "$MODEL_STAGED" ]]; then
  run_args+=(-v "$MODEL_STAGED:/stage/model.gguf:ro")
fi

# shellcheck disable=SC2016  # runs inside the container, not here
docker compose "${run_args[@]}" llm sh -ec '
dest=/models/model.gguf
part=/models/model.gguf.part

if [ -f /stage/model.gguf ]; then
  want_size=$(stat -c %s /stage/model.gguf)
else
  # Size from the final (post-redirect) response; empty if the server does not say.
  want_size=$(curl -sIL "$MODEL_URL" | tr -d "\r" | awk "tolower(\$1)==\"content-length:\"{s=\$2} END{print s}")
fi

if [ -f "$dest" ]; then
  if [ -n "$MODEL_SHA256" ]; then
    have=$(sha256sum "$dest" | cut -d" " -f1)
    [ "$have" = "$MODEL_SHA256" ] && { echo "Model already present (sha256 matches); skipping"; echo RESULT=present; exit 0; }
  elif [ -n "$want_size" ] && [ "$(stat -c %s "$dest")" = "$want_size" ]; then
    echo "Model already present (size $want_size bytes); skipping"; echo RESULT=present; exit 0
  fi
fi

if [ -f /stage/model.gguf ]; then
  echo "Copying staged model into volume..."
  cp /stage/model.gguf "$part"
else
  echo "Downloading model (resumable)..."
  curl -fL -C - -o "$part" "$MODEL_URL"
fi

if [ -n "$MODEL_SHA256" ]; then
  have=$(sha256sum "$part" | cut -d" " -f1)
  if [ "$have" != "$MODEL_SHA256" ]; then
    rm -f "$part"
    echo "ERROR: sha256 mismatch (expected $MODEL_SHA256, got $have)" >&2
    exit 3
  fi
elif [ -n "$want_size" ] && [ "$(stat -c %s "$part")" != "$want_size" ]; then
  echo "ERROR: size mismatch (expected $want_size, got $(stat -c %s "$part")); partial file kept for resume" >&2
  exit 3
fi

mv -f "$part" "$dest"
echo RESULT=installed
'
