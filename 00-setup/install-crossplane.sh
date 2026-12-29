#!/usr/bin/env bash
set -euo pipefail

KUBE_CONTEXT="kind-crossplane-lab"
REPO_ALIAS="crossplane-stable"
REPO_URL="https://charts.crossplane.io/stable"
CHART_NAME="crossplane"
RELEASE_NAME="crossplane"
NAMESPACE="crossplane-system"
CROSSPLANE_VER="1.20.0"

helm repo add "${REPO_ALIAS}" "${REPO_URL}"
helm repo update

helm upgrade --install "${RELEASE_NAME}" "${REPO_ALIAS}/${CHART_NAME}" --kube-context "${KUBE_CONTEXT}" --namespace "${NAMESPACE}" --create-namespace --version "${CROSSPLANE_VER}" --wait

helm list --kube-context "${KUBE_CONTEXT}" -n "${NAMESPACE}"
kubectl --context "${KUBE_CONTEXT}" get pods -n "${NAMESPACE}"