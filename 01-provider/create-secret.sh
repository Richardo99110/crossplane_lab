kubectl create secret generic aws-secret \
  --context kind-crossplane-lab \
  -n crossplane-system \
  --from-literal=creds="$(printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' \
    "$(aws configure get aws_access_key_id --profile crossplane-lab)" \
    "$(aws configure get aws_secret_access_key --profile crossplane-lab)")"

kubectl get secret aws-secret -n crossplane-system --context kind-crossplane-lab 
kubectl describe secret aws-secret -n crossplane-system --context kind-crossplane-lab 
