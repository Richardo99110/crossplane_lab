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
| 2 | Install Crossplane v2 with Helm | Next |
| 3 | Install the AWS S3 provider, credentials Secret, and `ProviderConfig` | |
| 4 | Create a raw managed resource (S3 bucket) | |
| 5 | Write an XRD (your own API) | |
| 6 | Write a Composition (function pipeline) | |
| 7 | Create an XR, plus one legacy XRD with a claim | |
| 8 | Compose multiple resources, then clean up | |

## Repository layout

```
crossplane_lab/
  setup.rc           # shell env vars for the lab (no secrets)
  00-setup/          # kind cluster config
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
