#!/usr/bin/env bash
# Run on the k3s node with Docker and the LutzPath source checkout available.
set -euo pipefail
source_dir=${1:?Usage: import-images.sh path/to/lutz-path [git-ref]}
revision=$(git -C "$source_dir" rev-parse --verify "${2:-HEAD}^{commit}")
build_dir=$(mktemp -d)
trap 'rm -rf -- "$build_dir"' EXIT
git -C "$source_dir" archive "$revision" frontend src | tar -x -C "$build_dir"

images=()
for component in frontend UserService JobApplicationService ReminderService ResumeService; do
  image="localhost/lutzpath/${component,,}:$revision"
  if [[ $component == frontend ]]; then
    docker build --tag "$image" "$build_dir/frontend"
  else
    docker build --tag "$image" --file "$build_dir/src/LutzPath.$component/Dockerfile" "$build_dir/src"
  fi
  images+=("$image")
done

docker save "${images[@]}" | sudo k3s ctr -n k8s.io images import -
printf 'Imported LutzPath %s\n' "$revision"
