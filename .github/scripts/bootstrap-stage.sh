#!/bin/bash
# Run one bootstrap stage. Mirrors rattle/bootstrap.sh stage blocks so each
# GitHub Actions job stays under the 6h limit; rattle/build is carried
# between jobs as an artifact tarball.
# Usage: bootstrap-stage.sh <0|1|2|3|4|5>
set -euo pipefail

stage=$1
cd "$(dirname "$0")/../../rattle"
source bootstrap/steps.sh

mkdir -p build/stage{1..5}
export ANTT_CACHE_DIR=$PWD/build/stage1/antt-cache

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
  *)
    echo "unknown stage: $stage" >&2
    exit 1
    ;;
esac
