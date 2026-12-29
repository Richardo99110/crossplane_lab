#!/usr/bin/env bash
# Connect a member Agent Space (created by a MemberAgentSpace claim) to
# lead-agent-space as a constellation (lead <-> member).
#
# Crossplane can't create constellation associations yet, so this script does
# that part with the AWS CLI. Crossplane does NOT track what this script creates:
# run disconnect.sh BEFORE deleting the claim.
#
# Safe to re-run: an existing connection side is detected and left alone.
#
# Usage: bash 06-devopsagent/connect.sh <claim-name> <namespace>
#   e.g. bash 06-devopsagent/connect.sh member-space-a team-a
set -euo pipefail

CLAIM="${1:?usage: connect.sh <claim-name> <namespace>}"
NAMESPACE="${2:?usage: connect.sh <claim-name> <namespace>}"

KUBE_CONTEXT="kind-crossplane-lab"
export AWS_PROFILE="${AWS_PROFILE:-crossplane-lab}"
REGION="us-east-1"
LEAD_ID="6e921899-6979-4a3b-8926-05f195bca9be"
LEAD_ARN="arn:aws:aidevops:${REGION}:921561099755:agentspace/${LEAD_ID}"
LEAD_ROLE_NAME="crossplane-lab-lead-constellation"

# ---------------------------------------------------------------- helpers

log() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# The AWS CLI on Windows can end text output with \r, and prints "None" when a
# query matches nothing. Normalize both to plain values / empty strings.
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

# Prints "<associationId> <serviceId>" for the constellation association on
# agent space $1 that targets ARN $2, or nothing if there is none.
find_association() {
  aws devops-agent list-associations --region "$REGION" --agent-space-id "$1" \
    --query "associations[?configuration.agentspace.targetAgentSpaceArn=='$2'] | [0].[associationId,serviceId]" \
    --output text | clean | tr '\t' ' '
}

# Registers role ARN $1 as an agentspace service named $2; prints the serviceId.
register_role() {
  aws devops-agent register-service --region "$REGION" \
    --service agentspace \
    --name "$2" \
    --service-details "{\"agentspace\":{\"assumableRoleArn\":\"$1\"}}" \
    --query serviceId --output text | clean
}

# Creates one side of the connection; prints the association status.
#   $1 agent space id   $2 service id   $3 target ARN   $4 relationshipType
# relationshipType names the TARGET's role (verified in the console):
#   member side -> "lead", lead side -> "member".
associate() {
  aws devops-agent associate-service --region "$REGION" \
    --agent-space-id "$1" \
    --service-id "$2" \
    --configuration "{\"agentspace\":{\"targetAgentSpaceArn\":\"$3\",\"relationshipType\":\"$4\"}}" \
    --query association.status --output text | clean
}

# Creates one side unless it already exists.
#   $1 label   $2 agent space id   $3 target ARN   $4 relationshipType
#   $5 role ARN to register   $6 registration name
connect_side() {
  local label="$1" space_id="$2" target_arn="$3" rel="$4" role_arn="$5" reg_name="$6"
  local existing svc status

  log "${label}: ${space_id} -> ${target_arn} (relationshipType=${rel})"
  existing="$(find_association "$space_id" "$target_arn")"
  if [[ -n "$existing" ]]; then
    log "  already connected (associationId serviceId: ${existing}); skipping"
    return
  fi

  # One registration per connection side: associate-service overwrites an
  # existing association that uses the same serviceId on that agent space.
  log "  registering ${role_arn} as '${reg_name}'"
  svc="$(register_role "$role_arn" "$reg_name")"
  [[ -n "$svc" ]] || die "register-service returned no serviceId"
  [[ "$svc" != "aws" ]] || die "refusing to use serviceId 'aws' (the monitoring association)"
  log "  serviceId: ${svc}"

  status="$(associate "$space_id" "$svc" "$target_arn" "$rel")"
  log "  associated, status: ${status}"
}

# ---------------------------------------------------------------- main

log "Reading member values from claim ${NAMESPACE}/${CLAIM}"
MEMBER_ID="$(claim_field agentSpaceId)"
MEMBER_ARN="$(claim_field agentSpaceArn)"
MEMBER_ROLE_ARN="$(claim_field constellationRoleArn)"
[[ -n "$MEMBER_ID" && -n "$MEMBER_ARN" && -n "$MEMBER_ROLE_ARN" ]] \
  || die "claim status is incomplete; wait until the claim is READY"
log "  member: ${MEMBER_ID}"
log "  member role: ${MEMBER_ROLE_ARN}"

log "Looking up lead role ${LEAD_ROLE_NAME}"
if ! LEAD_ROLE_ARN="$(aws iam get-role --role-name "$LEAD_ROLE_NAME" --query Role.Arn --output text | clean)" \
   || [[ -z "$LEAD_ROLE_ARN" ]]; then
  die "lead role not found; apply 06-devopsagent/lead-constellation-role.yaml first"
fi
log "  lead role: ${LEAD_ROLE_ARN}"

connect_side "Member side" "$MEMBER_ID" "$LEAD_ARN"   "lead"   "$MEMBER_ROLE_ARN" "${CLAIM}-to-lead"
connect_side "Lead side"   "$LEAD_ID"   "$MEMBER_ARN" "member" "$LEAD_ROLE_ARN"   "lead-to-${CLAIM}"

log "Result (status 'valid' on both sides = connected; check the console for Active)"
for space in "$MEMBER_ID" "$LEAD_ID"; do
  aws devops-agent list-associations --region "$REGION" --agent-space-id "$space" \
    --query "associations[?configuration.agentspace].{space:agentSpaceId,target:configuration.agentspace.targetAgentSpaceName,relationshipType:configuration.agentspace.relationshipType,status:status}" \
    --output table
done
