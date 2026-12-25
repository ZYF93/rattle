#!/bin/bash
# Run one bootstrap stage. Mirrors rattle/bootstrap.sh stage blocks so each
# GitHub Actions job stays under the 6h limit; rattle/build is carried
# between jobs as an artifact tarball.
# Usage: bootstrap-stage.sh <0|1|2|3|4|5>
set -euo pipefail

stage=${1:-}
case "$stage" in
  0|1|2|3|4|5) ;;
  *) echo "usage: $0 <0|1|2|3|4|5>" >&2; exit 1 ;;
esac

cd "$(dirname "$0")/../../rattle"
source bootstrap/steps.sh

mkdir -p build/stage{1..5}
export ANTT_CACHE_DIR=$PWD/build/stage1/antt-cache

# Start this stage from a clean output folder: the restored artifact
# contains empty folders for later stages, but a resumed or repeated
# stage must never mix stale objects into its result. Earlier stages'
# folders (which this stage reads, and stage 5 diffs against) stay.
if [ "$stage" != 0 ]; then
  rm -rf "build/stage$stage"
  mkdir -p "build/stage$stage"
fi

case "$stage" in
  0)
    build_antt
    generate_sources
    bootstrap/mounts/generate.sh
    ;;
  1)
    compile_with_antt build/stage1/bootstrap
    ;;
  2)
    compile_with_prover build/stage1/bootstrap build/stage2
    # build_image runs cargo --offline, assuming the registry cache from
    # stage 0's build_antt on the same machine. Each stage is a fresh
    # runner and the artifact carries only rattle/build, so fetch the
    # dependencies (serde_json etc.) online first. No --target: build
    # scripts and proc macros also need their host-platform crates.
    # No --locked either: lay_out_image generates the image workspace
    # manifests without an up-to-date Cargo.lock, so --locked refuses
    # ("cannot update the lock file ... because --locked was passed").
    # Plain fetch generates/updates the lock and fills the registry
    # cache that build_image's offline cargo then resolves from.
    lay_out_image
    env -C ../antt cargo fetch \
      --manifest-path "$PWD/$workspace/Cargo.toml"
    build_image
    link build/stage1/bootstrap build/stage2 rattle --image "$image"
    ;;
  3)
    # optimize() parallelises to nproc with no memory bound; cap affinity
    # so a 16 GiB runner does not OOM. nproc respects CPU affinity.
    taskset -c 0,1 bash -c '
      source bootstrap/steps.sh
      export ANTT_CACHE_DIR=$PWD/build/stage1/antt-cache
      optimize build/stage2/rattle build/stage3
    '
    link build/stage2/rattle build/stage3 rattle --image "$image"
    ;;
  4|5)
    prev=$((stage - 1))
    taskset -c 0,1 bash -c "
      source bootstrap/steps.sh
      export ANTT_CACHE_DIR=\$PWD/build/stage1/antt-cache
      optimize build/stage$prev/rattle build/stage$stage -O3 --profile compiler/cli/rattle/profile.txt
    "
    link build/stage$prev/rattle build/stage$stage rattle --image "$image"
    if [ "$stage" = 5 ]; then
      diff --recursive --brief build/stage4 build/stage5
      install build/stage5/rattle build/rattle
      echo "Stages 4 and 5 are equal. The compiler is build/rattle, and no theorem covers it."
      sha256sum build/rattle
    fi
    ;;
esac
