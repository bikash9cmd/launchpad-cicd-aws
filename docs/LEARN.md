# Learn Launchpad step by step

Work through the milestones in order. Each one says **what** to build, **why**,
the **commands** to run, and a **check yourself** question. If you can answer
the questions without looking, you can explain this project in an interview.

---

## Milestone 1: The app and its tests (10 min)

**What:** `app/launchpad/main.py` is a FastAPI app with four routes. The last line,
`handler = Mangum(app)`, is the Lambda entry point.

**Why Mangum:** API Gateway sends Lambda a JSON *event*, not an HTTP request.
Mangum converts that event into the ASGI request FastAPI understands, and converts
the response back. So the same app runs locally with uvicorn and on Lambda.

```bash
make install && make test
.venv/bin/uvicorn launchpad.main:app --app-dir app --reload   # open http://127.0.0.1:8000/docs
```

**Check yourself:** Why does `test_lambda_handler_with_api_gateway_event` exist when
the other tests already cover the routes? *(It tests the Lambda path: event → Mangum → app.)*

---

## Milestone 2: Packaging for Lambda (10 min)

**What:** `scripts/build.sh` installs dependencies into a folder and zips it.

**Why `--platform manylinux2014_aarch64`:** Lambda runs Linux on arm64 (Graviton).
`pydantic-core` is compiled code, so a wheel built for macOS would crash on Lambda.
Asking pip for Linux arm64 wheels avoids that. Graviton is about 20% cheaper than x86.

**Why bake `BUILD_VERSION` into the zip:** `/version` shows which git commit is live,
which makes a canary visible. Storing it inside the package (not as a Lambda env var)
means Terraform never sees a change it didn't make.

```bash
make build && unzip -l dist/package.zip | head
```

**Check yourself:** What breaks if you remove `--platform`? *(Import error for pydantic_core on Lambda.)*

---

## Milestone 3: Bootstrap the account (15 min)

**What:** `bootstrap/main.tf` runs once per AWS account and creates:

| Resource | Why |
|---|---|
| S3 state bucket (versioned, encrypted, private) | Terraform state must live somewhere shared and safe, not on one laptop. Versioning lets you recover a broken state. |
| GitHub OIDC provider | Lets AWS trust tokens that GitHub Actions issues. |
| `github-actions-deploy` role | What the pipeline becomes in AWS. The trust policy only accepts tokens from three named repos. |
| Budget ($10, email at 50% actual / 100% forecast) | Guard rail against a surprise bill. |

**Why OIDC instead of access keys:** keys in GitHub secrets never expire and can leak.
With OIDC, each workflow run gets credentials that last one hour and only work for
this repo. Nothing long-lived is stored anywhere.

**Why the state for bootstrap is local:** the state bucket doesn't exist until bootstrap
creates it. This is the classic chicken-and-egg problem; keep `bootstrap/terraform.tfstate` safe.

```bash
make bootstrap BUDGET_EMAIL=you@example.com
```

**Check yourself:** Someone forks your repo and runs your workflow. Can they deploy into
your AWS account? *(No. The `sub` claim in their token says `repo:their-name/...`, which the trust policy rejects.)*

---

## Milestone 4: The reusable Terraform module (25 min)

Read `modules/lambda-api/main.tf` top to bottom. Key ideas:

1. **IAM role with only log permissions.** Extra permissions are passed in by the caller
   (`extra_policy_json`). Sahayak passes "invoke these two Bedrock models", nothing more.
2. **Versions and an alias.** Every deploy publishes an *immutable* version (1, 2, 3...).
   API Gateway calls the alias `live`, never a version directly. Releasing or rolling back
   is just moving the alias, which takes about a second.
3. **`ignore_changes`.** Terraform owns infrastructure; the pipeline owns code. Without
   `ignore_changes` on the code and alias version, every `terraform apply` would undo the last deploy.
4. **HTTP API with throttling** (10 req/s, burst 20) and JSON access logs.
5. **Alarms:** any API 5xx in a minute (`errors`), any Lambda crash/timeout (`lambda-errors`), or p95 latency over 3 s notifies SNS. Why 5xx and not Lambda `Errors`? FastAPI turns exceptions into normal 500 responses, so Lambda reports success. I found this by deploying a broken build on purpose.
6. **Dashboard** with invocations, errors, latency, 4xx/5xx and alarm status.

```bash
make plan ENV=dev     # read the plan: about 16 resources
make apply ENV=dev
curl "$(make -s url)/hello?name=Ycotek"
```

**Check yourself:** Why does the API Gateway integration point at `aws_lambda_alias.live.invoke_arn`
instead of the function? *(So traffic follows the alias, which is what the canary moves.)*

---

## Milestone 5: Canary release with rollback (20 min)

Read `scripts/deploy.sh`. The steps:

1. Remember the current live version (`OLD_VERSION`).
2. Upload code, `publish-version` → `NEW_VERSION`.
3. Alias `live` = OLD with `AdditionalVersionWeights = {NEW: 0.1}`: **10% canary**.
4. Hit `/health` once per second for 60 s.
5. Read `Errors` for **only the new version** using the `ExecutedVersion` dimension, plus the alarm state.
6. All good → alias = NEW (100%). Anything bad → alias = OLD, weights removed, exit 1 (pipeline fails, prod never runs).

```bash
make deploy ENV=dev
```

Try the rollback: make `/health` raise an exception, `make deploy`, and watch the `ROLLBACK` line.

**Check yourself:** Why check the new version's errors instead of the whole function?
*(90% of traffic still goes to the old version; mixing them would hide the canary's errors.)*

---

## Milestone 6: The pipeline (20 min)

- `ci.yml` runs on PRs: lint, tests, build, `terraform fmt` and `validate`. Nothing touches AWS.
- `deploy.yml` runs on main: **build once**, then call `release.yml` for dev, then for prod.
- `release.yml` is the same for both environments: OIDC login → `terraform apply` → `deploy.sh` → smoke test.
- The GitHub environment `prod` has a required reviewer, so prod waits for a click.
- `concurrency: deploy` stops two deploys from racing each other.

**Check yourself:** Why build the zip once and pass it as an artifact instead of building in each job?
*(What you tested in dev is byte-for-byte what goes to prod.)*

---

## Milestone 7: Observe and break things (10 min)

```bash
for i in $(seq 1 5); do curl -s "$(make -s url)/chaos"; done   # dev only
```

Within about a minute the `launchpad-dev-errors` alarm goes to ALARM, SNS emails you,
and On-Call Buddy (project 3) posts an AI incident summary.

**Check yourself:** Why is `/chaos` disabled in prod? *(Environment variable `CHAOS_ENABLED` is only true in dev.)*
