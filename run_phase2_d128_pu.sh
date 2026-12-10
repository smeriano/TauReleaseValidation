#!/usr/bin/env bash
set -uo pipefail

# ============================================================
# Campaign configuration
# ============================================================

TARGET_REL="CMSSW_20_1_0_pre3"
REF_REL="CMSSW_20_0_0_patch1"

# GT and production labels shown in the campaign announcement.
TARGET_GT="150X_mcRun4_realistic_v1"
REF_GT="150X_mcRun4_realistic_v1"
GEOM="D128"

# Select this campaign's standard full-chain productions.
TARGET_FILTER="${TARGET_REL}-PU_${TARGET_GT}_STD_${GEOM}_RegeneratedGS_PU_20260903_192421_RV19-"
REF_FILTER="${REF_REL}-PU_${REF_GT}_STD_${GEOM}_RegeneratedGS_PU_16Aug26-"

DRY_OUTDIR="tau_relval_auto_outputs_20_1_0_pre3_vs_20_0_0_patch1_D128_PU_dryrun"
OUTDIR="tau_relval_auto_outputs_MC_20_1_0_pre3_vs_20_0_0_patch1_D128_PU"

DRY_RUN="${DRY_RUN:-1}"
FORCE="${FORCE:-0}"

RUNTYPES=(ZMM ZEE ZTT TTbar)
PILEUPS=(PU)

MVAIDS=(
  deepTauIDv2p5VSe
  deepTauIDv2p5VSmu
  deepTauIDv2p5VSjet
)

for OPTION in DRY_RUN FORCE; do
  case "${!OPTION}" in
    0|1) ;;
    *)
      echo "ERROR: ${OPTION} must be 0 or 1." >&2
      exit 1
      ;;
  esac
done

FORCE_ARGS=()
if [[ "${FORCE}" == "1" ]]; then
  FORCE_ARGS+=(--force)
fi

# ============================================================
# Set up the target CMSSW environment
# ============================================================

cd "/eos/user/s/smeriano/UCLouvain/TAU_RELVAL/${TARGET_REL}/src/TauReleaseValidation_Phase2_D128_PU" || exit 1

if ! command -v scram >/dev/null 2>&1; then
  source /cvmfs/cms.cern.ch/cmsset_default.sh || exit 1
fi

RUNTIME="$(scram runtime -sh)" || exit 1
eval "${RUNTIME}" || exit 1

if [[ "${CMSSW_VERSION:-}" != "${TARGET_REL}" ]]; then
  echo "ERROR: expected ${TARGET_REL}, found ${CMSSW_VERSION:-unset}" >&2
  exit 1
fi

python3 -m py_compile tau_relval_auto_compare.py || exit 1

echo
echo "============================================================"
echo "Campaign configuration"
echo "============================================================"
echo "Target release:          ${TARGET_REL}"
echo "Reference release:       ${REF_REL}"
echo "Required target GT label: ${TARGET_GT}"
echo "Required ref GT label:    ${REF_GT}"
echo "Dry-run outdir:          ${DRY_OUTDIR}"
echo "Production outdir:       ${OUTDIR}"
echo "Geometry:                ${GEOM}"
echo "Target filter:           ${TARGET_FILTER}"
echo "Reference filter:        ${REF_FILTER}"
echo "Samples:                 ${RUNTYPES[*]}"
echo "Pileup selections:       ${PILEUPS[*]}"
echo "DeepTau IDs:             ${MVAIDS[*]}"
echo "Dry-run only:            ${DRY_RUN}"
echo "Force regeneration:      ${FORCE}"

if [[ "${TARGET_GT}" != "${REF_GT}" ]]; then
  echo "NOTE: target and reference dataset GT labels differ."
  echo "Confirm production conditions before describing this as a same-GT comparison."
fi

# Strict processed-dataset prefixes select the release, GT, geometry, PU
# and campaign production. Dataset -vN remains free for version fallback.
# --produce-gt supplies a shared producer naming argument with --exact;
# each input dataset retains its original reconstruction conditions.
COMMON_ARGS=(
  --target-release "${TARGET_REL}"
  --ref-release "${REF_REL}"
  --runtype "${RUNTYPES[@]}"
  --pileups "${PILEUPS[@]}"
  --data-format MINIAODSIM
  --only-gen RegeneratedGS
  --strict-geometry
  --target-contains "${TARGET_FILTER}"
  --ref-contains "${REF_FILTER}"
  --produce-gt "${TARGET_GT}"
  --reject-contains GPUvsCPU G4VECGEOM RV286 FastSIM FastSim FullSim ReHLT RecoOnly HI HIN BPH
  --mvaid "${MVAIDS[0]}"
  --mvaid "${MVAIDS[1]}"
  --mvaid "${MVAIDS[2]}"
)

