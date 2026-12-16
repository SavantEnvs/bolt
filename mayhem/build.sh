#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# Upstream's CMake hard-codes -Ofast -ffast-math -march=native -flto for non-MSVC builds (not
# portable across hosts, and LTO/fast-math fight the sanitizers), so the library is compiled
# directly from the same source list (bolt/CMakeLists.txt): it has no dependencies beyond libm.
LIB_SRCS=(bolt/*.c bolt/boltstd/*.c bolt/boltstd/picomatch/*.c)
OBJ="$SRC/mayhem/obj"     # gitignored (mayhem/.gitignore); upstream's .gitignore also drops *.o/*.a

# compile_lib <dir> <flags...>: every library source -> <dir>/<name>.o, in parallel, then <dir>/libbolt.a
compile_lib() {
  local dir="$1"; shift
  rm -rf "$dir"; mkdir -p "$dir"
  printf '%s\n' "${LIB_SRCS[@]}" | xargs -P "$MAYHEM_JOBS" -I{} sh -c \
    'f="$1"; shift; o="$0/$(echo "$f" | tr / _).o"; exec "$CC" "$@" -std=gnu11 -Ibolt -c "$f" -o "$o"' \
    "$dir" {} "$@"
  rm -f "$dir/libbolt.a"
  ar rcs "$dir/libbolt.a" "$dir"/*.o
}

# 1) The library, instrumented (ASan+UBSan, DWARF 3). One UBSan check is relaxed for the library:
#    nonnull-attribute. bt_buffer_clone_ (bt_buffer.c) memcpy()s from an empty buffer whose data is
#    NULL with length 0 for every module that has no imports, so it would abort on nearly every input.
#    ASan and every other UBSan check stay on and halting.
UBSAN_RELAX="-fno-sanitize=nonnull-attribute"
[ -n "$SANITIZER_FLAGS" ] || UBSAN_RELAX=""
# SanCov on the library AND the harness TUs, unconditionally (also with an empty SANITIZER_FLAGS):
# $LIB_FUZZING_ENGINE on the link line only instruments nothing, and libFuzzer would fuzz blind.
COV_FLAGS="-fsanitize=fuzzer-no-link"
compile_lib "$OBJ/fuzz" $SANITIZER_FLAGS $UBSAN_RELAX $COV_FLAGS $DEBUG_FLAGS -O1
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$OBJ/fuzz/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OBJ/fuzz/standalone_main.o"

# The fuzz_run/fuzz_compile seeds are upstream's tests and examples, which import helper modules by
# file (`import * from "../test"`, "_scope", "_exports"). The harness's read_file serves those from
# memory instead of the disk: embed the upstream files as byte arrays in a generated header.
embed() { # embed <c name> <file>
  printf 'static const unsigned char fuzz_mod_%s[] = {' "$1"
  od -An -v -tx1 "$2" | tr -s ' \n' ' ' | sed 's/ \([0-9a-f][0-9a-f]\)/0x\1,/g'
  printf '};\n'
}
{ echo "/* generated by mayhem/build.sh; do not edit */"
  embed test tests/test.bolt
  embed scope tests/_scope.bolt
  embed exports tests/parser/inference/_exports.bolt
} > "$OBJ/fuzz/fuzz_modules.h"

# 2) Each harness twice: libFuzzer binary + run-once standalone reproducer.
for h in fuzz_run fuzz_compile fuzz_regex; do
  $CC $SANITIZER_FLAGS $COV_FLAGS $DEBUG_FLAGS -O1 -std=gnu11 -Ibolt -I"$OBJ/fuzz" -c "mayhem/harnesses/$h.c" -o "$OBJ/fuzz/$h.o"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OBJ/fuzz/$h.o" "$OBJ/fuzz/lsan_off.o" \
      "$OBJ/fuzz/libbolt.a" -lm -o "$SRC/$h"
  $CXX $SANITIZER_FLAGS $COV_FLAGS $DEBUG_FLAGS "$OBJ/fuzz/standalone_main.o" "$OBJ/fuzz/$h.o" "$OBJ/fuzz/lsan_off.o" \
      "$OBJ/fuzz/libbolt.a" -lm -o "$SRC/$h-standalone"
done

# 3) The test runner: upstream's bolt-cli with normal (uninstrumented) flags; mayhem/test.sh runs
#    tests/all.bolt with it.
compile_lib "$OBJ/test" -O2 $COVERAGE_FLAGS
$CC -O2 $COVERAGE_FLAGS -std=gnu11 -Ibolt bolt-cli/main.c "$OBJ/test/libbolt.a" -lm -o "$SRC/mayhem/obj/bolt-cli"
