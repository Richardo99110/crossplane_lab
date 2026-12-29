#!/usr/bin/env bash
# Undo connect.sh for one member: remove both sides of the constellation
# connection and deregister the roles registered for it.
#
# Run this BEFORE deleting the claim: it reads the member's IDs from the claim.
# Safe to re-run: missing pieces are skipped. Never touches the lead's 'aws'
# monitoring association or other members' connections.
#
# Usage: bash 06-devopsagent/disconnect.sh <claim-name> <namespace>
#   e.g. bash 06-devopsagent/disconnect.sh member-space-a team-a
set -euo pipefail

CLAIM="${1:?usage: disconnect.sh <claim-name> <namespace>}"
NAMESPACE="${2:?usage: disconnect.sh <claim-name> <namespace>}"

KUBE_CONTEXT="kind-crossplane-lab"
export AWS_PROFILE="${AWS_PROFILE:-crossplane-lab}"
REGION="us-east-1"
LEAD_ID="6e921899-6979-4a3b-8926-05f195bca9be"
LEAD_ARN="arn:aws:aidevops:${REGION}:921561099755:agentspace/${LEAD_ID}"

# ---------------------------------------------------------------- helpers

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

clean() {
  local v
  v="$(tr -d '\r')"
  [[ "$v" == "None" ]] && v=""
  printf '%s' "$v"
}

claim_field() {
  kubectl get memberagentspace "$CLAIM" -n "$NAMESPACE" --context "$KUBE_CONTEXT" \
    -o jsonpath="{.status.$1}" | clean
}

find_association() {
  aws devops-agent list-associations --region "$REGION" --agent-space-id "$1" \
    --query "associations[?configuration.agentspace.targetAgentSpaceArn=='$2'] | [0].[associationId,serviceId]" \
    --output text | clean | tr '\t' ' '
}

# deregister-service fails while the service is still associated; the removal
# can take a moment to apply, so retry a few times.
deregister() {
  local svc="$1" attempt
  for attempt in 1 2 3 4 5; do
    if aws devops-agent deregister-service --region "$REGION" --service-id "$svc" >/dev/null 2>&1; then
      log "  deregistered service ${svc}"
      return
    fi
    log "  deregister attempt ${attempt} failed; retrying in 5s"
    sleep 5
  done
  die "could not deregister service ${svc}; check: aws devops-agent list-services --region ${REGION}"
}

# Removes one side and its registration, if present.
#   $1 label   $2 agent space id   $3 target ARN
disconnect_side() {
  local label="$1" space_id="$2" target_arn="$3"
  local existing assoc svc

  log "${label}: ${space_id} -> ${target_arn}"
  existing="$(find_association "$space_id" "$target_arn")"
  if [[ -z "$existing" ]]; then
    log "  no connection found; skipping"
    return
  fi
  read -r assoc svc <<<"$existing"
  [[ -n "$assoc" && -n "$svc" ]] || die "could not parse association: '${existing}'"
  [[ "$svc" != "aws" ]] || die "refusing to touch the 'aws' monitoring association"

  aws devops-agent disassociate-service --region "$REGION" \
    --agent-space-id "$space_id" --association-id "$assoc"
  log "  disassociated ${assoc}"
  deregister "$svc"
}

# ---------------------------------------------------------------- main

log "Reading member values from claim ${NAMESPACE}/${CLAIM}"
MEMBER_ID="$(claim_field agentSpaceId)"
MEMBER_ARN="$(claim_field agentSpaceArn)"
[[ -n "$MEMBER_ID" && -n "$MEMBER_ARN" ]] \
  || die "claim status is incomplete or the claim is gone"
log "  member: ${MEMBER_ID}"

disconnect_side "Member side" "$MEMBER_ID" "$LEAD_ARN"
disconnect_side "Lead side"   "$LEAD_ID"   "$MEMBER_ARN"

log "Remaining associations on lead-agent-space:"
aws devops-agent list-associations --region "$REGION" --agent-space-id "$LEAD_ID" \
  --query "associations[].{service:serviceId,status:status}" --output table
log "Done. You can now delete the claim."
