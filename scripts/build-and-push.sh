#!/usr/bin/env bash
set -euo pipefail

: "${DOCKERHUB_USERNAME:?Set the DOCKERHUB_USERNAME repository variable}"
: "${DOCKERHUB_REPOSITORY:?Set the DOCKERHUB_REPOSITORY repository variable}"
: "${DOCKERHUB_TOKEN:?Set the DOCKERHUB_TOKEN repository secret}"
: "${GITHUB_SHA:?GitHub Actions did not supply the commit SHA}"
: "${GITHUB_OUTPUT:?GitHub Actions did not supply the output file}"
[[ "$DOCKERHUB_USERNAME" =~ ^[a-z0-9]+$ ]]
[[ "$DOCKERHUB_REPOSITORY" =~ ^[a-z0-9]+([._-][a-z0-9]+)*$ ]]
[[ "$GITHUB_SHA" =~ ^[a-f0-9]{40}$ ]]

work=$(mktemp -d)
export DOCKER_CONFIG="$work"
logged_in=false
cleanup() {
    if [[ "$logged_in" == true ]]; then
        docker logout docker.io >/dev/null 2>&1 || true
    fi
    rm -f -- "$work/config.json" "$work/push.log"
    rmdir -- "$work"
}
trap cleanup EXIT

repository="docker.io/$DOCKERHUB_USERNAME/$DOCKERHUB_REPOSITORY"
tag="$repository:$GITHUB_SHA"

docker build --pull --tag "$tag" .
docker run --rm "$tag" python -c \
  "import app; config=app.load_config(); assert app.get_response('/readyz', config)[0] == 200; assert app.get_response('/items', config)[0] == 200"

printf '%s\n' "$DOCKERHUB_TOKEN" | docker login docker.io \
  --username "$DOCKERHUB_USERNAME" --password-stdin
logged_in=true
unset DOCKERHUB_TOKEN
docker push "$tag" | tee "$work/push.log"

digest=$(awk '$2 == "digest:" && $3 ~ /^sha256:/ {print $3}' "$work/push.log" | tail -n 1)
if [[ ! "$digest" =~ ^sha256:[a-f0-9]{64}$ ]]; then
    printf '%s\n' 'Could not find a valid registry digest in docker push output.' >&2
    exit 1
fi
printf 'Published %s@%s\n' "$repository" "$digest"
printf 'image_ref=%s@%s\n' "$repository" "$digest" >> "$GITHUB_OUTPUT"
