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
| 3 | Install the AWS S3 provider, credentials Secret, and `ProviderConfig` | Next |
| 4 | Create a raw managed resource (S3 bucket) | |
| 5 | Write an XRD (your own API) | |
| 6 | Write a Composition (function pipeline) | |
| 7 | Create an XR, plus one legacy XRD with a claim | |
| 8 | Compose multiple resources, then clean up | |

## Repository layout

```
crossplane_lab/
  setup.rc           # shell env vars for the lab (no secrets)
  00-setup/          # kind cluster config + Crossplane install script
  01-provider/       # provider + ProviderConfig (no secrets!)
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
