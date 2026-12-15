#!/usr/bin/env bash
#
# Runs one named rules bulk-edit scenario on N Kibana instances in parallel.
# Thin wrapper over parallel_bulk_action.sh (ACTION=edit) that builds the edit body.
#
# SCENARIO (required):
#   E1  add_tags                      -> bulkEdit, denormalize only
#   E2  set_rule_actions (1 connector) -> bulkEdit, validate + denormalize
#   E3  set_investigation_fields       -> bulkEditRuleParams
#   E6  set_rule_actions (connector + cases system action)
#
# RUN_ID (optional): unique suffix baked into the edit so it is never a no-op
#   (default: epoch seconds). Use a different value for every run.
# CONNECTOR_ID (optional): default server-log-connector.
# All other env vars (PARALLEL_ENV_FILE, QUERY, SELECT, DRY_RUN) pass through to
# parallel_bulk_action.sh.
#
# Usage:
#   SCENARIO=E1 ./parallel_bulk_edit.sh
#   SCENARIO=E2 RUN_ID=r2 ./parallel_bulk_edit.sh
#
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCENARIO="${SCENARIO:-}"
RUN_ID="${RUN_ID:-$(date +%s)}"
CONNECTOR_ID="${CONNECTOR_ID:-server-log-connector}"

EDIT_BODY="$(
  SCENARIO="$SCENARIO" RUN_ID="$RUN_ID" CONNECTOR_ID="$CONNECTOR_ID" python3 - <<'PY'
import json, os, sys

scenario, run, connector = os.environ["SCENARIO"], os.environ["RUN_ID"], os.environ["CONNECTOR_ID"]

log_action = {
    "id": connector,
    "group": "default",
    "params": {"level": "info", "message": f"bench {run}"},
    "frequency": {"summary": True, "notifyWhen": "onActiveAlert", "throttle": None},
}
cases_action = {
    "id": "system-connector-.cases",
    "params": {
        "subAction": "run",
        "subActionParams": {
            "timeWindow": "7d",
            "reopenClosedCases": False,
            "groupingBy": ["@timestamp"],
            "templateId": None,
            "templateVersion": None,
        },
    },
}

ops = {
    "E1": [{"type": "add_tags", "value": [f"bench-{run}"]}],
    "E2": [{"type": "set_rule_actions", "value": {"actions": [log_action]}}],
    "E3": [{"type": "set_investigation_fields", "value": {"field_names": [f"bench.{run}"]}}],
    "E6": [{"type": "set_rule_actions", "value": {"actions": [log_action, cases_action]}}],
}

if scenario not in ops:
    sys.exit(f"SCENARIO must be one of {sorted(ops)} (got '{scenario}')")
print(json.dumps(ops[scenario], separators=(",", ":")))
PY
)" || exit 2

echo "Scenario ${SCENARIO} run=${RUN_ID}"
exec env ACTION=edit EDIT_BODY="$EDIT_BODY" "${SCRIPT_DIR}/parallel_bulk_action.sh"
