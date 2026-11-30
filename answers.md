
## Q1. Terraform: structuring multiple environments

### The layout

```
terraform/
├── modules/                      # BUILDING BLOCKS: no backend, no provider config, no env names
│   ├── registry/                 # account IDs, CIDRs, regions: the single source of truth
│   ├── network/                  # VPC, subnets, NAT (single | per_az)
│   ├── hub-peering/              # spoke <-> internal peering, both sides
│   ├── alb/                      # ALB + optional WAF
│   ├── ecs-service/              # task def, service, TG, autoscaling, optional night schedule, alarms
│   ├── rds-postgres/             # Postgres + optional cross-region DR replica
│   ├── alarms/                   # same alarms everywhere; routing = page | ticket | none
│   └── ecr-repository/
│
├── stacks/                       # ROOT MODULES: one state file each, SAME code for every env
│   ├── bootstrap/                # state bucket, CI OIDC roles (plan / apply)      all accounts
│   ├── network/                  # VPC + peering to hub                             all 4 envs
│   ├── platform/                 # ECS cluster, ALB(+WAF), SNS alarm topics         all 4 envs
│   ├── database/                 # RDS (+DR replica)                                dev/stg/prod
│   ├── service/                  # ONE ECS service, instantiated per service        any env
│   └── ecr/                      # ECR repos + cross-account pull policy            internal
│
├── envs/                         # CONFIG ONLY: every difference between envs lives here
│   ├── dev/
│   │   ├── env.tfvars
│   │   ├── network.tfvars
│   │   ├── platform.tfvars
│   │   ├── database.tfvars
│   │   └── service/omnichat-app.tfvars
│   ├── staging/ …                (same files)
│   ├── prod/ …                   (same files)
│   └── internal/
│       ├── network.tfvars, platform.tfvars, ecr.tfvars     # no database.tfvars
│       └── service/internal-admin.tfvars                    # internal services reuse stacks/service
│
└── scripts/tf                    # tf <env> <stack>[/<instance>] plan|apply
```

**State:** one S3 bucket per AWS account (`omnichat-tfstate-<env>`) with S3-native locking. The key is `<stack>[/<instance>]/terraform.tfstate`. So prod has `network`, `platform`, `database` and `service/omnichat-app`, which are 4 small state files.

```
         ┌──────────── internal account ────────────┐
         │ VPC 10.0/16  ECR repos  internal services │
         └───────▲───────────▲───────────▲──────────┘
          peering│    peering│    peering│      (ECR pull: repo policy lists spoke accounts)
     ┌───────────┴┐  ┌───────┴────┐  ┌───┴─────────┐
     │ dev acct   │  │ staging    │  │ prod acct   │
     │ 10.10/16   │  │ 10.20/16   │  │ 10.30/16    │──► DR region: RDS replica
     └────────────┘  └────────────┘  └─────────────┘
   each account: network ─► platform ─► database ─► service/* (each its own state)
```

### The core ideas

1. **Code is shared and config differs.** dev, staging and prod run *the same* stack code, and only the `envs/<env>/*.tfvars` change. So staging tests the code that prod will run, and the environments can't slowly drift apart in structure. Without this, you end up with three copies of `main.tf` that someone forgets to keep in sync.
2. **Differences are typed variables in modules, not `if env == "prod"`.** Modules never see an env name. They see `multi_az = true`, `nat_gateway_mode = "per_az"` or `waf = {…}`. A new env picks its settings without touching module code.
3. **Module defaults are the safe ones.** `multi_az`, `deletion_protection` and per-AZ NAT default to the prod values. Non-prod *opts down* on purpose, so a forgotten variable costs money instead of losing data.
4. **State is split by blast radius and change rate.** Network changes about once a year, the database rarely, services weekly. An app change can't plan a DB replacement because the DB isn't in that plan. Plans are also fast and locks don't block each other.
5. **Each account is its own boundary.** State buckets are per account. The provider has `allowed_account_ids`, so dev config can *never* be applied with prod credentials. CI assumes `terraform-plan` (read-only) or `terraform-apply` roles through OIDC, with no long-lived keys.
6. **Stacks pass outputs through SSM parameters** (for example `/omnichat/network/vpc_id`), not through `terraform_remote_state`. That is an explicit contract between stacks, and a stack needs no read access to another stack's state, which may contain secrets.
7. **The registry module is the one place for org facts.** Account IDs, CIDRs and regions live there. ECR pull policies and peering read from it.


### How it grows

