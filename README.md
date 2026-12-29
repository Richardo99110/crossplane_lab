# crossplane_lab

A hands-on lab for learning how to use [Crossplane v2](https://docs.crossplane.io/) on Kubernetes to deploy infrastructure to AWS.

The goal is to learn how to write the core Crossplane files (XRDs, Compositions, and composite resources/claims) and use them to create real resources in AWS.

## How this lab works

- **Crossplane runs locally** in a [kind](https://kind.sigs.k8s.io/) cluster on this machine. No EKS cluster is needed.
- **Resources are created in AWS.** Crossplane, running in the local cluster, calls the AWS APIs using an IAM user's credentials.
- **Crossplane v2** is used. In v2:
  - Composite resources (XRs) can be namespaced and created directly, so claims are optional.
  - Claims still work, but only with legacy cluster-scoped XRDs (`scope: LegacyCluster`).
  - Compositions must use pipeline mode with functions (for example `function-patch-and-transform`).
  - XRDs use `apiVersion: apiextensions.crossplane.io/v2`.

All commands below are for **Git Bash** on Windows.

## Roadmap

| Step | Topic | Status |
|------|-------|--------|
| 1 | Tooling, local cluster, and AWS credentials | Done |
| 2 | Install Crossplane v2 with Helm | Done (v2.5.0) |
| 3 | Install the AWS S3 provider, credentials Secret, and `ClusterProviderConfig` | Done (provider v2.11.0) |
| 4 | Create a raw managed resource (S3 bucket) | Done |
| 5 | Write an XRD (your own API) | Next |
| 6 | Write a Composition (function pipeline) | |
| 7 | Create an XR, plus one legacy XRD with a claim | |
| 8 | Compose multiple resources, then clean up | |

## Repository layout

```
crossplane_lab/
  setup.rc           # shell env vars for the lab (no secrets)
  00-setup/          # kind cluster config + Crossplane install script
  01-provider/       # provider, Secret script, ClusterProviderConfig (no secrets!)
  02-managed/        # raw managed resources
  03-xrd/
  04-composition/
  05-claims/
```

Folders are added as the lab progresses.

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

Start Docker Desktop, then check that each tool responds:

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
| kind | Creates and deletes local Kubernetes clusters ("Kubernetes IN Docker") |
| kubectl | Talks to a running cluster's API server to create, read, update, and delete objects |
| Helm | Installs packaged applications (charts) into a cluster; used to install Crossplane |
| AWS CLI | Manages AWS credentials and lets you check resources in your account |

### 1.2 Create the kind cluster

The cluster is defined in [`00-setup/kind-config.yaml`](00-setup/kind-config.yaml):

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: crossplane-lab
nodes:
  - role: control-plane
```

Create the cluster and check it:

```bash
kind create cluster --config 00-setup/kind-config.yaml
kubectl cluster-info --context kind-crossplane-lab
kubectl get nodes
```

The node should show `Ready` after about a minute.

To delete the cluster when you're done:

```bash
kind delete cluster --name crossplane-lab
```

#### Understanding the config file

- **`apiVersion` and `kind`** work as a pair to identify the schema of a YAML file. `apiVersion` names an API group and version (`kind.x-k8s.io/v1alpha4` is kind's config format). `kind` picks one object type within that group (`Cluster`). This has nothing to do with the Crossplane version. The same pattern appears in every Kubernetes and Crossplane file:

  | apiVersion | kind | What it is |
  |---|---|---|
  | `kind.x-k8s.io/v1alpha4` | `Cluster` | kind's cluster config |
  | `apiextensions.crossplane.io/v2` | `CompositeResourceDefinition` | a Crossplane XRD |
  | `s3.aws.upbound.io/v1beta1` | `Bucket` | an AWS S3 bucket managed resource |

- **`nodes`** lists the machines in the cluster. kind runs each node as a Docker container.
  - A **control-plane** node runs the cluster's core components: the API server (what kubectl talks to), etcd (the database of all objects), the scheduler, and the controllers.
  - A **worker** node runs workloads.
  - With a single node, kind lets the control-plane node run workloads too, which is enough for this lab.

- **kind vs kubectl**: kind manages whether a cluster exists. kubectl manages what's inside it. They connect through `~/.kube/config`, where kind adds a context named `kind-crossplane-lab`.

#### What kind runs in Docker

- **Container names:** kind names each node's container `<cluster-name>-<role>`. This cluster's single node is `crossplane-lab-control-plane`, which is also the node name in `kubectl get nodes`. Extra nodes would be named like `crossplane-lab-worker` and `crossplane-lab-worker2`.
- **The `kindest/node` image:** prebuilt and published on Docker Hub by the kind project. We didn't build it. Each kind release has a built-in default tag, which sets the cluster's Kubernetes version. Docker pulled it automatically on the first `kind create cluster`. The `apiVersion` in the config plays no part. It only tells kind how to read the file.
- **What's inside:** containerd (a container runtime), kubelet (the node agent), and kubeadm (which set up the control plane). Pods run as containers **inside** the node container, so `docker ps` shows only the node. To see the pods' containers:

  ```bash
  docker ps
  docker exec crossplane-lab-control-plane crictl ps
  docker image ls kindest/node
  ```

- **Pinning the Kubernetes version (optional):** this config sets no `image:`, so kind used its default. To pin it, add `image: kindest/node:v1.xx.x@sha256:...` under the node, using a tag and digest from the [kind release notes](https://github.com/kubernetes-sigs/kind/releases). It takes effect only when the cluster is created.

### 1.3 AWS credentials

1. In the AWS console, create an IAM user for the lab (for example `crossplane-lab`) and attach `AmazonS3FullAccess`. Permissions will be widened later only if needed.
2. Create an access key for the user and add it as a named profile in `~/.aws/credentials`:

   ```ini
   [crossplane-lab]
   aws_access_key_id = YOUR_ACCESS_KEY_ID
   aws_secret_access_key = YOUR_SECRET_ACCESS_KEY
   ```

3. Load the lab environment variables from [`setup.rc`](setup.rc) in each new Git Bash session:

   ```bash
   source setup.rc
   ```

4. Confirm the CLI uses the lab user, not another identity:

   ```bash
   aws sts get-caller-identity --profile crossplane-lab
   ```

   The `Arn` should end in `user/crossplane-lab`.

Credentials never go in this repo. In step 3, only the `crossplane-lab` keys are extracted into a Kubernetes Secret, under a `[default]` header that the AWS provider expects. The rest of `~/.aws/credentials` stays on your machine.

### Git Bash tips

- If an interactive command such as `aws configure` hangs, prefix it with `winpty`.
- If `kind` or `kubectl` shows "command not found" after installing, restart Git Bash.

---

## Step 2: Install Crossplane v2 with Helm

This step installs **Crossplane core**, the engine that adds XRDs, Compositions, and package management to Kubernetes. It does **not** install anything AWS-specific. That's the job of providers (step 3).

| Layer | What it does | How it gets installed |
|---|---|---|
| Crossplane core (step 2) | Adds XRDs, Compositions, and package management | Helm chart |
| Provider, e.g. AWS S3 (step 3) | Talks to a cloud API; adds types like `Bucket` | `Provider` YAML applied with kubectl |
| Function, e.g. patch-and-transform (step 6) | Runs the logic in a Composition pipeline | `Function` YAML applied with kubectl |

### 2.1 Helm concepts

- **Chart**: a package of Kubernetes YAML templates, like an installer.
- **Repo**: a web location where charts are published.
- **Release**: one installed copy of a chart in a cluster, with a name you choose.

#### Repos and aliases

```bash
helm repo add crossplane-stable https://charts.crossplane.io/stable
helm repo update
```

- `helm repo add` saves a local **alias** (`crossplane-stable`) for the repo URL and fetches the repo's index once. The alias exists only on your machine, and you can choose any name. Matching the name used in the docs avoids having to adjust copied commands.
- `helm repo update` re-downloads the index for every saved repo, to pick up newly published versions.
- `helm search repo` reads the cached index. No chart is downloaded until `helm install` or `helm pull`.

| Command | What it downloads |
|---|---|
| `helm repo add` | Saves name + URL, fetches the index once |
| `helm repo update` | Refreshes the index of every saved repo |
| `helm search repo` | Nothing (reads the cached index) |
| `helm install` / `helm pull` | The chart itself (`.tgz`) for a specific version |

Other useful commands:

```bash
helm repo list
helm repo remove <alias>
```

Some projects publish charts to OCI registries instead. Those don't need `repo add`: `helm install my-release oci://registry.example.com/charts/mychart --version 1.2.3`.

#### Reading the install command

```bash
helm install crossplane crossplane-stable/crossplane ...
#            ^^^^^^^^^^ ^^^^^^^^^^^^^^^^^ ^^^^^^^^^^
#            release    repo alias        chart name
```

The release name is yours to choose. The chart name is set by the publisher.

### 2.2 Choose and pin a version

```bash
helm search repo crossplane-stable/crossplane --versions | head -n 10
```

This lab uses **2.5.0**. Pinning the version means rebuilding the lab later installs the same thing.

### 2.3 Install with the script

The install is scripted in [`00-setup/install-crossplane.sh`](00-setup/install-crossplane.sh):

```bash
#!/usr/bin/env bash
set -euo pipefail

KUBE_CONTEXT="kind-crossplane-lab"
REPO_ALIAS="crossplane-stable"
REPO_URL="https://charts.crossplane.io/stable"
CHART_NAME="crossplane"
RELEASE_NAME="crossplane"
NAMESPACE="crossplane-system"
CROSSPLANE_VER="2.5.0"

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

Run it:

```bash
bash 00-setup/install-crossplane.sh
```

Why it's written this way:

- `set -euo pipefail` stops the script at the first error.
- `helm upgrade --install` installs on the first run and upgrades on later runs, so the script is safe to re-run. To upgrade Crossplane, change `CROSSPLANE_VER` and run it again.
- `--kube-context` / `--context` pin the target cluster, so the script can't install into the wrong one.
- `--create-namespace` creates `crossplane-system` if it doesn't exist.
- `--wait` makes Helm wait until the pods are ready before reporting success.
- The file must use Unix (LF) line endings. Windows (CRLF) endings make bash fail with errors like `set: pipefail: invalid option`.

#### About the namespace

A namespace is a real object in the cluster, like a folder that groups other objects. It's not a local alias. Names must be lowercase letters, numbers, and `-`, at most 63 characters, and shouldn't start with `kube-`.

`crossplane-system` is a convention, not a requirement. Crossplane's docs and examples assume it, for example when a `ProviderConfig` refers to the credentials Secret. The `-system` suffix is commonly used for namespaces holding platform components.

A new cluster already has these namespaces:

| Namespace | Purpose |
|---|---|
| `default` | Where objects go if no namespace is given |
| `kube-system` | Kubernetes' own components (API server, etcd, scheduler, DNS) |
| `kube-public` | Data readable by everyone; rarely used |
| `kube-node-lease` | Node heartbeat records |
| `local-path-storage` | kind only: a local disk provisioner |

Namespaces for your own software are created when needed, like `crossplane-system` here.

**How objects relate to namespaces:**

- An object **exists in** a namespace. Membership is the `metadata.namespace` field of the object. The namespace isn't inside the pod, and it isn't a physical location: pods from different namespaces run side by side on the same node.
- An object's namespace is set when it's created and can't be changed.
- Names only need to be unique within a namespace.
- Namespaces scope permissions and quotas. For example, a pod normally reads only Secrets in its own namespace.
- Deleting a namespace deletes everything in it.
- Some objects are cluster-scoped and belong to no namespace: nodes, namespaces themselves, XRDs, Compositions, and `ClusterProviderConfig`. List each group with `kubectl api-resources --namespaced=true` or `--namespaced=false`.

**Namespaces vs labels:** labels are the actual tagging feature. An object can have any number of labels, and they can change at any time, but they don't scope access or deletion. Labels work like AWS tags. Namespaces are closer to separate environments with their own rules.

**Creating the namespace separately (optional):** instead of `--create-namespace`, you can define the namespace in YAML and apply it before the Helm install. `kubectl apply` is safe to re-run, while `kubectl create namespace` fails with `AlreadyExists`.

```yaml
# 00-setup/namespace.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: crossplane-system
```

```bash
kubectl apply -f 00-setup/namespace.yaml --context kind-crossplane-lab
```

### 2.4 How the install reaches the cluster

The install command never names a node. Here's how it ends up running there anyway:

1. **Helm picks the cluster** from the current context in `~/.kube/config`, or from `--kube-context`.
2. **Helm renders the chart** into plain Kubernetes YAML (Deployments, ServiceAccounts, RBAC, and so on).
3. **Helm sends the YAML to the API server**, the same as `kubectl apply`.
4. **The Deployment controller** creates the pods described in each Deployment.
5. **The scheduler** chooses a node for each pod. With one node, the choice is automatic.
6. **The kubelet** on that node pulls the Crossplane container image and starts it.

The chart contains YAML, not the engine. The engine is a container image pulled by the node.

Check each part:

```bash
kubectl config current-context
helm get manifest crossplane -n crossplane-system | grep '^kind:' | sort | uniq -c
kubectl get deployments -n crossplane-system
kubectl get pods -n crossplane-system -o wide   # NODE column = crossplane-lab-control-plane
```

### 2.5 Working with multiple clusters (kubeconfig contexts)

Helm and kubectl target the **current context** in the kubeconfig. Each kubeconfig file has exactly one current context.

```bash
kubectl config get-contexts                     # * marks the current one
kubectl config use-context kind-crossplane-lab  # switch (affects all terminals)
kubectl config current-context                  # confirm
```

Ways to target a specific cluster:

- **Per command** (safest): `helm --kube-context <ctx>` or `kubectl --context <ctx>`.
- **Per terminal**: `export KUBECONFIG=~/.kube/lab-config` makes that shell use a different kubeconfig file, with its own current context.
- **Globally**: `kubectl config use-context <ctx>`.

Many tools switch the current context automatically when they add a cluster:

| How the cluster gets added | Switches current context? |
|---|---|
| `kind create cluster` | Yes |
| `minikube start` | Yes |
| `aws eks update-kubeconfig --name <cluster>` | Yes |
| `kubectl config set-context ...` or editing the file by hand | No |

Habit: run `kubectl config current-context` before installing or deleting anything.

### 2.6 Verify the install

```bash
helm list -n crossplane-system
kubectl get pods -n crossplane-system
kubectl api-resources | grep crossplane
```

Expected pods, both `Running`:

- `crossplane-...`: the core controller. It watches XRDs, Compositions, and XRs, and installs providers and functions.
- `crossplane-rbac-manager-...`: manages the permissions providers need.

`kubectl api-resources` should list `compositeresourcedefinitions` and `compositions` (group `apiextensions.crossplane.io`), and `providers` and `functions` (group `pkg.crossplane.io`). Nothing AWS-related appears yet.

#### `helm list` vs `kubectl get pods`

| | `helm list` | `kubectl get pods` |
|---|---|---|
| Shows | Helm releases | Pods in the cluster |
| Columns | Name, namespace, revision, status, chart version, app version | Readiness, status, restarts, age |
| Scope | Only things installed by Helm | Every pod, however it was created, in any state (`Running`, `Pending`, `CrashLoopBackOff`, `Completed`) |
| Health | `deployed` only means Helm applied the YAML successfully | Shows whether containers are actually running |

Both default to the namespace of the current context (usually `default`). Use `-n <namespace>` for one namespace or `-A` for all. `helm list -a` also shows releases in every state, such as pending ones.

Helm stores each release revision as a Secret in the cluster. That's what `helm history` and `helm rollback` use:

```bash
kubectl get secrets -n crossplane-system -l owner=helm
helm history crossplane -n crossplane-system
```

`kubectl get pods -A` also shows kind's own control-plane pods in `kube-system`: the API server, etcd, the scheduler, and so on.

---

## Step 3: AWS S3 provider, credentials Secret, and ClusterProviderConfig

Step 3 connects Crossplane to AWS. Each object answers one question:

| Object | Question it answers | File |
|---|---|---|
| `Provider` | Which cloud APIs can Crossplane talk to? | [`01-provider/provider.yaml`](01-provider/provider.yaml) |
| `Secret` | What are the AWS keys? | [`01-provider/create-secret.sh`](01-provider/create-secret.sh) |
| `ClusterProviderConfig` | Which Secret should the provider log in with? | [`01-provider/cluster-provider-config.yaml`](01-provider/cluster-provider-config.yaml) |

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

- `Provider` is a type that Crossplane core added in step 2.
- `spec.package` is a container image in Crossplane's package registry. Crossplane downloads it and runs it as a pod in `crossplane-system`. The version is pinned. Releases are listed on the [provider-upjet-aws releases page](https://github.com/crossplane-contrib/provider-upjet-aws/releases).
- `metadata.name` is only the object's name in the cluster. `spec.package` decides what gets installed. `crossplane-contrib` is the GitHub organization of community-maintained Crossplane extensions.

Expected result: two providers.

| Provider | Role |
|---|---|
| `crossplane-contrib-provider-aws-s3` | The one requested. Adds the S3 types |
| `crossplane-contrib-provider-family-aws` | Installed automatically as a dependency. Handles AWS authentication for every AWS provider |

Provider pods don't appear in `helm list`, because Crossplane installed them, not Helm.

#### Provider families

The AWS provider is split into one provider per AWS service (`provider-aws-s3`, `provider-aws-ec2`, `provider-aws-iam`, ...), all sharing `provider-family-aws`. Each resource type is a CRD the API server must track, and AWS has close to 1,000 of them. Installing only the services you use keeps the cluster light.

`provider-aws-s3` covers the whole S3 service, not just buckets:

```bash
kubectl api-resources --context kind-crossplane-lab | grep s3.aws.m.upbound.io
```

The output includes `Bucket`, `BucketPolicy`, `BucketVersioning`, `BucketLifecycleConfiguration`, `BucketPublicAccessBlock`, `Object`, and more.

Each type exists in two variants:

- `s3.aws.m.upbound.io`: namespaced (`m`), the Crossplane v2 style. **This lab uses these.**
- `s3.aws.upbound.io`: cluster-scoped legacy style.

### 3.2 Create the credentials Secret

[`01-provider/create-secret.sh`](01-provider/create-secret.sh) pulls only the `crossplane-lab` profile's keys from `~/.aws/credentials` and stores them in a Secret under the `[default]` header the provider expects. Nothing is written to disk:

```bash
kubectl create secret generic aws-secret \
  --context kind-crossplane-lab \
  -n crossplane-system \
  --from-literal=creds="$(printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' \
    "$(aws configure get aws_access_key_id --profile crossplane-lab)" \
    "$(aws configure get aws_secret_access_key --profile crossplane-lab)")"
```

How it works:

- `generic` is the ordinary Secret type for arbitrary key/value data.
- `--from-literal=creds=VALUE` adds one key, `creds`, with the value given on the command line. The ClusterProviderConfig refers to this key by name.
- `"$(...)"` is **command substitution**. Bash runs the inner command, captures its output, and puts that text in place before kubectl runs. The nesting runs inside out:
  1. `aws configure get ... --profile crossplane-lab` prints each key from the profile.
  2. `printf` inserts both keys into an INI template with a `[default]` header.
  3. The outer `$( )` captures the INI text as the value of `creds`.
- The Crossplane docs use `--from-file=creds=./aws-credentials.ini` instead. The result is the same, but our method never writes keys to a file.

Check the Secret without revealing the keys:

```bash
kubectl describe secret aws-secret -n crossplane-system --context kind-crossplane-lab   # shows key name and size only
kubectl get secret aws-secret -n crossplane-system --context kind-crossplane-lab \
  -o jsonpath='{.data.creds}' | base64 -d | head -n 1                                  # should print [default]
```

Notes:

- Secret values are base64-encoded, not encrypted. Anyone who can read the Secret can decode it.
- While the command runs, the keys briefly appear in kubectl's command-line arguments, visible to other processes on the machine. That's acceptable for a personal lab. Shared or production setups use a secret manager or IAM roles.

**Planned improvement to the script:** the current version has two weaknesses.

1. If the profile is missing, it silently creates a Secret with blank keys. Bash's `set -e` doesn't catch failures inside a command substitution used as an argument.
2. Re-running fails with `AlreadyExists`, for example when rotating keys.

The fix is to read the keys into variables, check that they aren't empty, and pipe `kubectl create ... --dry-run=client -o yaml` into `kubectl apply -f -`, which creates or updates the Secret.

### 3.3 Configure the provider

```yaml
apiVersion: aws.m.upbound.io/v1beta1
kind: ClusterProviderConfig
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
kubectl apply -f 01-provider/cluster-provider-config.yaml --context kind-crossplane-lab
kubectl get clusterproviderconfigs.aws.m.upbound.io --context kind-crossplane-lab
kubectl describe clusterproviderconfig.aws.m.upbound.io lab-account --context kind-crossplane-lab
```

`kubectl get providers` doesn't change after this. A `ClusterProviderConfig` is **settings for a provider**, not a provider. It installs or runs nothing.

#### What the config does

- **It points to the Secret, and it doesn't create it.** You create the Secret in 3.2. The config is a signpost to its namespace, name, and key.
- **Providers find it by API group.** `aws.m.upbound.io` belongs to the AWS family provider, so every AWS family provider (S3, EC2, IAM, ...) in this cluster shares it. Providers for other clouds have their own config types. The `Provider` object itself never refers to a config.
- **Resources choose it.** Each managed resource names its config in `spec.providerConfigRef`. If omitted, the resource uses the config named `default`.
- **`ClusterProviderConfig` vs `ProviderConfig`:** a `ClusterProviderConfig` applies to resources in any namespace. A namespaced `ProviderConfig` applies only to resources in its own namespace, which is useful when teams use different AWS accounts.
- The legacy cluster-scoped resources (`*.aws.upbound.io`) use a separate config type, `ProviderConfig.aws.upbound.io`. This lab doesn't use it.

What happens on every **reconcile**, each time the provider checks a resource:

1. The S3 provider sees a `Bucket` and reads its `providerConfigRef`.
2. It reads that `ClusterProviderConfig` and finds the `secretRef`.
3. It reads the `creds` key from `aws-secret`.
4. It calls the AWS API with those keys and creates or corrects the bucket.
5. It repeats this check, so changes made directly in AWS get corrected.

Because the Secret is read on every reconcile, rotating the IAM key only requires re-running `create-secret.sh`. No restart is needed.

```
Provider (provider.yaml)               no reference to any config
ClusterProviderConfig "lab-account"    → points to Secret aws-secret
Bucket (step 4)                        → points to lab-account via providerConfigRef
```

#### This lab's config is named `lab-account`, not `default`

Any valid name works, but `default` is what resources fall back to when they don't set `providerConfigRef`. With no `default` config, **every managed resource in this lab must include**:

```yaml
spec:
  providerConfigRef:
    kind: ClusterProviderConfig
    name: lab-account
```

A resource without it looks for `default`, finds nothing, and reports an error instead of creating anything in AWS. The same applies to resources inside Compositions (step 6).

Several configs can exist side by side, each pointing to the same or a different Secret, such as one per AWS account. Keep the account where a mistake would do the least harm as `default`.

**Renaming a config:** Kubernetes objects can't be renamed. To rename, you create the new one and delete the old one:

1. Change `metadata.name` in the YAML and apply it. This creates a new config alongside the old one.
2. Update every resource's `providerConfigRef` to the new name.
3. Check that no usage records still point to the old config.
4. Delete the old config: `kubectl delete clusterproviderconfig.aws.m.upbound.io default --context kind-crossplane-lab`.

Deleting a config that resources still use leaves them without credentials. Crossplane stops managing them, but the real resources in AWS stay.

#### Usage records

When a resource uses a config, the provider records it in a namespaced `ProviderConfigUsage`, stored in the resource's namespace:

```bash
kubectl get providerconfigusages.aws.m.upbound.io -A --context kind-crossplane-lab
```

The list is empty until step 4 creates a bucket.

### 3.4 What step 3 can't prove

A healthy provider and an accepted config don't prove the credentials work. The provider only uses them when a managed resource needs AWS. Step 4 is the real test.

---

## Step 4: Create a managed resource (S3 bucket)

A **managed resource (MR)** is a Kubernetes object that represents exactly one real resource outside the cluster. You apply a `Bucket`, and the S3 provider creates a matching bucket in AWS and keeps it in sync. Every XRD and Composition later ends up producing MRs like this one.

### Manifests: the file types in this lab

A **manifest** is any YAML file describing Kubernetes objects. Every file applied in this lab is a manifest, and each has a different job:

| Manifest | Type | What it does | Step |
|---|---|---|---|
| `provider.yaml` | `Provider` | Installs the AWS S3 provider | 3 |
| `cluster-provider-config.yaml` | `ClusterProviderConfig` | Tells the provider which credentials to use | 3 |
| `bucket.yaml` | `Bucket` (managed resource) | One real S3 bucket in AWS | 4 |
| XRD | `CompositeResourceDefinition` | Defines your own API, e.g. `XBucket` | 5 |
| Composition | `Composition` | A template of managed resources to create for that API | 6 |
| XR | Your own type, e.g. `XBucket` | A request for infrastructure using your API | 7 |

`bucket.yaml` is neither an XRD nor a Composition. It uses the provider's API directly. In step 6, its contents move into a Composition, with values like the region filled in from the user's request.

### 4.1 Choose a bucket name

S3 bucket names are **globally unique across all AWS accounts**, and must be 3 to 63 characters long, using lowercase letters, numbers, and `-`. By default, Crossplane uses `metadata.name` as the real bucket name.

```bash
echo "crossplane-lab-xy-$RANDOM"   # one way to generate a suffix
```

### 4.2 The manifest

[`02-managed/bucket.yaml`](02-managed/bucket.yaml):

```yaml
apiVersion: s3.aws.m.upbound.io/v1beta1
kind: Bucket
metadata:
  name: <your-unique-bucket-name>
  namespace: default
spec:
  providerConfigRef:
    kind: ClusterProviderConfig
    name: lab-account
  forProvider:
    region: us-east-1
    tags:
      project: crossplane-lab
      step: "4"
      owner: <your-name>
```

- **`apiVersion` / `kind`**: the namespaced v2 Bucket type, added by the S3 provider.
- **`metadata.namespace`**: v2 MRs are namespaced.
- **`providerConfigRef`**: required in this lab, because there's no config named `default`.
- **`forProvider`**: the settings the AWS resource should have. The fields map to the AWS API. To list them:
  ```bash
  kubectl explain buckets.s3.aws.m.upbound.io.spec.forProvider --context kind-crossplane-lab
  ```
- **`step: "4"`** is quoted because tag values must be strings. YAML would read a bare `4` as a number.

### 4.3 Apply and watch

```bash
kubectl apply -f 02-managed/bucket.yaml --context kind-crossplane-lab
kubectl get buckets.s3.aws.m.upbound.io -n default --context kind-crossplane-lab -w
```

Wait until both columns show `True`:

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
kubectl get providerconfigusages.aws.m.upbound.io -A --context kind-crossplane-lab
```

Besides your own tags, the provider adds `crossplane-kind`, `crossplane-name`, and `crossplane-providerconfig`. They show in AWS which Crossplane object owns the bucket. The usage record links the bucket to `lab-account`.

### 4.5 Change it declaratively

Edit a tag in `bucket.yaml`, then re-apply and check AWS:

```bash
kubectl apply -f 02-managed/bucket.yaml --context kind-crossplane-lab
aws s3api get-bucket-tagging --bucket <your-bucket-name>
```

To preview what `apply` would change in the cluster:

```bash
kubectl diff -f 02-managed/bucket.yaml --context kind-crossplane-lab   # empty output = file and cluster match
```

### 4.6 Drift correction

Change the bucket directly in AWS, bypassing Crossplane:

```bash
aws s3api put-bucket-tagging --bucket <your-bucket-name> \
  --tagging 'TagSet=[{Key=changed-by,Value=console}]'
```

The provider puts your tags back on its own at its next scheduled check, within a few minutes. To trigger a check immediately, change the object, for example with an annotation:

```bash
kubectl annotate buckets.s3.aws.m.upbound.io <your-bucket-name> -n default \
  lab/poke="$(date +%s)" --overwrite --context kind-crossplane-lab
aws s3api get-bucket-tagging --bucket <your-bucket-name>
```

#### Why `kubectl apply` doesn't fix drift

`kubectl apply` never talks to AWS. It only updates the object in the cluster. The **provider** updates AWS.

```
bucket.yaml  --kubectl apply-->  Bucket object in cluster  --provider reconcile-->  AWS
```

The provider reconciles in two situations:

- **Event-triggered:** whenever the object changes.
- **Scheduled:** every few minutes, whether or not anything changed.

| Situation | File vs object | Does `apply` change the object? | When AWS gets fixed |
|---|---|---|---|
| You edited the YAML | Different | Yes, so an event fires | Immediately |
| Someone changed AWS | Same | No (`unchanged`), so no event | At the next scheduled check |

`kubectl annotate` works because it changes the object, which fires an event. The annotation's value doesn't matter.

Crossplane restores the **object in the cluster**, not the file on disk, because it never reads your files. If you've edited `bucket.yaml` without applying it, drift correction restores the last applied version.

This differs from Terraform, which only notices drift when you run `plan`. Crossplane corrects drift continuously, with no action from you.

### 4.7 Deletion

```bash
kubectl delete -f 02-managed/bucket.yaml --context kind-crossplane-lab
kubectl get buckets.s3.aws.m.upbound.io -n default --context kind-crossplane-lab
aws s3 ls | grep crossplane-lab
kubectl get providerconfigusages.aws.m.upbound.io -A --context kind-crossplane-lab
```

Deleting the MR deletes the real bucket and its usage record.

- S3 refuses to delete a bucket that still contains objects. The MR stays stuck in deletion until the bucket is emptied.
- `spec.managementPolicies` controls which actions Crossplane may take. Without `Delete` in the list, deleting the MR leaves the real resource in AWS. That's useful for important data.
- Delete MRs **before** removing a provider or the cluster. Otherwise, nothing is left running to clean up AWS, and you'd have to delete the resources by hand.

### Troubleshooting

```bash
kubectl describe buckets.s3.aws.m.upbound.io <your-bucket-name> -n default --context kind-crossplane-lab
```

Check `Conditions` and `Events` at the bottom:

| Message contains | Likely cause |
|---|---|
| `BucketAlreadyExists` | Someone else owns that name. Choose another |
| `InvalidAccessKeyId` / `SignatureDoesNotMatch` | Wrong or blank keys in the Secret. Re-check 3.2 |
| `AccessDenied` | The IAM user lacks S3 permissions |
| `cannot get referenced ProviderConfig` | `providerConfigRef` is missing or misspelled |
