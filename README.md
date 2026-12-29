# crossplane_lab (Crossplane v1)

A hands-on lab for learning how to use [Crossplane](https://docs.crossplane.io/) on Kubernetes to deploy infrastructure to AWS.

The goal is to learn how to write the core Crossplane files (XRDs, Compositions, and claims) and use them to create real resources in AWS.

This branch uses **Crossplane 1.20.0** to match the version used at work. The Crossplane v2 version of this lab is on the `v2` branch.

## How this lab works

- **Crossplane runs locally** in a [kind](https://kind.sigs.k8s.io/) cluster on this machine. No EKS cluster is needed.
- **Resources are created in AWS.** Crossplane, running in the local cluster, calls the AWS APIs using an IAM user's credentials. The cluster is where Crossplane runs, and AWS is where the infrastructure gets created. EKS would only change where Crossplane runs.

All commands are for **Git Bash** on Windows.

### The Crossplane v1 model

| Piece | Scope | What it does |
|---|---|---|
| Managed resource (MR) | Cluster | One real AWS resource, e.g. a `Bucket` |
| XRD | Cluster | Defines your own API, e.g. `XBucket`, plus a claim type |
| Composition | Cluster | A template: which MRs to create for that API |
| Composite resource (XR) | Cluster | One instance of your API. Owns the composed MRs |
| Claim | **Namespace** | How users request an XR from their own namespace |

In v1, everything except claims is cluster-scoped. Users normally create a claim in their namespace, and Crossplane creates the matching cluster-scoped XR, which creates the MRs.

```
Claim (namespaced)  →  XR (cluster-scoped)  →  MRs (cluster-scoped)  →  AWS
```

### How v1 differs from v2

| | v1 (this branch) | v2 (`v2` branch) |
|---|---|---|
| Managed resources | Cluster-scoped, `*.aws.upbound.io` | Namespaced, `*.aws.m.upbound.io` |
| Provider config | `ProviderConfig.aws.upbound.io` (cluster-scoped) | `ClusterProviderConfig` or namespaced `ProviderConfig` in `aws.m.upbound.io` |
| `providerConfigRef` | `name` only | `kind` + `name` |
| XRD | `apiextensions.crossplane.io/v1`, with `claimNames` | `apiextensions.crossplane.io/v2`, with `scope` |
| Claims | The normal way to request resources | Legacy only (`scope: LegacyCluster`) |
| Composition | `mode: Pipeline` (recommended) or legacy `mode: Resources` with inline `patches:` | `mode: Pipeline` only |

## Roadmap

| Step | Topic | Status |
|------|-------|--------|
| 1 | Tooling, local cluster, and AWS credentials | Done |
| 2 | Install Crossplane 1.20.0 with Helm | Done |
| 3 | Install the AWS S3 provider, credentials Secret, and `ProviderConfig` | Done (provider v2.11.0) |
| 4 | Create a managed resource (S3 bucket) | Done |
| 5 | Write an XRD with a claim type | Done |
| 6 | Write a Composition (Pipeline mode, plus a look at legacy Resources mode) | Done (function-patch-and-transform v0.11.4) |
| 7 | Create a claim and inspect its XR and MRs | Done |
| 8 | AWS DevOps Agent: member Agent Space in a constellation with `lead-agent-space` | Done (devopsagent + IAM providers v2.11.0) |

## Repository layout

```
crossplane_lab/
  setup.rc                      # shell env vars for the lab (no secrets)
  00-setup/
    kind-config.yaml            # kind cluster definition
    install-crossplane.sh       # installs Crossplane 1.20.0 with Helm
  01-provider/
    provider.yaml               # AWS S3 provider
    create-secret.sh            # creates the credentials Secret (no keys in the file)
    provider-config.yaml        # tells the provider which Secret to use
  02-managed/
    bucket.yaml                 # a raw S3 bucket managed resource
  03-xrd/
    xbucket-xrd.yaml            # XBucket XR type + BucketClaim claim type
    test-claim.yaml             # claim used to test validation (dry run)
  04-composition/
    function.yaml               # function-patch-and-transform
    xbucket-composition.yaml    # XBucket → S3 Bucket template
  05-claims/
    team-a-bucket.yaml          # an app team's BucketClaim
  06-devopsagent/
    providers.yaml                       # devopsagent + IAM providers
    lead-constellation-role.yaml         # lead side's constellation role (standalone MRs)
    member-agentspace-xrd.yaml           # XMemberAgentSpace + MemberAgentSpace claim
    member-agentspace-composition.yaml   # AgentSpace + constellation Role + attachment
    member-agentspace-claim.yaml         # a member Agent Space request
    connect.sh                           # AWS CLI: create both constellation sides
    disconnect.sh                        # AWS CLI: remove both sides (run before deleting the claim)
```

---

## Step 1: Tooling, local cluster, and AWS credentials

### 1.1 Install the tools

Git Bash can run `winget`. Install the tools, then **close and reopen Git Bash** so they're on your PATH:

```bash
winget install Docker.DockerDesktop
winget install Kubernetes.kind
winget install Kubernetes.kubectl
winget install Helm.Helm
winget install Amazon.AWSCLI
```

Start Docker Desktop, then check each tool:

```bash
docker version
kind version
kubectl version --client
helm version
aws --version
```

| Tool | What it does |
|------|--------------|
| Docker | Runs the containers that kind uses as Kubernetes nodes |
| kind | Creates and deletes local clusters ("Kubernetes IN Docker") |
| kubectl | Talks to a running cluster's API server to create, read, update, and delete objects |
| Helm | Installs packaged applications (charts); used to install Crossplane |
| AWS CLI | Manages AWS credentials and checks resources in your account |

### 1.2 Create the kind cluster

[`00-setup/kind-config.yaml`](00-setup/kind-config.yaml):

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: crossplane-lab
nodes:
  - role: control-plane
```

```bash
kind create cluster --config 00-setup/kind-config.yaml
kubectl cluster-info --context kind-crossplane-lab
kubectl get nodes
```

The node should show `Ready` after about a minute. To delete the cluster:

```bash
kind delete cluster --name crossplane-lab
```

#### Understanding the config file

- **`apiVersion` and `kind`** work as a pair to identify a YAML file's schema. `apiVersion` names an API group and version. `kind` picks one object type within that group. Here, `kind.x-k8s.io/v1alpha4` is kind's config format, and `Cluster` is the type. This has nothing to do with the Crossplane version.

  | apiVersion | kind | What it is |
  |---|---|---|
  | `kind.x-k8s.io/v1alpha4` | `Cluster` | kind's cluster config |
  | `apiextensions.crossplane.io/v1` | `CompositeResourceDefinition` | a Crossplane v1 XRD |
  | `s3.aws.upbound.io/v1beta2` | `Bucket` | an S3 bucket managed resource |

- **`nodes`** lists the cluster's machines. kind runs each node as a Docker container.
  - A **control-plane** node runs the core components: the API server (what kubectl talks to), etcd (the database of all objects), the scheduler, and the controllers.
  - A **worker** node runs workloads.
  - With a single node, kind lets the control-plane node run workloads too.
- **kind vs kubectl:** kind manages whether a cluster exists. kubectl manages what's inside it. They connect through `~/.kube/config`, where kind adds a context named `kind-crossplane-lab`.

#### What kind runs in Docker

- **Container names:** `<cluster-name>-<role>`, so this cluster's node is `crossplane-lab-control-plane`. That's also the node name in `kubectl get nodes`.
- **The `kindest/node` image:** prebuilt and published by the kind project on Docker Hub. Each kind release has a built-in default tag, which sets the Kubernetes version. Docker pulled it on the first `kind create cluster`, because the config sets no `image:`. The `apiVersion` plays no part in this.
- **What's inside:** containerd, kubelet, and kubeadm. Pods run as containers **inside** the node container, so `docker ps` shows only the node:

  ```bash
  docker ps
  docker exec crossplane-lab-control-plane crictl ps
  docker image ls kindest/node
  ```

- **Pinning the Kubernetes version (optional):** add `image: kindest/node:v1.xx.x@sha256:...` under the node, with a tag and digest from the [kind release notes](https://github.com/kubernetes-sigs/kind/releases). It applies only when the cluster is created.

### 1.3 AWS credentials

1. Create or choose an IAM user for the lab. This lab uses **`test_user`**, a member of the IAM group **`admin`**, which has the `AdministratorAccess` policy. The user has no policies attached directly, so `aws iam list-attached-user-policies` returns an empty list. Check its groups with `aws iam list-groups-for-user --user-name test_user`.
2. Create an access key and add it as a named profile, `crossplane-lab`, in `~/.aws/credentials`. The profile name and the IAM user name are independent:

   ```ini
   [crossplane-lab]
   aws_access_key_id = YOUR_ACCESS_KEY_ID
   aws_secret_access_key = YOUR_SECRET_ACCESS_KEY
   ```

3. Load the lab variables from [`setup.rc`](setup.rc) in each new Git Bash session:

   ```bash
   source setup.rc
   ```

4. Confirm the CLI uses the lab user:

   ```bash
   aws sts get-caller-identity --profile crossplane-lab   # Arn should end in user/test_user
   ```

Credentials never go in this repo. Step 3 copies only the `crossplane-lab` profile's keys into a Kubernetes Secret.

**Accepted risk for this personal lab:** because the keys belong to an admin user, Crossplane has full control of the AWS account. A manifest mistake can affect anything in the account, and anyone who can read the Secret gets admin access. At work, give Crossplane a separate IAM user or role with a policy scoped to what it manages, and keep admin credentials for people.

### Git Bash tips

- If an interactive command such as `aws configure` hangs, prefix it with `winpty`.
- If a tool shows "command not found" after installing, restart Git Bash.
- Shell scripts need Unix (LF) line endings. Windows (CRLF) endings cause errors like `set: pipefail: invalid option`.

---

## Step 2: Install Crossplane 1.20.0 with Helm

This step installs **Crossplane core**: the engine that adds XRDs, Compositions, claims, and package management to Kubernetes. Nothing AWS-specific is installed yet.

| Layer | What it does | How it gets installed |
|---|---|---|
| Crossplane core (step 2) | Adds XRDs, Compositions, and package management | Helm chart |
| Provider, e.g. AWS S3 (step 3) | Talks to a cloud API; adds types like `Bucket` | `Provider` YAML applied with kubectl |
| Function, e.g. patch-and-transform (step 6) | Runs logic in a Composition pipeline | `Function` YAML applied with kubectl |

### 2.1 Helm concepts

- **Chart:** a package of Kubernetes YAML templates.
- **Repo:** a web location where charts are published.
- **Release:** one installed copy of a chart in a cluster, with a name you choose.

```bash
helm repo add crossplane-stable https://charts.crossplane.io/stable
helm repo update
```

| Command | What it downloads |
|---|---|
| `helm repo add` | Saves a local alias for the URL, and fetches the repo index once |
| `helm repo update` | Refreshes the index of every saved repo |
| `helm search repo` | Nothing. It reads the cached index |
| `helm install` / `helm pull` | The chart itself (`.tgz`) for a specific version |

- The repo alias (`crossplane-stable`) exists only on your machine, and any name works. Matching the docs' name avoids editing copied commands.
- `helm repo list` and `helm repo remove <alias>` manage saved repos.
- Charts published to OCI registries skip `repo add`: `helm install my-release oci://registry.example.com/charts/mychart --version 1.2.3`.

```bash
helm install crossplane crossplane-stable/crossplane ...
#            ^^^^^^^^^^ ^^^^^^^^^^^^^^^^^ ^^^^^^^^^^
#            release    repo alias        chart name
```

The release name is yours to choose. The chart name is set by the publisher.

### 2.2 Choose and pin a version

```bash
helm search repo crossplane-stable/crossplane --versions | grep ' 1\.20\.'
```

The 1.x line ends at 1.20.x, and the next release is 2.0.0. This lab pins **1.20.0** to match work. Later 1.20 patches contain bug fixes.

### 2.3 Install with the script

[`00-setup/install-crossplane.sh`](00-setup/install-crossplane.sh):

```bash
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

helm upgrade --install "${RELEASE_NAME}" "${REPO_ALIAS}/${CHART_NAME}" \
  --kube-context "${KUBE_CONTEXT}" \
  --namespace "${NAMESPACE}" \
  --create-namespace \
  --version "${CROSSPLANE_VER}" \
  --wait

helm list --kube-context "${KUBE_CONTEXT}" -n "${NAMESPACE}"
kubectl --context "${KUBE_CONTEXT}" get pods -n "${NAMESPACE}"
```

```bash
bash 00-setup/install-crossplane.sh
```

- `set -euo pipefail` stops the script at the first error.
- `helm upgrade --install` installs on the first run and upgrades on later runs, so the script is safe to re-run.
- `--kube-context` / `--context` pin the target cluster.
- `--create-namespace` creates `crossplane-system` if it's missing.
- `--wait` makes Helm wait until the pods are ready.

Helm can't safely downgrade from Crossplane v2 to v1, because v2 changed Crossplane's own CRDs. To switch from v2, delete all managed resources, recreate the cluster, and run this script.

### 2.4 Namespaces

A namespace is a real object in the cluster that groups other objects. It's not a local alias.

- **Names:** lowercase letters, numbers, and `-`, at most 63 characters, not starting with `kube-`. `crossplane-system` is the conventional name that Crossplane's docs assume.
- **Built-in namespaces:**

  | Namespace | Purpose |
  |---|---|
  | `default` | Where objects go if no namespace is given |
  | `kube-system` | Kubernetes' own components |
  | `kube-public` | Data readable by everyone; rarely used |
  | `kube-node-lease` | Node heartbeat records |
  | `local-path-storage` | kind only: a local disk provisioner |

- **Membership:** an object **exists in** a namespace through its `metadata.namespace` field. The namespace isn't a physical location. Pods from different namespaces run side by side on the same node.
- An object's namespace is fixed at creation. Names only need to be unique within a namespace.
- Namespaces scope permissions and quotas. Deleting a namespace deletes everything in it.
- Some objects are cluster-scoped: nodes, namespaces, XRDs, Compositions, and, **in v1, managed resources and XRs**. List each group with `kubectl api-resources --namespaced=true` or `--namespaced=false`.
- **Namespaces vs labels:** labels are the tagging feature, like AWS tags. An object can have many labels, and they can change. Namespaces are closer to separate environments with their own rules.

Optionally, define the namespace in YAML and apply it before the Helm install. `kubectl apply` is safe to re-run, while `kubectl create namespace` fails with `AlreadyExists`:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: crossplane-system
```

### 2.5 How the install reaches the cluster

1. **Helm picks the cluster** from the current context in `~/.kube/config`, or from `--kube-context`.
2. **Helm renders the chart** into plain Kubernetes YAML.
3. **Helm sends the YAML to the API server**, like `kubectl apply`.
4. **The Deployment controller** creates the pods.
5. **The scheduler** chooses a node. With one node, the choice is automatic.
6. **The kubelet** on that node pulls the Crossplane image and starts it.

The chart contains YAML. The engine is a container image pulled by the node.

```bash
kubectl config current-context
helm get manifest crossplane -n crossplane-system | grep '^kind:' | sort | uniq -c
kubectl get pods -n crossplane-system -o wide   # NODE = crossplane-lab-control-plane
```

### 2.6 Multiple clusters (kubeconfig contexts)

Helm and kubectl target the **current context**. Each kubeconfig file has exactly one.

```bash
kubectl config get-contexts                     # * marks the current one
kubectl config use-context kind-crossplane-lab  # switch (affects all terminals)
```

- **Per command (safest):** `helm --kube-context <ctx>` or `kubectl --context <ctx>`.
- **Per terminal:** `export KUBECONFIG=~/.kube/lab-config` uses a separate kubeconfig file with its own current context.

`kind create cluster`, `minikube start`, and `aws eks update-kubeconfig` all switch the current context automatically. `kubectl config set-context` doesn't. Run `kubectl config current-context` before installing or deleting anything.

### 2.7 Verify the install

```bash
helm list -n crossplane-system
kubectl get pods -n crossplane-system
kubectl api-resources | grep crossplane
```

Expected pods, both `Running`:

- `crossplane-...`: the core controller.
- `crossplane-rbac-manager-...`: manages permissions for providers.

| | `helm list` | `kubectl get pods` |
|---|---|---|
| Shows | Helm releases | Pods |
| Scope | Only things Helm installed | Every pod, in any state |
| Health | `deployed` only means Helm applied the YAML | Shows whether containers actually run |

Both default to the current context's namespace. Use `-n <namespace>` or `-A` for all. Helm stores each release revision as a Secret, used by `helm history` and `helm rollback`:

```bash
kubectl get secrets -n crossplane-system -l owner=helm
helm history crossplane -n crossplane-system
```

---

## Step 3: AWS S3 provider, credentials Secret, and ProviderConfig

| Object | Question it answers | File |
|---|---|---|
| `Provider` | Which cloud APIs can Crossplane talk to? | [`01-provider/provider.yaml`](01-provider/provider.yaml) |
| `Secret` | What are the AWS keys? | [`01-provider/create-secret.sh`](01-provider/create-secret.sh) |
| `ProviderConfig` | Which Secret should the provider log in with? | [`01-provider/provider-config.yaml`](01-provider/provider-config.yaml) |

### 3.1 Install the S3 provider

```yaml
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: crossplane-contrib-provider-aws-s3
spec:
  package: xpkg.crossplane.io/crossplane-contrib/provider-aws-s3:v2.11.0
```

```bash
kubectl apply -f 01-provider/provider.yaml --context kind-crossplane-lab
kubectl get providers --context kind-crossplane-lab -w   # Ctrl+C when INSTALLED and HEALTHY are True
```

Two providers appear:

| Provider | Role |
|---|---|
| `crossplane-contrib-provider-aws-s3` | The one requested. Adds the S3 types |
| `crossplane-contrib-provider-family-aws` | Installed automatically. Handles AWS authentication for every AWS provider |

- `spec.package` is a container image in Crossplane's package registry. Crossplane downloads it and runs it as a pod in `crossplane-system`. Provider pods don't appear in `helm list`.
- `metadata.name` is only the object's name in the cluster. `crossplane-contrib` is the GitHub organization of community-maintained extensions.
- **Provider families:** AWS has close to 1,000 resource types, and each is a CRD the API server must track. So there's one provider per AWS service (`provider-aws-s3`, `provider-aws-ec2`, `provider-aws-iam`, ...), all sharing `provider-family-aws`. `provider-aws-s3` covers the whole S3 service: `Bucket`, `BucketPolicy`, `BucketVersioning`, and more.

#### Provider v2.x on Crossplane v1

Provider releases from v2.0.0 onward are compatible with Crossplane v1.x, according to the [v2.0.0 release notes](https://github.com/crossplane-contrib/provider-upjet-aws/releases/tag/v2.0.0). The provider installs two variants of every type:

- `s3.aws.upbound.io`: cluster-scoped. **This branch uses these.**
- `s3.aws.m.upbound.io`: namespaced, for Crossplane v2. Avoid these on v1, because Crossplane 1.20 can't compose them.

```bash
kubectl api-resources --context kind-crossplane-lab | grep 's3.aws.upbound.io'
```

### 3.2 Create the credentials Secret

[`01-provider/create-secret.sh`](01-provider/create-secret.sh) copies only the `crossplane-lab` profile's keys into a Secret, under the `[default]` header the provider expects. Nothing is written to disk:

```bash
kubectl create secret generic aws-secret \
  --context kind-crossplane-lab \
  -n crossplane-system \
  --from-literal=creds="$(printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' \
    "$(aws configure get aws_access_key_id --profile crossplane-lab)" \
    "$(aws configure get aws_secret_access_key --profile crossplane-lab)")"
```

- `--from-literal=creds=VALUE` adds one key, `creds`, with the value given on the command line.
- `"$(...)"` is **command substitution**. Bash runs the inner command and puts its output in place before kubectl runs. Here, `aws configure get` prints each key, `printf` builds the INI text, and the outer `$( )` passes it as the value.
- The Crossplane docs use `--from-file=creds=./aws-credentials.ini` instead. The result is the same, but our method never writes keys to a file.

Check the Secret without revealing the keys:

```bash
kubectl describe secret aws-secret -n crossplane-system --context kind-crossplane-lab
kubectl get secret aws-secret -n crossplane-system --context kind-crossplane-lab \
  -o jsonpath='{.data.creds}' | base64 -d | head -n 1   # should print [default]
```

- Secret values are base64-encoded, not encrypted.
- While the command runs, the keys briefly appear in kubectl's arguments. That's acceptable for a personal lab. Production setups use a secret manager or IAM roles.

**Planned improvement:** the script silently creates blank keys if the profile is missing, and it fails with `AlreadyExists` on re-runs. The fix is to read the keys into variables, check they aren't empty, and pipe `kubectl create ... --dry-run=client -o yaml` into `kubectl apply -f -`.

### 3.3 Configure the provider

[`01-provider/provider-config.yaml`](01-provider/provider-config.yaml):

```yaml
apiVersion: aws.upbound.io/v1beta1
kind: ProviderConfig
metadata:
  name: lab-account
spec:
  credentials:
    source: Secret
    secretRef:
      namespace: crossplane-system
      name: aws-secret
      key: creds
```

```bash
kubectl apply -f 01-provider/provider-config.yaml --context kind-crossplane-lab
kubectl get providerconfigs.aws.upbound.io --context kind-crossplane-lab
```

A `ProviderConfig` is **settings for a provider**, not a provider, so `kubectl get providers` doesn't change after applying it.

- **It points to the Secret, and it doesn't create it.**
- **Providers find it by API group.** Every AWS family provider shares configs in `aws.upbound.io`. The `Provider` object never refers to a config.
- **Resources choose it** through `spec.providerConfigRef.name`. If omitted, a resource uses the config named `default`.
- In v1, the `ProviderConfig` is cluster-scoped, and it's the only config type, so `providerConfigRef` has no `kind` field.

On every **reconcile**, the provider reads the resource's `providerConfigRef`, then the `ProviderConfig`, then the Secret, and calls AWS. Rotating the IAM key only requires updating the Secret. No restart is needed.

```
Provider (provider.yaml)          no reference to any config
ProviderConfig "lab-account"      → points to Secret aws-secret
Bucket (step 4)                   → points to lab-account via providerConfigRef.name
```

#### This lab's config is named `lab-account`

Any valid name works, but `default` is the fallback. With no `default` config, **every managed resource must include**:

```yaml
spec:
  providerConfigRef:
    name: lab-account
```

That includes resources inside Compositions. Several configs can exist side by side, such as one per AWS account. Keep the least risky account as `default`.

Objects can't be renamed. To rename a config, create the new one, update every resource's `providerConfigRef`, check the usage records, then delete the old one. Deleting a config that resources still use leaves them without credentials, while the AWS resources stay.

```bash
kubectl get providerconfigusages.aws.upbound.io --context kind-crossplane-lab
```

In v1, usage records are cluster-scoped. The list is empty until a resource uses the config.

---

## Step 4: Create a managed resource (S3 bucket)

A **managed resource (MR)** is a Kubernetes object that represents exactly one real resource outside the cluster. Every XRD and Composition later ends up producing MRs like this one.

### Manifests in this lab

A **manifest** is any YAML file describing Kubernetes objects:

| Manifest | Type | What it does | Step |
|---|---|---|---|
| `provider.yaml` | `Provider` | Installs the AWS S3 provider | 3 |
| `provider-config.yaml` | `ProviderConfig` | Tells the provider which credentials to use | 3 |
| `bucket.yaml` | `Bucket` (MR) | One real S3 bucket | 4 |
| XRD | `CompositeResourceDefinition` | Defines your own API and its claim type | 5 |
| Composition | `Composition` | A template of MRs for that API | 6 |
| Claim | Your claim type, `BucketClaim` | A user's request, from a namespace | 7 |

`bucket.yaml` uses the provider's API directly. In step 6, its contents move into a Composition.

### 4.1 Choose a bucket name

S3 bucket names are **globally unique across all AWS accounts**: 3 to 63 characters, using lowercase letters, numbers, and `-`. Crossplane uses `metadata.name` as the real bucket name by default.

```bash
echo "crossplane-lab-xy-$RANDOM"
```

### 4.2 The manifest

[`02-managed/bucket.yaml`](02-managed/bucket.yaml):

```yaml
apiVersion: s3.aws.upbound.io/v1beta2
kind: Bucket
metadata:
  name: <your-unique-bucket-name>
spec:
  providerConfigRef:
    name: lab-account
  forProvider:
    region: us-east-1
    tags:
      project: crossplane-lab
      step: "4"
      owner: <your-name>
```

- **No `metadata.namespace`:** v1 MRs are cluster-scoped.
- **`providerConfigRef`** has only `name`. Adding `kind` fails with `strict decoding error: unknown field "spec.providerConfigRef.kind"`.
- **`v1beta2`, not `v1beta1`:** the provider serves both, but `v1beta1` is deprecated since provider v2.6.0 and prints a warning. The cluster stores `v1beta2`. To check a type's versions:

  ```bash
  kubectl get crd buckets.s3.aws.upbound.io --context kind-crossplane-lab \
    -o jsonpath='{range .spec.versions[*]}{.name}{" served="}{.served}{" storage="}{.storage}{" deprecated="}{.deprecated}{"\n"}{end}'
  ```

- **`forProvider`** holds the settings the AWS resource should have. To list the fields:

  ```bash
  kubectl explain buckets.s3.aws.upbound.io.spec.forProvider --context kind-crossplane-lab
  ```

- **`step: "4"`** is quoted because tag values must be strings.

To validate a manifest without creating anything:

```bash
kubectl apply -f 02-managed/bucket.yaml --dry-run=server --context kind-crossplane-lab
```

`kubectl` reads the saved file, so save your edits before applying.

### 4.3 Apply and watch

```bash
kubectl apply -f 02-managed/bucket.yaml --context kind-crossplane-lab
kubectl get buckets.s3.aws.upbound.io --context kind-crossplane-lab -w
```

| Column | Meaning |
|---|---|
| `SYNCED` | The provider's last attempt to match AWS to the spec succeeded |
| `READY` | The AWS resource exists and is usable |
| `EXTERNAL-NAME` | The resource's name in AWS |

### 4.4 Confirm it in AWS

```bash
source setup.rc
aws s3 ls | grep crossplane-lab
aws s3api get-bucket-tagging --bucket <your-bucket-name>
kubectl get providerconfigusages.aws.upbound.io --context kind-crossplane-lab
```

The provider adds its own tags, `crossplane-kind`, `crossplane-name`, and `crossplane-providerconfig`, which show which Crossplane object owns the bucket.

### 4.5 Change it declaratively

Edit a tag, then apply:

```bash
kubectl diff -f 02-managed/bucket.yaml --context kind-crossplane-lab    # preview; empty = no change
kubectl apply -f 02-managed/bucket.yaml --context kind-crossplane-lab
aws s3api get-bucket-tagging --bucket <your-bucket-name>
```

### 4.6 Drift correction

Change the bucket directly in AWS:

```bash
aws s3api put-bucket-tagging --bucket <your-bucket-name> \
  --tagging 'TagSet=[{Key=changed-by,Value=console}]'
```

The provider restores your tags at its next scheduled check, within a few minutes. To trigger a check immediately, change the object:

```bash
kubectl annotate buckets.s3.aws.upbound.io <your-bucket-name> \
  lab/poke="$(date +%s)" --overwrite --context kind-crossplane-lab
```

#### Why `kubectl apply` doesn't fix drift

`kubectl apply` never talks to AWS. It only updates the object in the cluster, and the **provider** updates AWS.

```
bucket.yaml  --kubectl apply-->  Bucket object in cluster  --provider reconcile-->  AWS
```

The provider reconciles in two situations:

- **Event-triggered:** whenever the object changes.
- **Scheduled:** every few minutes, regardless.

| Situation | Does `apply` change the object? | When AWS gets fixed |
|---|---|---|
| You edited the YAML | Yes, so an event fires | Immediately |
| Someone changed AWS | No (`unchanged`), so no event | At the next scheduled check |

`kubectl annotate` works because it changes the object, which fires an event.

Crossplane restores the **object in the cluster**, not the file on disk. If you've edited `bucket.yaml` without applying it, drift correction restores the last applied version. Unlike Terraform, which only finds drift on `plan`, Crossplane corrects drift continuously.

### 4.7 Deletion

```bash
kubectl delete -f 02-managed/bucket.yaml --context kind-crossplane-lab
kubectl get buckets.s3.aws.upbound.io --context kind-crossplane-lab
aws s3 ls | grep crossplane-lab
```

Deleting the MR deletes the real bucket.

- S3 refuses to delete a bucket that still contains objects. The MR stays stuck until it's emptied.
- `spec.managementPolicies` controls which actions Crossplane may take. Without `Delete`, deleting the MR leaves the AWS resource in place.
- Delete MRs **before** removing a provider or the cluster. Otherwise, nothing is left to clean up AWS. `kubectl get managed` lists every MR in the cluster.

### Troubleshooting

```bash
kubectl describe buckets.s3.aws.upbound.io <your-bucket-name> --context kind-crossplane-lab
```

| Message contains | Likely cause |
|---|---|
| `unknown field "spec.providerConfigRef.kind"` | A v2-style `kind` in a v1 resource. Remove it |
| `This API version is deprecated` | Using `v1beta1`. Switch to `v1beta2` |
| `BucketAlreadyExists` | Someone else owns that name |
| `InvalidAccessKeyId` / `SignatureDoesNotMatch` | Wrong or blank keys in the Secret |
| `AccessDenied` | The IAM user lacks the needed permissions |
| `cannot get referenced ProviderConfig` | `providerConfigRef.name` is missing or misspelled |

---

## Step 5: Write an XRD with a claim type

An **XRD (CompositeResourceDefinition)** defines a smaller API of your own, with only the fields users should set, plus validation and defaults. It creates nothing in AWS. It only teaches Kubernetes new types.

**CRD** stands for **CustomResourceDefinition**, the built-in Kubernetes way to add an object type. Providers install CRDs (such as `Bucket`). An XRD sits one level above: Crossplane generates CRDs from it and starts watching them.

In v1, one XRD defines **two** types:

| Type | Scope | Who uses it |
|---|---|---|
| **XR** (composite resource), `XBucket` | Cluster | Crossplane and platform admins. It owns the MRs |
| **Claim**, `BucketClaim` | Namespace | App teams, to request an XR from their own namespace |

App teams usually may create claims in their namespace but not touch cluster-scoped objects, so claims give them a safe entry point.

### 5.1 The API

| Field | Type | Rules |
|---|---|---|
| `region` | string | `us-east-1` or `us-east-2`; defaults to `us-east-1` |
| `environment` | string | `dev` or `test`; **required**, no default |

The bucket name, tags, and `providerConfigRef` are left out on purpose. The Composition sets them, so users can't get them wrong.

### 5.2 The XRD

[`03-xrd/xbucket-xrd.yaml`](03-xrd/xbucket-xrd.yaml):

```yaml
apiVersion: apiextensions.crossplane.io/v1
kind: CompositeResourceDefinition
metadata:
  name: xbuckets.lab.example.org
spec:
  group: lab.example.org
  names:
    kind: XBucket
    plural: xbuckets
  claimNames:
    kind: BucketClaim
    plural: bucketclaims
  versions:
    - name: v1alpha1
      served: true
      referenceable: true
      schema:
        openAPIV3Schema:
          type: object
          properties:
            spec:
              type: object
              required:
                - environment
              properties:
                region:
                  type: string
                  description: AWS region for the bucket.
                  enum:
                    - us-east-1
                    - us-east-2
                  default: us-east-1
                environment:
                  type: string
                  description: Environment of the bucket, allow dev or test
                  enum:
                    - dev
                    - test
```

- **`apiVersion: apiextensions.crossplane.io/v1`**: the v1 XRD format. There's no `scope` field, because v1 XRs are always cluster-scoped.
- **`metadata.name`** must be exactly `<plural>.<group>`.
- **`group`**: your API group, used in `apiVersion: lab.example.org/v1alpha1`. `example.org` is reserved for examples.
- **`names`**: the XR type. Crossplane recommends starting the kind with `X`.
- **`claimNames`**: the claim type. Without it, the XRD offers no claims. The convention is the XR name without the `X` (`Bucket`), but `BucketClaim` avoids confusion with the S3 provider's `Bucket`.
- **`versions`**: `served: true` lets users create objects with this version. `referenceable: true` marks the version Compositions use, and only one version can have it.
- **`schema.openAPIV3Schema`**: the fields and rules. The claim and the XR share this schema.
  - `enum` limits the allowed values. `default` fills in a missing value.
  - **`required` belongs to the object containing the fields**, so it sits inside `spec`, next to `spec`'s `properties`. Anything placed under `properties` is read as a field definition, so a `required` list there is treated as a field named `required`.

`group`, `names`, and `claimNames` can't be changed after creation. Changing them requires deleting and recreating the XRD. Schema fields can change, though a Crossplane restart may be needed for them to take effect:

```bash
kubectl rollout restart deployment crossplane -n crossplane-system --context kind-crossplane-lab
```

### 5.3 Apply and inspect

```bash
kubectl apply -f 03-xrd/xbucket-xrd.yaml --context kind-crossplane-lab
kubectl get xrd --context kind-crossplane-lab
```

| Column | Meaning |
|---|---|
| `ESTABLISHED` | The CRD for the XR type (`XBucket`) exists |
| `OFFERED` | The CRD for the claim type (`BucketClaim`) exists |

```bash
kubectl api-resources --context kind-crossplane-lab | grep lab.example.org   # xbuckets: not namespaced; bucketclaims: namespaced
kubectl explain bucketclaims.spec --context kind-crossplane-lab              # environment shows -required-
```

Crossplane adds its own fields to both types. In v1 they sit directly under `spec`. In v2, they moved under `spec.crossplane`.

| Field | On | Purpose |
|---|---|---|
| `compositionRef` / `compositionSelector` | Both | Which Composition to use |
| `resourceRef` | Claim | Points to the XR the claim created |
| `claimRef` | XR | Points back to the claim |
| `resourceRefs` | XR | Lists the MRs the XR created |

### 5.4 Test the validation

[`03-xrd/test-claim.yaml`](03-xrd/test-claim.yaml) is a claim for testing. Claims need a namespace, and their `apiVersion` is your group plus version.

```bash
kubectl apply -f 03-xrd/test-claim.yaml --dry-run=server --context kind-crossplane-lab
```

With `region: eu-west-1` and no `environment`, the dry run fails twice: the region isn't in the `enum`, and the required field is missing. The API server rejects the claim before Crossplane sees it.

**Use `--dry-run=server` for this file.** Applying it for real creates a real claim, XR, and S3 bucket once the Composition exists.

---

## Step 6: Write a Composition

The XRD defines what users can ask for. A **Composition** defines what gets created: a template of managed resources, plus rules for copying values from the XR into them.

### 6.1 Pipeline mode and functions

In Pipeline mode, the Composition lists **functions** to run in order. Each function is a small program, installed like a provider, that receives the XR and returns the resources to create.

```
XR (XBucket)  →  Composition pipeline  →  function-patch-and-transform  →  Bucket MR
```

**function-patch-and-transform** builds resources from a template and copies fields into them. It reproduces the older built-in style.

### 6.2 Install the function

[`04-composition/function.yaml`](04-composition/function.yaml):

```yaml
apiVersion: pkg.crossplane.io/v1
kind: Function
metadata:
  name: crossplane-contrib-function-patch-and-transform
spec:
  package: xpkg.crossplane.io/crossplane-contrib/function-patch-and-transform:v0.11.4
```

```bash
kubectl apply -f 04-composition/function.yaml --context kind-crossplane-lab
kubectl get functions --context kind-crossplane-lab   # INSTALLED and HEALTHY should be True
```

- **Install once per cluster.** A `Function` is cluster-wide, and every Composition naming it in `functionRef.name` shares it. Re-apply it to upgrade (change the version), on a new cluster, or for a different function.
- **When to install:** with the providers, before any XRs use it. A Composition can be applied before its function, because Crossplane only looks up `functionRef.name` when running the pipeline. An XR whose function is missing reports an error and recovers once it's installed.
- Real setups often keep providers and functions together, for example in a `packages/` folder. **Configuration** packages go further: they bundle XRDs and Compositions and declare the providers and functions they need.

### 6.3 The Composition

[`04-composition/xbucket-composition.yaml`](04-composition/xbucket-composition.yaml):

```yaml
apiVersion: apiextensions.crossplane.io/v1
kind: Composition
metadata:
  name: xbuckets-aws
  labels:
    provider: aws
spec:
  compositeTypeRef:
    apiVersion: lab.example.org/v1alpha1
    kind: XBucket
  mode: Pipeline
  pipeline:
    - step: patch-and-transform
      functionRef:
        name: crossplane-contrib-function-patch-and-transform
      input:
        apiVersion: pt.fn.crossplane.io/v1beta1
        kind: Resources
        resources:
          - name: bucket
            base:
              apiVersion: s3.aws.upbound.io/v1beta2
              kind: Bucket
              spec:
                providerConfigRef:
                  name: lab-account
                forProvider:
                  region: us-east-1
                  tags:
                    project: crossplane-lab
                    managed-by: crossplane-composition
            patches:
              - type: FromCompositeFieldPath
                fromFieldPath: spec.region
                toFieldPath: spec.forProvider.region
              - type: FromCompositeFieldPath
                fromFieldPath: spec.environment
                toFieldPath: spec.forProvider.tags.environment
```

- **`compositeTypeRef`**: the XR type this Composition serves. It names the XR (`XBucket`), not the claim.
- **`metadata.labels`**: lets claims select this Composition (step 7.6).
- **`pipeline[].step`**: a name for the step, shown in errors and events.
- **`functionRef.name`**: must match the `Function`'s `metadata.name`.
- **`input`**: the function's own settings. Its format belongs to the function, not to Crossplane.
- **`resources[].name`**: an identifier within the Composition, not the AWS name.
- **`base`**: the template, which is `bucket.yaml` without `metadata.name`. Crossplane generates a name, and the provider uses it as the bucket name. `providerConfigRef` is set here, so users never deal with it. `region` is a placeholder that the patch overwrites.
- **`patches`**: `FromCompositeFieldPath` copies a value from the XR (`fromFieldPath`) into the composed resource (`toFieldPath`).

```bash
kubectl apply -f 04-composition/xbucket-composition.yaml --context kind-crossplane-lab
kubectl get compositions --context kind-crossplane-lab
```

**The dry run doesn't check the function's `input`.** Crossplane passes `input` to the function as-is, so mistakes in it only show up when an XR is created, as errors on the XR.

#### Patching into a map

`spec.forProvider.tags` is the whole tags **map**. The last part of `toFieldPath` is the **key**, and the value comes from `fromFieldPath`:

| `toFieldPath` | Result |
|---|---|
| `spec.forProvider.tags` | Tries to replace the whole map with a string. Fails validation, and would wipe the base tags |
| `spec.forProvider.tags.environment` | Adds the tag `environment = <value>`. The other tags stay |
| `spec.forProvider.tags.anothervalue` | Adds the tag `anothervalue = <value>` |
| `spec.forProvider.tags[app.kubernetes.io/name]` | Bracket notation, for keys containing `.` or `/` |

To copy one value into several tags, add one patch per tag.

### 6.4 Applying a Composition doesn't touch AWS

Applying the Composition only stores a template. Each controller watches specific types and ignores the rest:

| Controller | Watches | Does |
|---|---|---|
| S3 provider | S3 managed resources (`Bucket.s3.aws.upbound.io`, ...) | Calls the AWS API |
| Crossplane core | XRDs, XRs, claims | Creates CRDs, turns claims into XRs and XRs into MRs |
| Crossplane core | `Composition` | Reads it only when an XR needs it |
| Function pod | Nothing | Runs only when Crossplane calls it during a pipeline |

The provider never sees `Composition` or `XBucket`, and controllers never read files, only objects in the API server.

#### References are between objects, not files

| Reference | Points to |
|---|---|
| `providerConfigRef.name` | The `ProviderConfig` object with that name |
| `secretRef` | The Secret with that namespace, name, and key |
| `compositeTypeRef` | The XR type created by the XRD |
| `functionRef.name` | The `Function` object with that name |

Once applied, an object's source file doesn't matter, and folders are only for organizing the repo. **Nothing checks these names on apply.** A typo is accepted and only shows up later, as an error on the object using it.

### 6.5 For reference: legacy `mode: Resources`

Existing v1 code may use the older built-in style, which Crossplane 1.20 still supports but has deprecated and v2 removed:

```yaml
spec:
  compositeTypeRef:
    apiVersion: lab.example.org/v1alpha1
    kind: XBucket
  mode: Resources          # the default in v1 if mode is omitted
  resources:
    - name: bucket
      base:
        apiVersion: s3.aws.upbound.io/v1beta2
        kind: Bucket
        spec:
          providerConfigRef:
            name: lab-account
          forProvider:
            region: us-east-1
      patches:
        - type: FromCompositeFieldPath
          fromFieldPath: spec.region
          toFieldPath: spec.forProvider.region
```

`resources` sits directly under `spec`, with no function. The patch syntax is nearly the same, which makes migrating to `function-patch-and-transform` straightforward.

---

## Step 7: Create a claim and trace the chain

A claim is how an app team requests infrastructure. Crossplane builds everything else from the XRD and Composition.

### 7.1 What happens when a claim is applied

1. You apply a `BucketClaim` in a namespace.
2. **Crossplane core** creates a matching cluster-scoped `XBucket`.
3. **Crossplane core** finds a Composition whose `compositeTypeRef` matches `XBucket`.
4. **Crossplane core** runs the pipeline. **function-patch-and-transform** returns a `Bucket` built from the `base`, with the patches applied.
5. **Crossplane core** creates the `Bucket` MR.
6. **The S3 provider** sees a new `Bucket` and creates it in AWS, as in step 4.

```
BucketClaim → XBucket → (Composition + function) → Bucket MR → S3 provider → AWS
```

The provider never reads the claim. To it, the composed `Bucket` looks the same as a hand-written one.

**Multiple claims** each get their own chain. Names don't collide, because Crossplane adds a suffix at each level, and claims are namespaced. One claim produces as many MRs as the Composition lists. The provider reconciles each MR independently, so one failure doesn't block the others.

### 7.2 Create the claim

```bash
kubectl create namespace team-a --context kind-crossplane-lab
```

[`05-claims/team-a-bucket.yaml`](05-claims/team-a-bucket.yaml):

```yaml
apiVersion: lab.example.org/v1alpha1
kind: BucketClaim
metadata:
  name: richard-team-a-assets
  namespace: team-a
spec:
  environment: test
  compositionSelector:
    matchLabels:
      provider: aws
```

No region (it defaults), tags, `providerConfigRef`, or bucket name are needed.

### 7.3 Apply and watch each level

```bash
kubectl apply -f 05-claims/team-a-bucket.yaml --context kind-crossplane-lab

kubectl get bucketclaims -n team-a --context kind-crossplane-lab        # 1. claim (namespaced)
kubectl get xbuckets --context kind-crossplane-lab                      # 2. XR (cluster-scoped)
kubectl get buckets.s3.aws.upbound.io --context kind-crossplane-lab     # 3. MR (cluster-scoped)
```

The claim becomes `READY` only once everything below it is ready. Shortcuts that work across types:

```bash
kubectl get claim -A --context kind-crossplane-lab
kubectl get composite --context kind-crossplane-lab
kubectl get managed --context kind-crossplane-lab
```

### 7.4 Why the bucket name has random suffixes

```
richard-team-a-assets               ← claim (your name, in namespace team-a)
richard-team-a-assets-l9qqp         ← XR (claim name + suffix)
richard-team-a-assets-l9qqp-d6266   ← Bucket MR (XR name + suffix), used as the AWS name
```

- **XR suffix:** claims are namespaced, but XRs are cluster-scoped. Claims with the same name in different namespaces would otherwise collide.
- **MR suffix:** an XR can compose several resources, and the `base` has no name.
- **AWS name:** the provider uses the MR name by default.

To control the AWS name, a Composition can set the MR's `crossplane.io/external-name` annotation. The XR carries the claim's name in a label:

```yaml
- type: FromCompositeFieldPath
  fromFieldPath: metadata.labels[crossplane.io/claim-name]
  toFieldPath: metadata.annotations[crossplane.io/external-name]
```

That gives up the uniqueness guarantee, so two teams using the same claim name would get `BucketAlreadyExists`. A common compromise combines values, such as namespace and claim name (`CombineFromComposite`), or adds a fixed prefix. Changing the external name of an existing MR points Crossplane at a different AWS resource.

**Other resource types:** the suffixes apply to every composed object. Whether they reach AWS depends on the type:

| Group | Examples | AWS name or ID |
|---|---|---|
| You choose the name | S3 `Bucket`, IAM `Role`, IAM `Policy`, Lambda `Function` | From the MR name by default, so suffixes appear in AWS |
| AWS assigns an ID | EC2 `VPC`, `Subnet`, `Instance` | AWS generates an ID, recorded in `crossplane.io/external-name` |

Watch the length limits: IAM role and Lambda function names allow at most 64 characters, and S3 bucket names 63. Long claim names plus two suffixes can exceed them. The `EXTERNAL-NAME` column of `kubectl get managed` shows each AWS name.

### 7.5 Follow the references

```bash
XR=$(kubectl get bucketclaim richard-team-a-assets -n team-a --context kind-crossplane-lab -o jsonpath='{.spec.resourceRef.name}')
kubectl get xbucket "$XR" --context kind-crossplane-lab -o jsonpath='{.spec.claimRef}{"\n"}{.spec.resourceRefs}{"\n"}'

kubectl get buckets.s3.aws.upbound.io --context kind-crossplane-lab \
  -o custom-columns='NAME:.metadata.name,REGION:.spec.forProvider.region,TAGS:.spec.forProvider.tags'
```

**Changing the claim** flows down the chain. Changing `environment` updates the XR, the patch updates the MR, and the provider updates AWS.

**Editing a composed MR directly** gets reverted for patched fields. The XR is the source of truth:

```bash
kubectl patch buckets.s3.aws.upbound.io <composed-bucket-name> --context kind-crossplane-lab \
  --type merge -p '{"spec":{"forProvider":{"tags":{"environment":"hacked"}}}}'
```

The provider corrects AWS to match the MR, and Crossplane core corrects the MR to match the XR.

### 7.6 Selecting a Composition by label

`compositionSelector` chooses a Composition by its labels. The label lives on the **Composition** (`metadata.labels`), and the claim's selector is a search for it.

| Field | Meaning |
|---|---|
| `compositionSelector` | The rule: "use a Composition with these labels" |
| `compositionRef` | The result: the Composition Crossplane picked. Crossplane writes it into the claim and XR in the cluster. Your file never contains it |

**The selector is used only once, when `compositionRef` is empty**, at creation. After that, Crossplane follows `compositionRef` and ignores the selector. So:

- **Changing the selector on an existing claim** (e.g., `aws` to `gcp`): `kubectl apply` succeeds, because any labels are valid data, and nothing else happens. The claim keeps `compositionRef: xbuckets-aws` and stays `READY`.
- **A new claim with a selector matching nothing:** the claim shows `SYNCED: True`, `READY: False` (waiting for its XR). The XR shows `SYNCED: False` with no Composition, and the condition `cannot select Composition: no compatible Compositions found`. No MR is created, so nothing reaches AWS. Crossplane keeps retrying, so adding a matching Composition later would let the XR recover.

Check what's applied, and compare the file with the cluster:

```bash
kubectl get bucketclaim richard-team-a-assets -n team-a --context kind-crossplane-lab -o yaml | grep -A2 -E 'compositionSelector|compositionRef'
kubectl diff -f 05-claims/team-a-bucket.yaml --context kind-crossplane-lab   # no output = matches
```

`kubectl diff` needs a `diff` program on the machine. Git Bash includes one, but PowerShell doesn't.

### 7.7 Troubleshooting a claim

**A claim stuck at `READY: False` usually means the problem is lower down.** Follow `resourceRef` to the XR, check its conditions, then check the MRs in its `resourceRefs`.

```bash
kubectl describe xbucket <xr-name> --context kind-crossplane-lab
kubectl get events -A --context kind-crossplane-lab --field-selector involvedObject.kind=XBucket
```

- **Describe one named object.** `kubectl describe xbuckets` without a name showed conditions but no `Events:` section in this setup.
- **Check Conditions first.** They're part of the object's `status` and show the current state. Events are a history, expire after about an hour, and merge repeats into one line, like `(x16 over 5m44s)`.
- Events for cluster-scoped objects such as XRs are stored in the `default` namespace.

### 7.8 Delete the claim

```bash
kubectl delete -f 05-claims/team-a-bucket.yaml --context kind-crossplane-lab
kubectl get claim -A --context kind-crossplane-lab
kubectl get composite --context kind-crossplane-lab
kubectl get managed --context kind-crossplane-lab
aws s3 ls | grep richard-team-a
```

`kubectl delete -f` reads the file to find which object to delete, then deletes it from the cluster. The file stays, so applying it again recreates everything. Deleting only the file would change nothing in the cluster.

Deleting a claim deletes its XR, then its MRs, then the AWS resources. Other claims are unaffected. The XRD, Composition, function, and providers stay installed, ready for the next claim.

---

## Step 8: AWS DevOps Agent constellation

**Goal:** create a new Agent Space in `us-east-1`, and connect it to the existing **`lead-agent-space`** as a **member** of a constellation.

### 8.0 Background

**AWS Ops Agent** (formerly AWS DevOps Agent) investigates incidents. An **Agent Space** is its logical boundary: its own account access, integrations, users, and investigation data. A **constellation** is a set of direct connections between Agent Spaces, so one investigation can span several teams' spaces ([AWS docs](https://docs.aws.amazon.com/devopsagent/latest/userguide/configuring-integrations-and-knowledge-agent-space-constellations-index.html)).

- **Lead and member:** the lead coordinates cross-team incidents and engages its members. A member escalates to its lead. Both sides get the same access to each other's investigations, journal records, and assets. A space can have one lead and any number of members.
- **A connection has two sides,** created by each space's owner. It stays `Pending` until both sides exist, then becomes `Active`.
- **Each side needs its own constellation IAM role,** trusted by `aidevops.amazonaws.com` and scoped by `aws:SourceArn` to that side's Agent Space, with the AWS managed policy `AIDevOpsConstellationAccessPolicy`. Don't reuse a space's monitoring role.
- **In the API, a connection is an association** created with `AssociateService`, using a configuration of type `agentspace`. The AWS docs say connections can be created with the console, CLI, or SDKs, but **not** with CloudFormation.
- AWS recommends keeping production and non-production spaces in separate constellations. This lab's account is non-production.

### 8.1 Design: Crossplane plus a CLI script

The Crossplane AWS provider (v2.11.0) has an `Association` type, but it only supports **account** associations:

```bash
kubectl explain associations.devopsagent.aws.upbound.io.spec.forProvider.configuration --context kind-crossplane-lab
# FIELDS: aws, sourceAws   (no agentspace option)
```

The Terraform AWS provider, which the Crossplane provider is generated from, would most likely have the same gap, so Terraform doesn't help either. The work is split:

| Piece | Managed by | How |
|---|---|---|
| Lead constellation role + policy attachment | Crossplane | Standalone MRs, applied once |
| Member Agent Space | Crossplane | Composed per claim |
| Member constellation role + policy attachment | Crossplane | Composed per claim |
| Role registrations + both connection sides | AWS CLI | `connect.sh` / `disconnect.sh` |

```
Standalone (once):     lead constellation Role + RolePolicyAttachment   ← trusts lead-agent-space ARN
Per claim:             MemberAgentSpace → XMemberAgentSpace → AgentSpace
                                                           → member constellation Role (trusts the new space's ARN)
                                                           → RolePolicyAttachment
Script (per claim):    register-service ×2  →  associate-service ×2  →  connection Active
```

The script parts aren't tracked by Crossplane: no drift correction, no automatic deletion, and invisible to `kubectl`. If the provider adds constellation support, the connections can move into the Composition.

### 8.2 Discovery (read-only)

```bash
aws devops-agent list-agent-spaces --region us-east-1 --profile crossplane-lab
aws devops-agent get-agent-space --agent-space-id <lead-id> --region us-east-1 --profile crossplane-lab
aws devops-agent list-associations --agent-space-id <lead-id> --region us-east-1 --profile crossplane-lab
aws devops-agent list-services --region us-east-1 --profile crossplane-lab
```

Findings for `lead-agent-space`:

| Item | Value |
|---|---|
| ID | `6e921899-6979-4a3b-8926-05f195bca9be` |
| ARN | `arn:aws:aidevops:us-east-1:921561099755:agentspace/6e921899-6979-4a3b-8926-05f195bca9be`. `get-agent-space` doesn't return it, so it's built from the documented pattern. The provider later reported the member's ARN in the same format |
| KMS key | None (AWS owned key), so the constellation KMS steps don't apply |
| Associations | Only `serviceId: aws`, the **monitoring** association, with role `service-role/DevOpsAgentRole-AgentSpace-ke8m4bpy`. That role isn't a constellation role |
| Services | One `github` registration. No `agentspace` registrations |

The AWS CLI must be recent enough for constellations (`winget upgrade Amazon.AWSCLI`). `aws devops-agent help` should list `register-service` and `associate-service`.

### 8.3 Install the devopsagent and IAM providers

[`06-devopsagent/providers.yaml`](06-devopsagent/providers.yaml):

```yaml
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: crossplane-contrib-provider-aws-devopsagent
spec:
  package: xpkg.crossplane.io/crossplane-contrib/provider-aws-devopsagent:v2.11.0
---
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: crossplane-contrib-provider-aws-iam
spec:
  package: xpkg.crossplane.io/crossplane-contrib/provider-aws-iam:v2.11.0
```

```bash
kubectl apply -f 06-devopsagent/providers.yaml --context kind-crossplane-lab
kubectl get providers --context kind-crossplane-lab   # four providers, one shared family provider
```

- `---` separates YAML documents within one file.
- **Keep all family providers on the same registry and version** as `provider-family-aws`. The Upbound Marketplace package (`xpkg.upbound.io/upbound/provider-aws-devopsagent`) depends on the **Upbound** family provider, so mixing registries would install a second family provider competing for the same `ProviderConfig` types. The marketplace also lists it as Crossplane 2.0+ only. The crossplane-contrib packages work on Crossplane 1.20.

Useful fields, from `kubectl explain`:

| Type | Fields used |
|---|---|
| `AgentSpace` (`devopsagent.aws.upbound.io/v1beta1`) | `forProvider`: `name`, `description`, `region` (required). `status.atProvider`: `arn`, `agentSpaceId` |
| `Role` (`iam.aws.upbound.io/v1beta1`) | `forProvider.assumeRolePolicy` is a **JSON string**. `status.atProvider.arn`. No `region`, because IAM is global |
| `RolePolicyAttachment` | `forProvider`: `policyArn`, `roleRef` (by name) or `roleSelector` (`matchControllerRef`) |

### 8.4 The lead's constellation role (standalone MRs)

The managed policy lives under the `service-role/` path, so look it up instead of guessing:

```bash
aws iam list-policies --scope AWS --profile crossplane-lab \
  --query "Policies[?PolicyName=='AIDevOpsConstellationAccessPolicy'].Arn" --output text
# arn:aws:iam::aws:policy/service-role/AIDevOpsConstellationAccessPolicy
```

[`06-devopsagent/lead-constellation-role.yaml`](06-devopsagent/lead-constellation-role.yaml):

```yaml
apiVersion: iam.aws.upbound.io/v1beta1
kind: Role
metadata:
  name: crossplane-lab-lead-constellation
spec:
  providerConfigRef:
    name: lab-account
  forProvider:
    assumeRolePolicy: |
      {
        "Version": "2012-10-17",
        "Statement": [
          {
            "Effect": "Allow",
            "Principal": {
              "Service": "aidevops.amazonaws.com"
            },
            "Action": [
              "sts:AssumeRole",
              "sts:TagSession"
            ],
            "Condition": {
              "StringEquals": {
                "aws:SourceAccount": "921561099755",
                "aws:SourceArn": "arn:aws:aidevops:us-east-1:921561099755:agentspace/6e921899-6979-4a3b-8926-05f195bca9be"
              }
            }
          }
        ]
      }
---
apiVersion: iam.aws.upbound.io/v1beta1
kind: RolePolicyAttachment
metadata:
  name: crossplane-lab-lead-constellation-access
spec:
  providerConfigRef:
    name: lab-account
  forProvider:
    policyArn: arn:aws:iam::aws:policy/service-role/AIDevOpsConstellationAccessPolicy
    roleRef:
      name: crossplane-lab-lead-constellation
```

- **The lead's role is standalone,** not composed, because it's one-off platform setup with a known ARN.
- **`metadata.name` becomes the IAM role name.**
- **`assumeRolePolicy: |`** is a YAML block scalar: the indented lines below it become one literal string.
- **The dry run doesn't validate the JSON,** which is just a string to Kubernetes. AWS rejects invalid JSON when creating the role. Common mistakes: forgetting the `{ }` around each statement inside `"Statement": [ ]`, and missing commas between key-value pairs.
- **`roleRef`** points to the `Role` **object** by name. The provider resolves the real IAM role name.
- **`RolePolicyAttachment` instead of `managedPolicyArns`:** it manages one attachment without taking over the role's whole policy list.
- In IAM, an attachment has no ID of its own, so its external name is `<role-name>/<policy-arn>`.

```bash
kubectl apply -f 06-devopsagent/lead-constellation-role.yaml --dry-run=server --context kind-crossplane-lab
kubectl apply -f 06-devopsagent/lead-constellation-role.yaml --context kind-crossplane-lab
aws iam get-role --role-name crossplane-lab-lead-constellation --profile crossplane-lab --query 'Role.AssumeRolePolicyDocument'
aws iam list-attached-role-policies --role-name crossplane-lab-lead-constellation --profile crossplane-lab
```

### 8.5 XRD for the member Agent Space

[`06-devopsagent/member-agentspace-xrd.yaml`](06-devopsagent/member-agentspace-xrd.yaml):

```yaml
apiVersion: apiextensions.crossplane.io/v1
kind: CompositeResourceDefinition
metadata:
  name: xmemberagentspaces.lab.example.org
spec:
  group: lab.example.org
  names:
    kind: XMemberAgentSpace
    plural: xmemberagentspaces
  claimNames:
    kind: MemberAgentSpace
    plural: memberagentspaces
  versions:
    - name: v1alpha1
      served: true
      referenceable: true
      schema:
        openAPIV3Schema:
          type: object
          properties:
            spec:
              type: object
              required:
                - name
              properties:
                name:
                  type: string
                  minLength: 1
                  maxLength: 255
                description:
                  type: string
                  maxLength: 1000
            status:
              type: object
              properties:
                agentSpaceId:
                  type: string
                agentSpaceArn:
                  type: string
                constellationRoleArn:
                  type: string
```

- **The claim only exposes `name` and `description`.** The region, the lead, and the relationship are fixed by the platform. The lead ARN isn't needed in the Composition at all: the member role trusts the **member's own** ARN, and only the script uses the lead ARN.
- **`minLength` / `maxLength`** match the AWS API limits, so bad names are rejected at apply time.
- **`spec.name`** is the Agent Space's display name in AWS, separate from the claim's `metadata.name`.
- **`status` fields** must be declared before a Composition can write them. They pass data between composed resources, and they're outputs: in v1, the claim mirrors the XR's status, so the script reads them from the claim.

### 8.6 Composition: three resources, with a value passed between them

[`06-devopsagent/member-agentspace-composition.yaml`](06-devopsagent/member-agentspace-composition.yaml):

```yaml
apiVersion: apiextensions.crossplane.io/v1
kind: Composition
metadata:
  name: xmemberagentspaces-aws
spec:
  compositeTypeRef:
    apiVersion: lab.example.org/v1alpha1
    kind: XMemberAgentSpace
  mode: Pipeline
  pipeline:
    - step: patch-and-transform
      functionRef:
        name: crossplane-contrib-function-patch-and-transform
      input:
        apiVersion: pt.fn.crossplane.io/v1beta1
        kind: Resources
        resources:
          - name: agent-space
            base:
              apiVersion: devopsagent.aws.upbound.io/v1beta1
              kind: AgentSpace
              spec:
                providerConfigRef:
                  name: lab-account
                forProvider:
                  region: us-east-1
            patches:
              - type: FromCompositeFieldPath
                fromFieldPath: spec.name
                toFieldPath: spec.forProvider.name
              - type: ToCompositeFieldPath
                fromFieldPath: status.atProvider.arn
                toFieldPath: status.agentSpaceArn
              - type: FromCompositeFieldPath
                fromFieldPath: spec.description
                toFieldPath: spec.forProvider.description
              - type: ToCompositeFieldPath
                fromFieldPath: status.atProvider.agentSpaceId
                toFieldPath: status.agentSpaceId

          - name: constellation-role
            base:
              apiVersion: iam.aws.upbound.io/v1beta1
              kind: Role
              spec:
                providerConfigRef:
                  name: lab-account
            patches:
              - type: CombineFromComposite
                combine:
                  variables:
                    - fromFieldPath: status.agentSpaceArn
                  strategy: string
                  string:
                    fmt: '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"aidevops.amazonaws.com"},"Action":["sts:AssumeRole","sts:TagSession"],"Condition":{"StringEquals":{"aws:SourceAccount":"921561099755","aws:SourceArn":"%s"}}}]}'
                toFieldPath: spec.forProvider.assumeRolePolicy
                policy:
                  fromFieldPath: Required
              - type: ToCompositeFieldPath
                fromFieldPath: status.atProvider.arn
                toFieldPath: status.constellationRoleArn

          - name: constellation-access
            base:
              apiVersion: iam.aws.upbound.io/v1beta1
              kind: RolePolicyAttachment
              spec:
                providerConfigRef:
                  name: lab-account
                forProvider:
                  policyArn: arn:aws:iam::aws:policy/service-role/AIDevOpsConstellationAccessPolicy
                  roleSelector:
                    matchControllerRef: true
```

#### Passing the Agent Space's ARN to the role

```
AgentSpace ──ToCompositeFieldPath──▶ XR status.agentSpaceArn ──CombineFromComposite──▶ Role trust policy
```

- **`ToCompositeFieldPath`** copies **from** a composed resource **to** the XR, the reverse of `FromCompositeFieldPath`.
- **`CombineFromComposite`** builds one string from XR fields. `fmt` is a Go format string, and each `%s` is replaced by a variable in order. The value is in **single quotes**, so YAML keeps the JSON's double quotes and braces as text.
- **It takes several reconciles,** because AWS assigns the ARN only after creating the space:
  1. The `AgentSpace` is created, and `status.agentSpaceArn` is still empty.
  2. The provider creates the space and reports `status.atProvider.arn`.
  3. A later reconcile copies the ARN to the XR, and the role gets its trust policy.
- **`policy: fromFieldPath: Required`** matters here. With the default, `Optional`, a missing input is silently skipped, so the role would be rendered without a trust policy and AWS would reject it. With `Required`, the missing value shows up as a temporary error on the XR, which clears once the ARN exists.

#### Other details

- **`roleSelector.matchControllerRef: true`** selects the `Role` owned by the same XR. Its name is generated, so it can't be written in advance.
- **No `metadata.name` in any `base`.** These MRs are cluster-scoped, so a fixed name would collide between claims. Crossplane generates unique names.
- **The same managed policy is used on both sides.** AWS limits each call with a session policy based on the relationship, so only the trust policies differ.

```bash
kubectl apply -f 06-devopsagent/member-agentspace-xrd.yaml --context kind-crossplane-lab
kubectl get xrd --context kind-crossplane-lab   # ESTABLISHED and OFFERED
kubectl apply -f 06-devopsagent/member-agentspace-composition.yaml --dry-run=server --context kind-crossplane-lab
kubectl apply -f 06-devopsagent/member-agentspace-composition.yaml --context kind-crossplane-lab
```

Apply the XRD first. Otherwise the dry run warns `CustomResourceDefinition ... not found`, because the XR type doesn't exist yet. YAML files may use CRLF line endings, because kubectl handles both. Shell scripts may not.

### 8.7 The claim

[`06-devopsagent/member-agentspace-claim.yaml`](06-devopsagent/member-agentspace-claim.yaml):

```yaml
apiVersion: lab.example.org/v1alpha1
kind: MemberAgentSpace
metadata:
  name: member-space-a
  namespace: team-a
spec:
  name: member-agent-space-a
  description: Member Agent Space created by Crossplane, led by lead-agent-space
```

**Keep `metadata.name` short.** The IAM role name is the claim name plus two suffixes (about 12 extra characters), and IAM allows at most 64.

```bash
kubectl apply -f 06-devopsagent/member-agentspace-claim.yaml --context kind-crossplane-lab
kubectl get memberagentspaces -n team-a --context kind-crossplane-lab
kubectl get agentspaces.devopsagent.aws.upbound.io,roles.iam.aws.upbound.io,rolepolicyattachments.iam.aws.upbound.io --context kind-crossplane-lab

kubectl get memberagentspace member-space-a -n team-a --context kind-crossplane-lab \
  -o jsonpath='{.status.agentSpaceId}{"\n"}{.status.agentSpaceArn}{"\n"}{.status.constellationRoleArn}{"\n"}'
```

The `AgentSpace` appears first, then the `Role`, then the attachment. The claim creates the space and role, but **no constellation yet.** The two spaces exist side by side until the script connects them.

Verify in AWS. `${ROLE##*/}` keeps everything after the last `/`, turning the role ARN into its name:

```bash
aws devops-agent list-agent-spaces --region us-east-1 --profile crossplane-lab
ROLE=$(kubectl get memberagentspace member-space-a -n team-a --context kind-crossplane-lab -o jsonpath='{.status.constellationRoleArn}')
aws iam get-role --role-name "${ROLE##*/}" --profile crossplane-lab --query 'Role.AssumeRolePolicyDocument'
```

The trust policy's `aws:SourceArn` must be the **member's** ARN.

### 8.8 How a connection side is created (CLI)

Each side takes two commands:

1. **`register-service --service agentspace`** registers a constellation role. Its details contain only `assumableRoleArn`, the identity the space uses when calling linked spaces. It takes no Agent Space ID, because registrations are **account-level**, and it returns a `serviceId`.
2. **`associate-service`** creates the side: `--agent-space-id` (your side), `--service-id` (your registration), and `--configuration '{"agentspace":{"targetAgentSpaceArn":...,"relationshipType":...}}'`.

**`relationshipType` names the target's role, not your own.** This was inferred from the AWS troubleshooting messages: choosing "Connect as member" can fail with *"...already has a lead association"*. It was then confirmed in the console, where the member's connection showed **Role of connected space: Lead**.

| Side | `--agent-space-id` | `targetAgentSpaceArn` | `relationshipType` |
|---|---|---|---|
| Member | member | lead | `lead` |
| Lead | lead | member | `member` |

**`associate-service` overwrites the existing association with the same `serviceId`** on that space. So:

- Never use `--service-id aws`. That's the monitoring association.
- **Give each connection side its own registration.** A second member reusing the lead's registration would replace the first member's connection.

Status values seen: `pending-confirmation` with one side created, and `valid` once both exist. The console's **Constellations** tab shows `Pending` or `Active`, and the **Role of connected space** column shows the **other** space's role. Once connected, AWS fills in `targetAgentSpaceName` and `targetAgentSpaceDescription` on each side.

### 8.9 Connect with `connect.sh`

[`06-devopsagent/connect.sh`](06-devopsagent/connect.sh) runs **on your machine** with the AWS CLI. Crossplane isn't involved.

```bash
bash 06-devopsagent/connect.sh member-space-a team-a
```

1. Reads the member's ID, ARN, and role ARN from the claim's status. It stops if the claim isn't ready.
2. Looks up the lead role's ARN. It stops if the role isn't applied.
3. For each side, it skips if a connection to the target already exists. Otherwise it registers the role (`<claim>-to-lead` or `lead-to-<claim>`) and runs `associate-service`.
4. Prints both sides' constellation associations.

Safety measures:

- `set -euo pipefail`, and LF line endings.
- It refuses service ID `aws`, and selects associations only by target ARN.
- It strips the `\r` that the Windows AWS CLI can add to text output, and treats the CLI's `None` as "not found".
- It's safe to re-run: a second run reports `already connected; skipping` for both sides.

Then refresh the **Constellations** tab on both spaces and check for `Active`.

### 8.10 Teardown

**Order matters.** Crossplane doesn't know about the connections. Deleting the claim first would leave the lead's side `Broken` and the registrations behind.

```bash
bash 06-devopsagent/disconnect.sh member-space-a team-a                               # 1. connections + registrations
kubectl delete -f 06-devopsagent/member-agentspace-claim.yaml --context kind-crossplane-lab   # 2. member space, role, attachment
kubectl delete -f 06-devopsagent/lead-constellation-role.yaml --context kind-crossplane-lab   # 3. lead role (optional)
```

[`disconnect.sh`](06-devopsagent/disconnect.sh) reads the member's IDs from the claim, so run it **before** deleting the claim. For each side, it finds the association by target ARN, disassociates it, then deregisters its service. `deregister-service` only works once a service has no associations, so the script retries for up to 25 seconds.

The manual equivalents:

```bash
aws devops-agent list-associations --region us-east-1 --agent-space-id <space-id> \
  --query "associations[?serviceId=='<service-id>'].associationId" --output text
aws devops-agent disassociate-service --region us-east-1 --agent-space-id <space-id> --association-id <association-id>
aws devops-agent deregister-service --region us-east-1 --service-id <service-id>
```

Final checks:

```bash
kubectl get managed --context kind-crossplane-lab                          # No resources found
aws devops-agent list-agent-spaces --region us-east-1 --query "agentSpaces[].name"            # lead-agent-space only
aws devops-agent list-associations --region us-east-1 --agent-space-id 6e921899-6979-4a3b-8926-05f195bca9be \
  --query "associations[].serviceId"                                                         # ["aws"] only
aws devops-agent list-services --region us-east-1 --query "services[].serviceType"           # ["github"] only
```

The XRDs, Compositions, function, and providers can stay installed, since they cost nothing in AWS. Remove them only after `kubectl get managed` is empty.

### 8.11 Troubleshooting

| Symptom | Likely cause |
|---|---|
| XR shows an error about missing `status.agentSpaceArn` | Normal for a minute after creating the claim. If it persists, check the `AgentSpace`'s `status.atProvider.arn` and conditions |
| Role fails with a policy document error | Invalid trust policy JSON |
| Second claim's attachment stuck | A fixed `metadata.name` in a `base` |
| Connection stays `Pending` | The other side is missing, both sides used the same role, or an ARN is wrong |
| `This AgentSpace already has a lead association` | The member already has a lead. A space can have only one |
| `deregister-service` fails | The service still has an association. Disassociate first |
| A lead-side connection disappeared after connecting another member | Two connections shared one `serviceId`, so `associate-service` overwrote the first |

---

## Quick reference: rebuild and teardown

Run everything from the repo root in Git Bash, with `source setup.rc` first. Each step's details are in the sections above.

### Rebuild

**1. Cluster and platform.** Skip this if the cluster is already running.

```bash
kind create cluster --config 00-setup/kind-config.yaml
bash 00-setup/install-crossplane.sh
kubectl apply -f 01-provider/provider.yaml --context kind-crossplane-lab
kubectl apply -f 06-devopsagent/providers.yaml --context kind-crossplane-lab
kubectl apply -f 04-composition/function.yaml --context kind-crossplane-lab
kubectl get providers,functions --context kind-crossplane-lab        # wait until all are HEALTHY
bash 01-provider/create-secret.sh
kubectl apply -f 01-provider/provider-config.yaml --context kind-crossplane-lab
kubectl apply -f 06-devopsagent/member-agentspace-xrd.yaml --context kind-crossplane-lab
kubectl get xrd --context kind-crossplane-lab                        # wait until ESTABLISHED and OFFERED
kubectl apply -f 06-devopsagent/member-agentspace-composition.yaml --context kind-crossplane-lab
```

The providers and function install the types that later files use, so wait for `HEALTHY` before applying the ProviderConfig. In the same way, the Composition needs its XRD to be established first.

**2. The constellation.**

```bash
kubectl create namespace team-a --context kind-crossplane-lab        # only on a new cluster
kubectl apply -f 06-devopsagent/lead-constellation-role.yaml --context kind-crossplane-lab
kubectl apply -f 06-devopsagent/member-agentspace-claim.yaml --context kind-crossplane-lab
kubectl get memberagentspaces -n team-a --context kind-crossplane-lab -w   # wait for READY, then Ctrl+C
bash 06-devopsagent/connect.sh member-space-a team-a
```

Then check the console's **Constellations** tab on both spaces for `Active`.

### Teardown

**1. The constellation.** The order matters: disconnect first, because the script reads IDs from the claim.

```bash
bash 06-devopsagent/disconnect.sh member-space-a team-a
kubectl delete -f 06-devopsagent/member-agentspace-claim.yaml --context kind-crossplane-lab
kubectl delete -f 06-devopsagent/lead-constellation-role.yaml --context kind-crossplane-lab
kubectl get managed --context kind-crossplane-lab                    # wait for "No resources found"
```

**2. The cluster (optional).** Only after `kubectl get managed` is empty. Otherwise, nothing is left to clean up AWS.

```bash
kind delete cluster --name crossplane-lab
```

`lead-agent-space`, its monitoring association, and the GitHub registration are never touched by either process.
