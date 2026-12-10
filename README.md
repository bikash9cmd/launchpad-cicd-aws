# Launchpad: CI/CD platform for serverless APIs on AWS

A small FastAPI service shipped like production software: **Terraform** for all
infrastructure, **GitHub Actions** with **OIDC** (no stored AWS keys), **dev → prod**
promotion with manual approval, **canary releases** with **automatic rollback**,
and **CloudWatch** alarms and a dashboard.

The API is intentionally tiny. The platform around it is the project, and the
other two portfolio projects reuse it:
[Sahayak](https://github.com/bikash9cmd/sahayak-rag-llmops) (AI assistant) deploys
with this module, and [On-Call Buddy](https://github.com/bikash9cmd/oncall-buddy-aws)
watches its alarms.

## Architecture

```mermaid
flowchart LR
  dev[Developer] -->|pull request| ci[CI: lint, tests, terraform validate]
  dev -->|merge to main| cd[Deploy workflow]
  cd -->|OIDC token| sts[AWS STS: github-actions-deploy role]
  cd --> tfdev[terraform apply dev] --> canarydev[canary 10% + checks] --> approve{manual approval}
  approve --> tfprod[terraform apply prod] --> canaryprod[canary 10% + checks]
  subgraph AWS [AWS ap-southeast-2, per environment]
    apigw[API Gateway HTTP API] --> alias[Lambda alias: live]
    alias -->|90%| v1[version N]
    alias -->|10% canary| v2[version N+1]
    alias --> cw[CloudWatch alarms + dashboard] --> sns[SNS email]
  end
  canarydev -.-> alias
```

## What happens on a release

1. **Pull request:** ruff lint, pytest, Lambda build, `terraform fmt` and `validate`.
2. **Merge to main:** the package is built once (version = git SHA) and reused for every environment.
3. **Dev:** `terraform apply` updates infrastructure, then `scripts/deploy.sh`:
   - publishes a new immutable Lambda version,
   - routes **10%** of traffic to it through the `live` alias,
   - sends smoke traffic for 60 s and checks the new version's `Errors` metric and the errors alarm,
   - **promotes** to 100% if healthy, **rolls back** if not.
4. **Prod:** waits for a human approval (GitHub environment), then runs the same steps.

## Repo layout

| Path | What it is |
|---|---|
| `app/launchpad/main.py` | FastAPI app + Mangum Lambda handler |
| `modules/lambda-api/` | Reusable Terraform module: Lambda, alias, HTTP API, IAM, logs, alarms, dashboard |
| `infra/` | Root module, one state file per environment (`envs/dev.tfvars`, `envs/prod.tfvars`) |
| `bootstrap/` | One-time account setup: state bucket, GitHub OIDC provider, deploy role, $10 budget |
| `scripts/build.sh` | Builds an arm64 Lambda zip with Linux wheels |
| `scripts/deploy.sh` | Canary release with automatic rollback |
| `.github/workflows/` | `ci.yml` (PRs), `deploy.yml` + `release.yml` (main → dev → prod) |
| `docs/LEARN.md` | Step-by-step build guide: how and why each piece works |
| `docs/INTERVIEW.md` | 2-minute pitch, design decisions, likely questions |

## Run it

```bash
make install test          # local tests, no AWS needed
make bootstrap BUDGET_EMAIL=you@example.com   # once per AWS account
make apply ENV=dev         # infrastructure + first deploy
make deploy ENV=dev        # canary release of new code
curl "$(make -s url)/version"
make destroy ENV=dev       # tear down
```

GitHub setup (once): repository variables `AWS_ROLE_ARN`, `TF_STATE_BUCKET`, optional
`ALARM_EMAIL`, and a `prod` environment with a required reviewer.

## Demo: watch a rollback

1. Change `/health` in `app/launchpad/main.py` to raise an exception and push to main.
2. In the dev job, `deploy.sh` sends 10% of traffic to the broken version, sees failed
   smoke requests and new-version errors, and prints `ROLLBACK`.
3. `curl $API_URL/version` still shows the previous SHA. Users never saw more than 10% errors for 60 seconds.

## Cost

Serverless and pay-per-request: Lambda, API Gateway and CloudWatch stay inside the
free tier for a demo. A $10 monthly budget alert is created by `bootstrap/`.
API Gateway throttling (10 req/s, burst 20) limits what a traffic spike can cost.
