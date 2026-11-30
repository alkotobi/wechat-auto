#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

CHAT="REPORT"
DAYS="7"
DATE_DAYS="3"
ETA_DAYS="10"
STAFF_COUNT="2"
OUT="data/alerts"
CONFIRM="0"

usage() {
  printf 'usage: %s [--chat NAME] [--days N] [--date-days X] [--eta-days Y] [--staff-count N] [--out DIR] [--dry-run | --confirm]\n' "$0"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --chat) CHAT="$2"; shift 2 ;;
    --days) DAYS="$2"; shift 2 ;;
    --date-days) DATE_DAYS="$2"; shift 2 ;;
    --eta-days) ETA_DAYS="$2"; shift 2 ;;
    --staff-count) STAFF_COUNT="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --confirm) CONFIRM="1"; shift ;;
    --dry-run) CONFIRM="0"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ ! -x ./bin/wechat ]]; then
  printf 'wechat CLI not found at ./bin/wechat; run make build\n' >&2
  exit 1
fi

report_json="$(./bin/wechat alert-report --chat "$CHAT" --days "$DAYS" --date-days "$DATE_DAYS" --eta-days "$ETA_DAYS" --staff-count "$STAFF_COUNT" --out "$OUT")"
report_path="$(printf '%s\n' "$report_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["output"])')"

if [[ "$CONFIRM" == "1" ]]; then
  send_json="$(./bin/wechat send-file "$report_path" --to SOFIA --to merhab --confirm)"
else
  send_json="$(./bin/wechat send-file "$report_path" --to SOFIA --to merhab --dry-run)"
fi

python3 - "$report_json" "$send_json" <<'PY'
import json
import sys
print(json.dumps({"report": json.loads(sys.argv[1]), "send": json.loads(sys.argv[2])}, indent=2, sort_keys=True))
PY
