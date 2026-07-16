# Stocks Serverless Pipeline

A fully automated, serverless pipeline that tracks a watchlist of tech stocks
(`AAPL`, `MSFT`, `GOOGL`, `AMZN`, `TSLA`, `NVDA`), records which one moved the
most (by absolute % change) each trading day, and displays the history on a
public dashboard.

Built entirely on AWS Free Tier resources, provisioned with Terraform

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

The ingestion path (EventBridge → ingest Lambda → DynamoDB) and the retrieval
path (API Gateway → read Lambda → DynamoDB) are fully separated — different
Lambda functions, different IAM roles, different permissions. The ingest role
can only `PutItem`; the read role can only `Scan`.

## Repo layout

```
terraform/          IaC — one file per concern (see below)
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
day's grouped bars for the whole US market in a single API call (to stay
under the free tier's 5 req/min limit), filters down to the watchlist,
computes `((close - open) / open) * 100` per ticker, and writes only the
single largest absolute mover to DynamoDB — one row per date, keyed by date
so re-running a day overwrites cleanly. It always requests the *prior*
trading day, never the one that just closed — the free-tier API key returns
`NOT_AUTHORIZED` for same-day data (verified empirically, not a documented
delay), so the dashboard's newest row is always one day behind "today" by
necessity. If the market was closed that day (weekend/holiday), it exits
without writing anything. Transient API failures (HTTP 429/5xx, network
errors) are retried up to 4 times with exponential backoff before the
invocation fails.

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

`.github/workflows/deploy.yml` runs on every push to `main`: it runs the
unit test suite first (`scripts/test_ingest.py`, `scripts/test_read.py`), and
only if those pass does it assume the `stock-movers-github-actions` IAM role
via OIDC (no stored AWS keys) and run `terraform apply`. To use this in your
own fork, update the account ID / repo pinned in `terraform/github_oidc.tf`
and in the `role-to-assume` line of the workflow, then apply once manually
(steps 1–4 above) so the OIDC role and trust exist before CI tries to use it.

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
  up to 4 times with exponential backoff before giving up; non-retryable
  4xx errors are logged and raised immediately.
- **Same-day data isn't available on the free tier**: the API returns
  `NOT_AUTHORIZED` for the current day, so ingest always requests yesterday's
  close instead — this is why the newest row on the dashboard is always one
  day behind, not a bug in the cron or its date math.
- **No market data that day** (weekend/holiday): ingest exits cleanly with
  `{"stored": false, "reason": "no market data"}` instead of erroring.
- **Idempotent writes**: the table's partition key is the date string, so
  re-running a day's ingest overwrites rather than duplicates.
- **Alarming**: a CloudWatch alarm fires on any `Errors` metric from the
  ingest Lambda (`cloudwatch.tf`) — currently alarm-only, with no SNS
  subscription wired up yet.

## Security

- No AWS keys or API secrets in source control or Terraform state — the
  Massive API key lives in Secrets Manager, set out-of-band via
  `put-secret-value`.
- Both Lambda execution roles are scoped to least privilege: the ingest role
  can only `PutItem` to its own table and read its own secret; the read role
  can only `Scan` the same table. Neither can touch the other's permissions.
- CI/CD authenticates via GitHub OIDC (short-lived tokens, no stored AWS
  keys), with the trust policy pinned to this repo + `main` branch by
  immutable numeric IDs. The deploy role itself is scoped to this project's
  resources (`stock-movers-*` ARNs) rather than `AdministratorAccess`.

## Trade-offs / known limitations

- **One winner per day, not all six tickers**: per the spec, only the single
  largest absolute mover is stored each day — the other five tickers'
  numbers for that day aren't persisted.
- **HTTP API has no dedicated `OPTIONS` route**: CORS is handled entirely via
  response headers in the read Lambda rather than an API Gateway CORS
  config, which is sufficient for the frontend's simple unauthenticated GET
  but wouldn't cover a browser preflight for a more complex client.
- **No dead-letter queue** on either Lambda — a persistently failing ingest
  run relies on the CloudWatch alarm (with no subscriber wired up yet) rather
  than an automatic retry queue.
- **Frontend API URL is hardcoded**, not templated by Terraform — see step 5
  of deployment. A follow-up would inject it at build/upload time instead.
- **Terraform over CDK/Serverless Framework**: chosen for `plan`/`apply`
  visibility — every IAM change is diffed before it lands, which matters most
  for `github_oidc.tf` — and for not being locked into one cloud's own deploy
  engine the way CDK/Serverless Framework (both just generate CloudFormation
  underneath) are. Trade-off: HCL has no real functions or loops, so
  `ingest_lambda.tf` and `read_lambda.tf` repeat structure (the assume-role
  trust doc, the log-write permissions block) that a CDK construct could
  deduplicate. Acceptable at 2 Lambdas; worth reconsidering at 20.
- **DynamoDB: single partition key (`date`), no sort key, no GSI, full
  `Scan` on read**: the only access patterns needed are "one row per day"
  and "give me the last N sorted by date," and a GSI would double write
  cost for a query pattern (e.g. "history for one ticker") nobody's asked
  for. At real scale, the fix is a constant partition key with `date` as a
  sort key, turning reads into a native `Query` instead of a full `Scan` —
  not built now because it would solve a scale problem that doesn't exist
  yet at 1 row/day.
- **Ingest runs the morning after, not right after market close**: the
  original design scheduled the cron for right after close (22:00 UTC), but
  in practice the Massive API's free tier rejects the current day's data
  outright (`NOT_AUTHORIZED: "Attempted to request today's data before end
  of day"`, confirmed against the live API) — not a documented delay, an
  authorization wall tracked in US market time. Since `resolve_date()`
  already only ever requests the prior trading day, running the job that
  same evening buys nothing: the data isn't obtainable yet regardless of
  what hour it's requested. Moving the schedule to the following morning
  doesn't change data freshness at all (it's the same "yesterday" either
  way) and made the job's timing easier to reason about and observe. The
  trade-off is purely cosmetic: `eventbridge.tf`'s schedule no longer maps
  to "right after close," so that framing was removed from its comments.
