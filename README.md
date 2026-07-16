# Stocks Serverless Pipeline

A serverless pipeline that tracks a watchlist of tech stocks (`AAPL`, `MSFT`,
`GOOGL`, `AMZN`, `TSLA`, `NVDA`), records the largest mover (by absolute %
change) each trading day, and displays the history on a public dashboard.

Built entirely on AWS Free Tier resources, provisioned with Terraform.

**Live dashboard:** http://stock-movers-site-099623381517.s3-website.us-east-2.amazonaws.com

## Architecture

```
EventBridge (cron, daily @ 6:00 UTC)
        │
        ▼
Lambda: ingest.py ──► Massive market data API (grouped daily bars)
        │
        ▼
DynamoDB (one row per trading day: date, ticker, % change, closing price)
        ▲
        │  dynamodb:Scan
Lambda: read.py ◄── API Gateway (HTTP API)  GET /movers
        ▲
        │  fetch()
S3 static website (frontend/index.html — vanilla JS + Chart.js)
```

The ingest path (EventBridge → ingest Lambda → DynamoDB) and the read path
(API Gateway → read Lambda → DynamoDB) are fully separated: different Lambda
functions, different IAM roles, different permissions. Ingest can only
`PutItem`; read can only `Scan`.

## Design Decisions

A few choices here follow enterprise infrastructure patterns rather than the
minimum needed for a demo:

- **Secrets in AWS Secrets Manager, not a Lambda env var**: an env var is
  visible in plaintext in the Lambda console and in Terraform state. Secrets
  Manager keeps the value out of both — Terraform only manages the secret's
  existence, the value is set out-of-band — and every read is logged to
  CloudTrail, giving an audit trail of who/what accessed it and when.
- **CloudWatch logs + alarms, not silent failures**: `cloudwatch.tf` sets
  30-day log retention on both Lambdas and an alarm on the ingest Lambda's
  `Errors` metric. The alarm currently has no SNS subscriber, but the monitoring path is in place.
