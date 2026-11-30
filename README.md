# Answer: Omnichat DevOps interview

- `answers.md` : written answers to Q1–Q5. Open the HTML to present on screen.
- `terraform/`: Q1 sample code, written to pass `terraform validate` (run `terraform/scripts/validate-all.sh`)
  - `modules/`: reusable building blocks with no env knowledge
  - `stacks/`: root modules, one state each, shared by every env
  - `envs/<env>/`: config only, where every difference from the table lives
  - `scripts/tf`: `tf <env> <stack>[/<instance>] plan|apply`
  - `policy/terraform.rego`: conftest rules (e.g. no prod RDS delete)

Short version of the picks:
| Q | Pick |
|---|---|
| 1 | Shared stack code + per-env tfvars, state split per env × stack, one account = one boundary |
| 2 | C (tiering / Online Archive), after retention + schema cleanup. A only as a buffer, B when writes are the limit |
| 3 | A (ECS Fargate), with Lambda for event-driven glue |
| 4 | B (3 of 5 + min-traffic guard), and fix the deploy that really causes 5xx |
| 5 | A (no creds, CI plans), with CI hardened as if the PR came from an external fork |
