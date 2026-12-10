# Launchpad: interview notes

## 2-minute pitch

> "Launchpad is how I ship software on AWS. The app is a small FastAPI service on
> Lambda, but the point is the delivery platform around it.
>
> All infrastructure is Terraform, with remote state in S3 and a reusable module that
> my other two projects also use. GitHub Actions logs in to AWS with OIDC, so there are
> no stored access keys, and the role only trusts my repositories.
>
> Every merge builds the package once, deploys to dev, then waits for approval before prod.
> Deploys are canary releases: a new Lambda version gets 10% of traffic for a minute while
> the script checks smoke tests and that version's error metric. If anything is wrong it
> rolls back automatically by moving the alias, so a bad release affects at most 10% of
> requests for about a minute.
>
> CloudWatch alarms and a dashboard cover errors and latency, and a $10 budget alarm
> protects the bill."

## Design decisions and trade-offs

| Decision | Why | Trade-off / what I'd change at scale |
|---|---|---|
| Lambda + HTTP API instead of ECS/EKS | Zero idle cost, no servers to patch, scales automatically | Cold starts (~1 s with FastAPI); 15-minute limit. For steady high traffic, containers on ECS Fargate would be cheaper. |
| Canary in a bash script instead of CodeDeploy | Every step is visible and explainable; no extra service | CodeDeploy gives the same thing (`Canary10Percent5Minutes`) with less custom code. In a team I would use it. |
| OIDC instead of access keys | No long-lived secrets; credentials last 1 hour; scoped to my repos | None really; this is the AWS-recommended approach. |
| PowerUserAccess + IAM only for `launchpad-*`/`sahayak-*`/`oncall-*` roles | Pipeline can create what it needs but cannot create admins or edit other roles | Still broad for non-IAM services. Production: per-project roles with exact service permissions, plus a permissions boundary. |
| Separate state file per environment | A mistake in dev can't touch prod state | Some duplication of `terraform init` flags (handled in the workflow and Makefile). |
| Terraform owns infra, pipeline owns code (`ignore_changes`) | Infra and code change at different speeds; no fighting | Terraform state doesn't record the live code version; the alias and `/version` endpoint do. |
| Build once, promote the same artifact | What was tested is what ships | None. |
| S3 native locking (`use_lockfile`) | No DynamoDB table needed (Terraform ≥ 1.10) | Requires a recent Terraform version. |

## Likely questions

**What's the difference between a Lambda version and an alias?**
A version is an immutable snapshot of code and config. An alias is a named pointer to a
version, optionally split between two versions with weights. Clients call the alias, so
moving the pointer is the release.

**How does rollback work, and how fast is it?**
`update-alias` back to the old version and clear the weights. It's a single API call that
takes effect in about a second, because the old version still exists. Nothing is rebuilt.

**Why not just `terraform apply` the new code?**
Then Terraform does a big-bang switch with no canary, and infra changes and code changes
get mixed in one step. Separating them keeps code releases fast and reversible.

**How do you keep secrets out of the repo?**
There are none to keep: AWS access is OIDC, and the only config (role ARN, bucket name,
email) is stored as GitHub variables. An app that needed real secrets would read them
from Secrets Manager or SSM Parameter Store at runtime.

**What happens if two people merge at the same time?**
`concurrency: deploy` queues the second run, so deploys never interleave. Terraform
also locks the state file in S3.

**How would you monitor this in production?**
Already: error and p95 latency alarms on the alias, API 4xx/5xx, a dashboard, SNS email.
Next: structured JSON logs with request IDs, X-Ray tracing, and an SLO (e.g. 99.9%
success) with burn-rate alerts instead of single-error alarms.

**What went wrong while building it?**
Testing rollback with a deliberately broken build, the canary caught it through smoke
tests, but Lambda's `Errors` metric stayed at 0. FastAPI catches the exception and returns
a normal HTTP 500, so to Lambda the invocation succeeded. An alarm on Lambda errors would
never have fired for an application bug. I changed the main alarm to API Gateway `5xx`
(what users experience) and kept a separate Lambda-errors alarm for crashes and timeouts.
Lesson: alarm on the symptom users feel, and test your alarms by breaking things on purpose.

**Your first pipeline run failed. Why?**
OIDC login was denied. GitHub now issues *immutable* subject claims that include numeric
IDs: `repo:bikash9cmd@202381251/launchpad-cicd-aws@1491629599:...`. My trust policy
matched only the old `repo:owner/name` format. I switched it to the ID format, which is
stronger: if a repo is deleted and someone recreates one with the same name, its ID differs,
so it still can't assume the deploy role.

**What did you learn building it?**
Separating ownership (Terraform vs. pipeline) is what makes infrastructure as code and
fast releases work together. Also, measure the canary by *version*, not by function, or
the healthy 90% hides the broken 10%.

## Which certifications this shows

- **Cloud Practitioner / Solutions Architect:** serverless architecture, IAM least privilege, S3 security, cost control.
- **DevOps practice** (from Adex): Terraform, CI/CD, environments, monitoring, rollback.