- **New environment (e.g. `perf`):** create the account, apply `bootstrap`, add 1 line to the registry, copy `envs/staging/` to `envs/perf/` and adjust it. Re-apply `internal/ecr` so the account gets pull access. **No new Terraform code.**
- **New service:** add the ECR repo name to `internal/ecr.tfvars` and add `envs/<env>/service/<name>.tfvars` per env. Each one gets its own state. **No new Terraform code.** A service with its own resources (an SQS queue, an S3 bucket) gets its own stack, or optional inputs on the service stack.
- **Changing a module:** one PR. CI plans *every* affected env and stack, then applies dev → staging → prod in order, with a human approval before prod. The order of applies is how a change gets promoted.


Sample code is in `terraform/`. It is written to pass `terraform validate` (run `scripts/validate-all.sh`). Good files to show live:
`envs/dev/service/omnichat-app.tfvars` next to `envs/prod/service/omnichat-app.tfvars`, `modules/ecs-service/main.tf`, `modules/rds-postgres/main.tf` and `scripts/tf`.

---

## Q2. MongoDB: the conversations collection keeps growing



### My answer: **C (tier the data), plus a cleanup step first and B planned for later**

1. **Do first: hygiene (cheap and quick).** Agree a retention policy, use TTL indexes for data we may delete, drop unused indexes, check compression (zstd), and fix unbounded embedded arrays (store one message per document, or use the bucket pattern). This often removes a large share of the growth and write load before any infrastructure changes.
2. **Main fix: C, tiering.** Conversation data is time-based and almost all access is recent. Atlas Online Archive moves documents older than N days (by `lastMessageAt`) to cheap object storage automatically, and they can still be queried through a federated connection string. Disk, backup size, index size and the working set all stop growing with total history, so the hot cluster stays small and fast.
3. **Short-term buffer: A, but only as a buffer.** Turn on storage and tier auto-scaling now so nothing breaks while we do steps 1 and 2. It isn't the strategy, because cost grows every month and vertical scaling has a limit.
4. **Plan B (sharding) for when write throughput is the real limit.** Tiering shrinks storage, but **it doesn't reduce write load**, because all writes go to recent data. If writes keep growing past what one primary can handle, shard. Choose the shard key now, while there's no pressure, e.g. `{tenantId: 1, conversationId: "hashed"}`. Never use a timestamp or `ObjectId` alone, because that sends every write to one shard.

### Why not the others

- **A, scale up alone:** pays more every month for data that's almost never read. It hides the problem and doesn't fix it.
- **B, shard now:** it's the right tool for write *throughput*, but it's operationally heavy and a bad shard key is hard to undo. It also shards the cold data we should be moving out.
- **D, split tenants or workloads:** right if one tenant dominates (noisy neighbour, compliance, data residency), or if analytics queries hit the primary (use an analytics node or a separate cluster). That's a targeted fix, not the general one.

### What would change my answer

- Writes, not disk, are the bottleneck → **B** moves up to step 2.
- One or two tenants make up most of the data → **D** for those tenants.
- Users often search their full history → tiering still works, but the app's search path has to query the archive (slower), or we keep a search index elsewhere.

---

## Q3. Compute: where should a new service run?


### My answer: **A, ECS on Fargate, by default**

- **We get the existing platform for free.** The service is one more `envs/<env>/service/<name>.tfvars` on the same cluster, ALB, alarms, deploy pipeline and runbooks. A second compute platform costs more to run than it saves.
- **There are no servers to patch or scale,** which matters for a small team.
- **It fits most of the likely workloads:** APIs, WebSockets, workers and scheduled tasks (ECS scheduled tasks).

### Exceptions and why not the others

- **D, Lambda:** the right choice *if* the service is event-driven and mostly idle: S3 or EventBridge triggers, light queue consumers, webhooks. It costs nothing when idle. It's a poor fit for steady traffic, WebSockets, work over 15 minutes, or heavy connections to Postgres without RDS Proxy.
- **B, ECS on EC2:** same API as Fargate, so it's an easy move later. Worth it when the footprint is large and steady (reserved or Savings Plan EC2 is meaningfully cheaper than Fargate at scale), or when we need GPUs, specific instance types, or daemons. Not for one new service.
- **C, EKS:** a whole new platform: control-plane upgrades, add-ons, ingress, IAM for service accounts, and a second deploy model. Worth it only if we decide to move *many* services to Kubernetes for its ecosystem or portability. One new service is not that decision.

### What would change my answer

The workload is event-driven glue → **D**. We need GPUs, or we have a large steady fleet where cost matters → **B**. The company decides to standardise on Kubernetes → **C**, as a platform decision rather than a per-service one.