# Require exactly one row per requested sample/pileup combination.
# --keep-going can otherwise return zero despite failed comparisons.
check_status() {
  python3 - "$1" "$2" "${RUNTYPES[*]}" "${PILEUPS[*]}" <<'PY'
import csv
import itertools
import sys

path, required_status, runtypes, pileups = sys.argv[1:]
expected = set(itertools.product(runtypes.split(), pileups.split()))

try:
    with open(path, encoding="utf-8") as stream:
        rows = list(csv.DictReader(stream, delimiter="\t"))
except OSError as error:
    print(f"ERROR: cannot read {path}: {error}", file=sys.stderr)
    sys.exit(1)

actual = [(row.get("runtype"), row.get("pileup")) for row in rows]
failed = [row for row in rows if row.get("status") != required_status]

if len(rows) != len(expected) or set(actual) != expected or failed:
    print(
        f"ERROR: expected {len(expected)} distinct comparisons "
        f"with status {required_status}; inspect {path}.",
        file=sys.stderr,
    )
    for runtype, pileup in sorted(expected - set(actual)):
        print(f"  Missing: {runtype} {pileup}", file=sys.stderr)
    for row in failed:
        print(
            f"  {row.get('runtype')} {row.get('pileup')}: "
            f"{row.get('status')} {row.get('detail', '')}",
            file=sys.stderr,
        )
    sys.exit(1)
PY
}

show_status() {
  if command -v column >/dev/null 2>&1; then
    column -t -s $'\t' "$1" || cat "$1"
  else
    cat "$1"
  fi
}

# ============================================================
# Dry run: discover and check candidate dataset pairs
# ============================================================

python3 tau_relval_auto_compare.py \
  "${COMMON_ARGS[@]}" \
  --dry-run \
  --outdir "${DRY_OUTDIR}"

DRY_STATUS=$?
if [[ "${DRY_STATUS}" -ne 0 ]]; then
  echo "ERROR: dry-run failed; stopping." >&2
  echo "Check that matching datasets exist for both configured releases and GT labels." >&2
  exit "${DRY_STATUS}"
fi

check_status "${DRY_OUTDIR}/status.tsv" DRY_RUN || exit 1
show_status "${DRY_OUTDIR}/status.tsv"

if [[ "${DRY_RUN}" == "1" ]]; then
  echo
  echo "Dry-run complete. Inspect the candidate pairs before production."
  echo "Production: DRY_RUN=0 bash run_phase2_d128_pu.sh"
  exit 0
fi

# ============================================================
# Production: use exactly the same selection filters
# ============================================================

python3 tau_relval_auto_compare.py \
  "${COMMON_ARGS[@]}" \
  --keep-going \
  "${FORCE_ARGS[@]}" \
  --outdir "${OUTDIR}"

RUN_STATUS=$?
if [[ "${RUN_STATUS}" -eq 0 ]]; then
  check_status "${OUTDIR}/status.tsv" OK
  RUN_STATUS=$?
fi

# ============================================================
# Summary
# ============================================================

if [[ -f "${OUTDIR}/status.tsv" ]]; then
  echo
  echo "Status:"
  show_status "${OUTDIR}/status.tsv"
fi

if [[ -d "${OUTDIR}/plots" ]]; then
  echo
  echo "Plot folders:"
  find "${OUTDIR}/plots" -maxdepth 1 -type d | sort

  echo
  echo "PNG count:"
  find "${OUTDIR}/plots" -name '*.png' | wc -l
fi

echo
echo "Tarballs:"
ls -lh "${OUTDIR}/tars/"*.tar.gz 2>/dev/null || true

echo
if [[ "${RUN_STATUS}" -eq 0 ]]; then
  echo "All requested comparisons completed successfully."
else
  echo "ERROR: validation is incomplete; inspect the status table and logs." >&2
fi

exit "${RUN_STATUS}"