- **Remote state in S3, not a local `.tfstate` file**: local state is a
  single point of failure (one machine's disk) and can't be shared across a
  team or CI — GitHub Actions would have nothing to diff against otherwise.
  `backend.tf` stores state in S3 with locking, making it durable and safe
  for concurrent access, the same reason every production Terraform setup
  uses a remote backend.

## Repo layout

```
terraform/          IaC — one file per concern (see table below for detail)
lambdas/
  ingest.py          daily cron job: fetch, compute top mover, store
  read.py            API handler: GET /movers
frontend/
  index.html         single-file SPA (table + Chart.js charts)
scripts/
  backfill.py        manually seed the last N trading days
  test_ingest.py      unit tests for ingest.py
  test_read.py        unit tests for read.py
  try_real.py         one-off script for hitting the live API
.github/workflows/
  deploy.yml          CI: run tests → terraform apply, on push to main
```

| Terraform file | Resources |
|---|---|
| `providers.tf` | Provider config, `default_tags` |
| `backend.tf` | S3 remote state (native S3 locking, no DynamoDB lock table) |
| `variables.tf` | `aws_region`, `project_name`, `watchlist`, `ingest_schedule` |
| `outputs.tf` | `table_name`, `ingest_function_name`, `api_url` |
| `eventbridge.tf` | Daily cron rule + permission to invoke the ingest Lambda |
| `ingest_lambda.tf` | Ingest Lambda, its IAM role/policy, packaging |
| `dynamodb.tf` | The `movers` table (partition key: `date`) |
| `read_lambda.tf` | Read Lambda, its IAM role/policy, packaging |
| `api_gateway.tf` | HTTP API, `GET /movers` route, Lambda integration |
| `s3_site.tf` | Public static website bucket + uploaded `index.html` |
| `secrets.tf` | Secrets Manager entry for the stock API key (value set out-of-band) |
| `cloudwatch.tf` | Log groups (30-day retention) + an alarm on ingest errors |
| `github_oidc.tf` | GitHub Actions OIDC trust + scoped deploy role |

## How it works

**Ingest** (`lambdas/ingest.py`, triggered daily by EventBridge): fetches one
day's grouped bars for the whole US market in a single API call (stays under
the free tier's 5 req/min limit), filters to the watchlist, computes
`((close - open) / open) * 100` per ticker, and writes only the largest
absolute mover to DynamoDB — one row per date, keyed by date, so re-running
a day overwrites cleanly. It always requests the prior trading day: the
free-tier API key returns `NOT_AUTHORIZED` for same-day data, so the
dashboard's newest row is always one day behind. If the market was closed
that day, it exits without writing anything. Transient API failures (HTTP
429/5xx, network errors) retry up to 4 times with exponential backoff before
the invocation fails.

**Read** (`lambdas/read.py`, behind `GET /movers`): scans the table, sorts by
date descending, and returns the most recent 7 entries by default (override
with `?limit=`, capped at 30). Responses include `Cache-Control` and `ETag`
headers since the data only changes once a day.

**Frontend** (`frontend/index.html`): fetches from the API and renders the
mover history as a table with green/red gain-loss coloring, plus Chart.js
line/bar charts and a 7/14/30-day range toggle. Hosted as an S3 static
website, uploaded by Terraform (`aws_s3_object.index`).

## Prerequisites

- AWS account (Free Tier is sufficient)
- [Terraform](https://developer.hashicorp.com/terraform/downloads) >= 1.5
- AWS CLI, configured with credentials that can create IAM roles, Lambda
  functions, DynamoDB tables, API Gateway APIs, S3 buckets, and Secrets
  Manager secrets
- Python 3.12 (for running tests/backfill locally)
- A free [Massive](https://massive.com) API key

## Deploying

### 1. First-time bootstrap (manual, one-time)

The Terraform state bucket (`terraform/backend.tf`) and the GitHub OIDC
trust (`terraform/github_oidc.tf`) both need to exist before `terraform
init` can run against them normally. If you're standing this up from
scratch in a fresh AWS account:

```bash
# Create the state bucket referenced in terraform/backend.tf
aws s3api create-bucket --bucket tfstate-stock-movers-<your-account-id> \
  --region us-east-2 --create-bucket-configuration LocationConstraint=us-east-2
```

Update `terraform/backend.tf` and any account-ID-specific ARNs in
`terraform/github_oidc.tf` to match your own AWS account ID.

### 2. Configure variables

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars   # optional — defaults work as-is
```

`terraform.tfvars` is gitignored. The Massive API key is **not** a Terraform
variable — see step 3.

### 3. Set the API key (never committed to source control)

```bash
terraform init
terraform apply -target=aws_secretsmanager_secret.massive_api_key
aws secretsmanager put-secret-value \
  --secret-id stock-movers/massive-api-key \
  --secret-string "<your-massive-api-key>"
```

### 4. Deploy the stack

```bash
terraform apply
```

This provisions the DynamoDB table, both Lambdas, the EventBridge rule, the
API Gateway, and the S3 site bucket (with `frontend/index.html` uploaded).

### 5. Point the frontend at your API

`frontend/index.html` calls a hardcoded `API_BASE` constant. After the first
apply, grab the real URL and wire it in:

```bash
terraform output api_url
```

Update the `API_BASE` constant near the top of `frontend/index.html` with
that value, then `terraform apply` again to re-upload the file (Terraform
detects the change via the file's md5 `etag`).

### 6. (Optional) backfill history

```bash
export TABLE_NAME=$(terraform output -raw table_name)
export MASSIVE_API_KEY=<your-key>
python scripts/backfill.py 7   # seeds the last 7 trading days
```

### CI/CD (GitHub Actions)

`.github/workflows/deploy.yml` runs on every push to `main`: runs the unit
test suite first (`scripts/test_ingest.py`, `scripts/test_read.py`), and only
if those pass, assumes the `stock-movers-github-actions` IAM role via OIDC
(no stored AWS keys) and runs `terraform apply`. To use this in a fork,
update the account ID / repo pinned in `terraform/github_oidc.tf` and in the
`role-to-assume` line of the workflow, then apply once manually (steps 1–4
above) so the OIDC role and trust exist before CI uses it.

**The OIDC handshake:**

1. A push lands on `main`.
2. The `test` job runs; `deploy` only starts if it passes.
3. GitHub Actions requests a short-lived identity token from its own OIDC
   provider (`token.actions.githubusercontent.com`).
4. AWS checks the token's `sub` claim against the trust policy in
   `github_oidc.tf` — repo `stocks-serverless-pipeline` on
   `refs/heads/main`, matched by immutable numeric account/repo IDs, not
   names.
5. If it matches, STS issues temporary credentials scoped to the
   `stock-movers-github-actions` role.
6. `terraform apply` runs using those temporary credentials.
7. The credentials expire with the job; nothing persists afterward.

Net effect: no long-lived AWS credential exists anywhere to steal — only a
token tied to this one repo and branch that expires on its own.

## Running tests locally

```bash
pip install -r requirements-dev.txt
cd scripts
python -m unittest discover -p "test_*.py" -v
```

## API

**`GET /movers`** — returns the most recent top movers.

Query params: `limit` (default 7, max 30).

```json
{
  "count": 2,
  "movers": [
    { "date": "2026-07-14", "ticker": "GOOGL", "percent_change": 2.37, "closing_price": 359.51 },
    { "date": "2026-07-13", "ticker": "TSLA",  "percent_change": -3.12, "closing_price": 244.80 }
  ]
}
```

Returns `200` with an empty `movers` array if the table has no data yet, and
`500` with a generic error body (details are logged server-side, not
exposed) if DynamoDB is unreachable.

## Error handling / robustness

- **Stock API failures/rate limits**: `ingest.py` retries HTTP 429s and 5xxs
  up to 4 times with exponential backoff (2s, 4s, 8s between attempts)
  before giving up. Non-retryable 4xx errors are logged and raised
  immediately.
- **Same-day data isn't available on the free tier**: the API returns
  `NOT_AUTHORIZED` for the current day, so ingest always requests yesterday's
  close — the newest dashboard row is always one day behind by design, not
  a bug in the cron or its date math.
- **No market data that day** (weekend/holiday): ingest exits cleanly with
  `{"stored": false, "reason": "no market data"}` instead of erroring.
- **Idempotent writes**: the table's partition key is the date string, so
  re-running a day's ingest overwrites rather than duplicates.
- **Alarming**: a CloudWatch alarm fires on any `Errors` metric from the
  ingest Lambda (`cloudwatch.tf`):
  ```bash
  aws cloudwatch describe-alarms --alarm-names stock-movers-ingest-errors
  ```
  Alarm-only, no SNS subscription wired up yet — it changes state (`OK` /
  `ALARM` / `INSUFFICIENT_DATA`) but doesn't notify anyone.

## Security

### API keys & secrets

The Massive API key lives in AWS Secrets Manager (`secrets.tf`), never in
source control, Terraform state, or a Lambda environment variable:

- Terraform manages only the secret's existence; the value is set
  out-of-band via `put-secret-value`, so it never appears in state,
  `terraform plan` output, or the Lambda console.
- Every read is logged to CloudTrail for audit.
- This does not protect against a compromised Lambda exfiltrating the
  secret after fetching it — the actual containment is IAM scope (below),
  not secrecy of the value once read.

### Least-privilege IAM

Each Lambda has its own role with only the permissions it needs
(`ingest_lambda.tf`, `read_lambda.tf`):

| | Ingest role | Read role |
|---|---|---|
| DynamoDB | `PutItem` only | `Scan` only |
| Secrets Manager | `GetSecretValue` (its one secret) | none |
| CloudWatch Logs | `CreateLogGroup`, `CreateLogStream`, `PutLogEvents` | same three |

Neither role can touch the other's permissions — a compromised read Lambda
has no path to write data or read the API key.

### CI/CD authentication

GitHub OIDC (short-lived tokens, no stored AWS keys), trust policy pinned to
this repo + `main` branch by immutable numeric IDs. The deploy role is
scoped to this project's resources (`stock-movers-*` ARNs), not
`AdministratorAccess`. See the OIDC flow under
[CI/CD](#cicd-github-actions) above.

## Trade-offs & Known Limitations

- **One winner per day**: Per spec, only the single largest mover is stored;
  other tickers' daily data aren't persisted.
- **No dead-letter queue**: Failed ingests rely on CloudWatch alarms (no SNS
  subscriber yet).
- **Frontend API URL is hardcoded**: Not templated by Terraform; a future
  improvement would inject it at build time.
- **DynamoDB: Scan instead of Query**: No sort key or GSI; works fine at 1
  row/day, but scales to `Query` with a constant partition key + date sort
  key if needed.
- **Ingest runs morning after market close**: The free API doesn't authorize
  same-day data (confirmed against live API), so running at 6 AM vs. 10 PM
  makes no difference to freshness.
- **Terraform over CDK**: Chosen for `plan`/`apply` visibility and
  cloud-agnosticism; trade-off is HCL repetition in Lambda definitions
  (acceptable at 2 functions, worth revisiting at 20+).
- **No rate limiting on public API**: The GET `/movers` endpoint has no
  throttling; a production version would add API Gateway usage plans to
  prevent abuse.
- **Market holidays not handled**: Code skips weekends but assumes US market
  holidays (Thanksgiving, Christmas) return no data; not explicitly tested.
- **Single region (us-east-2)**: No multi-region failover; an outage in
  us-east-2 takes the whole system down.
- **No Lambda versioning/rollback strategy**: Each deploy overwrites the
  function; no easy rollback to a prior version if something breaks.
- **Dashboard is fully public**: No authentication or authorization;
  intentional for this demo, but not suitable for private stock data.

## Tech stack
# Tech Stack for Stocks Serverless Pipeline
## **Cloud & Infrastructure**
- **AWS** (Free Tier)
  - Lambda (compute)
  - DynamoDB (database)
  - EventBridge (scheduling/cron)
  - API Gateway (HTTP API)
  - S3 (state storage + static site hosting)
  - Secrets Manager (API key storage)
  - CloudWatch (logging & monitoring)
  - IAM (access control)
## **Infrastructure as Code**
- **Terraform** (provisioning & configuration)
- **HCL** (Terraform configuration language)
## **Backend/Processing**
- **Python 3.12** (Lambda functions)
- **Requests library** (HTTP calls to stock API)
## **Frontend**
- **HTML/CSS/JavaScript** (vanilla, no frameworks)
- **Chart.js** (data visualization)
- **S3 static website hosting**
## **External Services**
- **Massive API** (free-tier stock market data)
## **CI/CD & Deployment**
- **GitHub Actions** (continuous integration/deployment)
- **GitHub OIDC** (authentication for AWS, no stored keys)
- **Git/GitHub** (version control)
## **Testing**
- **Python unittest** (unit tests for Lambda functions)
## **Development**
- **AWS CLI** (credential management & AWS operations)