---

## Q4. Observability: a noisy error alarm



### My answer: **B, plus fixing the deploy itself. The alarm is partly right.**

The alarm is noisy, **but it's also telling the truth: every deploy gives users errors.** Making the alarm quiet without fixing that just hides a real (small) outage that happens several times a week.

1. **Fix the cause (the real fix):**
   - Graceful shutdown: on SIGTERM, fail readiness, finish in-flight requests, then exit. ECS `stopTimeout` must be longer than that.
   - Target group `deregistration_delay` longer than the longest normal request. Health-check grace period long enough for startup.
   - `minimumHealthyPercent = 100`, `maximumPercent = 200`, so capacity never drops during a deploy.
   - A readiness endpoint that only returns OK once the app has warmed up (DB pool, caches).
   - A deployment circuit breaker with automatic rollback.
2. **Make the page match real impact (B):** 1 of 1 datapoints over 1 minute pages on any blip. Use **3 of 5 one-minute datapoints**, and add a **minimum-traffic guard** with metric math: only evaluate when requests per minute are above N. Even better long term: **SLO burn-rate alerts** (a fast burn pages, a slow burn opens a ticket).
3. **Keep it visible:** a separate *non-paging* alert or dashboard panel for "5xx during deploy", so we know if the fix in step 1 regresses.

### Why not the others

- **A, raise the threshold to 5%:** a real outage at 3% would never page. It trades noise for blindness and doesn't fix anything.
- **C, mute during deploys:** deploys are *the* riskiest moment. A bad release that breaks 100% of requests would be muted exactly when it happens. If anything, alarms should be most active during deploys and should trigger rollback.
- **D, ticket instead of page:** sustained 5xx in prod hurts customers, so it should page. Only the deploy-blip version belongs in a ticket.

---

## Q5. Security: AWS permissions for an AI agent


### Key point: `terraform plan` is not read-only from a security point of view

- Plan **reads the full state**, and state often contains secrets in plain text.
- Plan **runs code the author controls**: `data "external"` runs any program at plan time, and `init` downloads any provider or module the code points at.
- So whoever writes the code *and* has plan credentials can **read and exfiltrate anything the plan role can read**, including prod secrets. "Read-only" access to prod is still access to prod's data.

### My answer: **A, with one fix. Treat agent PRs like PRs from an external fork.**

The agent gets **no AWS credentials**. It writes code, pushes, and **CI runs the plan and posts it on the PR**. The agent reads that comment and iterates, so it can still check its own work, just a few minutes slower.

The fix matters: **in A, CI is now running agent-written code with credentials**, so the same exfiltration risk moves to CI unless I lock that down:

- **Policy check before plan** (conftest or OPA): no `data "external"`, providers and modules only from an allowlist or mirror, lockfile enforced.
- **CI runner egress restricted** to AWS APIs and our registry mirror, so even a successful injection has nowhere to send data.
- **Get secrets out of state:** `manage_master_user_password` for RDS, plus ephemeral or write-only values. The plan role can't call `secretsmanager:GetSecretValue` or read data-plane objects outside the state bucket.
- **Automatic plans for dev and staging. Prod plans need a human to approve the workflow run** after looking at the diff, the same as GitHub's "approve workflows from forks" control.
- **Applies only from `main`, after human review,** through a separate apply role the PR workflow can never assume.

### Why this still holds as agents get more capable

The control is at a **boundary the agent doesn't hold credentials for**: CI with OIDC roles, policy checks and human approval. It doesn't depend on the agent behaving well. A more capable, longer-running, more connected agent can do more inside its sandbox, but it can't widen its own access. The things that grow with capability (running commands, calling tools, working unattended) are what make holding credentials dangerous, so they're not a reason to hand any over.

### Why not the others

- **B, short-lived plan-only role everywhere, including prod:** "short-lived" doesn't help, because a prompt-injected agent only needs a few minutes. Plan-only still means reading prod state and its secrets, and the agent controls what plan executes. This is exactly the access I don't want an autonomous system to hold.
- **C, full access in an isolated sandbox:** a good *addition*, not a replacement. A no-data sandbox account (no peering, no prod trust, budget alarm, auto-nuked) is great for "does this apply at all?". But it can't tell the agent what its change does to *our* real environments, which is what plan is for.
- **D, apply rights in dev and staging:** gives the agent write access to shared environments and to whatever data they hold. Staging is often peered with internal (Q1), so it's not isolated. Human approval on prod doesn't help if the damage happened in staging or was data exfiltration.

