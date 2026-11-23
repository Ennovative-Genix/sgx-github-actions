# Deploy slots (DynamoDB lease)

**Policy A:** one owner of QA for **fix/hotfix** use until humans release or TTL. Deploy does **not** auto-release. **`release/*` QA deploys never claim.**

| When → QA | Claim? |
| --- | --- |
| `release/*` (push or manual) | **No** — always deploys |
| `hotfix/*` (push or manual) | **Yes** |
| `fix/*` manual → qa | **Yes** |

| Piece | Purpose |
| --- | --- |
| `claim/` | FREE → BUSY (+ Teams who claimed) |
| `release/` | BUSY → FREE (+ Teams who released; next can deploy) |
| `notify-teams.sh` | MessageCard via `TEAMS_WEBHOOK_BRANCHING` |
| `.github/workflows/deploy-slot-*.yml` | Reusable wrappers |

Actions used: **`aws-actions/configure-aws-credentials@v4`** only (plus AWS CLI). No Marketplace plugins.

## Dry run

1. `release/*` → QA: deploy runs, **no** slot  
2. `hotfix/*` or manual `fix/*` → QA: claim → `BUSY` + Teams (who / branch / time)  
3. Other fix/hotfix while busy → claim fails + Teams blocked notice  
4. **Release QA slot** → `FREE` + Teams (who released; next can deploy)  

## Optional GitHub repo variables (app repo)

| Variable | Default | Meaning |
| --- | --- | --- |
| `DEPLOY_SLOT_TABLE` | `nova-deploy-slots` | DynamoDB table name |
| `DEPLOY_SLOT_REGION` | `ap-south-1` | Table region |
| `DEPLOY_SLOT_TTL_HOURS` | `8` | Lease length in hours |

## AWS Console setup (manual)

### 1) Create the table
1. AWS Console → **DynamoDB** → pick region **`ap-south-1`** (Nova QA region).  
2. **Create table**  
   - Table name: `nova-deploy-slots`  
   - Partition key: `pk` (String)  
   - No sort key  
   - Capacity: **On-demand**  
3. Create.

### 2) Optional TTL
1. Table → **Additional settings** → **Time to live (TTL)** → Manage TTL  
2. Enable TTL attribute name: **`expires_at`**  
3. Save  
   (App also treats expired `expires_at` as reclaimable even before TTL deletes the item.)

### 3) Seed FREE item
1. Table → **Explore items** → **Create item**  
2. JSON view (or form):

```json
{
  "pk": { "S": "env#qa" },
  "status": { "S": "FREE" }
}
```

3. Create item.

### 4) IAM on the GitHub Actions deploy role
1. **IAM** → Roles → open the role already used by Actions (`IAM_ROLE_ARN` in the repo).  
2. Add an inline or managed policy (adjust account id / table ARN):

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "NovaDeploySlots",
      "Effect": "Allow",
      "Action": [
        "dynamodb:GetItem",
        "dynamodb:UpdateItem",
        "dynamodb:PutItem",
        "dynamodb:DescribeTable"
      ],
      "Resource": "arn:aws:dynamodb:ap-south-1:ACCOUNT_ID:table/nova-deploy-slots"
    }
  ]
}
```

3. Save. No new GitHub secret — reuse existing `IAM_ROLE_ARN` + OIDC.

### 5) Optional GitHub variables
Repo **Settings → Secrets and variables → Actions → Variables**:
- `DEPLOY_SLOT_TABLE` = `nova-deploy-slots` (optional if using default)  
- `DEPLOY_SLOT_REGION` = `ap-south-1`  
- `DEPLOY_SLOT_TTL_HOURS` = `8`

## Push order for CI
1. Push `sgx-github-actions` branch `chore/branching-strategy` (composites + reusable workflows).  
2. Then push app workflows that call `@chore/branching-strategy`.
