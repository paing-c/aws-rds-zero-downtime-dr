# AWS Zero-Downtime PostgreSQL Migration & Disaster Recovery Lab

This lab migrates an ERP/POS workload from self-hosted PostgreSQL 15 on Amazon EC2 to a private Amazon RDS for PostgreSQL Multi-AZ deployment with a separate read replica. PostgreSQL logical replication keeps the source writable during the initial copy and forwards new orders and status changes to RDS. Bash scripts automate migration validation, a forced failover drill, and backup checks. Credentials are generated at deployment and retrieved at runtime.

| Drill | Recorded result |
| --- | --- |
| Live migration | Started with 60 orders, inserted 5 more, and updated 6 statuses. The source, RDS primary, and read replica matched at 6 customers, 5 products, and 65 orders. |
| Availability Zone failover | The primary switched from `us-east-1a` to `us-east-1b`. Both RDS instances matched the pre-failover ERP rows after reconnecting. |
| Backup verification | `pg_restore --list` read the logical dump archive, and three automated RDS snapshots were available during the recorded run. |
| Teardown | Terraform reported 28 resources destroyed in the recorded run. |

For an ERP or point-of-sale team, copying data while the source accepts transactions avoids taking order entry offline for the bulk migration. The lab establishes a verified destination for cutover. Application endpoint switching, client retry behavior, and cutover timing are outside the automated drill. The failover drill tests recovery from an AZ switchover in one AWS Region.

## Architecture

```mermaid
flowchart LR
    Operator["Operator"]
    Secrets["AWS Secrets Manager<br/>RDS credentials"]
    KMS["AWS KMS<br/>RDS storage key"]

    subgraph VPC["AWS VPC 10.70.0.0/16 · us-east-1"]
        IGW["Internet Gateway"]
        subgraph Public["Public subnet · 10.70.1.0/24 · AZ 1"]
            Source["EC2 source and bastion · t3.micro<br/>Amazon Linux 2023 · IMDSv2<br/>Docker source-pg · PostgreSQL 15<br/>wal_level=logical · erp_pub"]
        end
        subgraph Private["Private RDS subnet group"]
            subgraph AZ1["AZ 1 · 10.70.11.0/24"]
                Primary["RDS PostgreSQL 15 primary<br/>db.t3.micro · erp_sub"]
            end
            subgraph AZ2["AZ 2 · 10.70.12.0/24"]
                Standby["Multi-AZ synchronous standby"]
            end
            Replica["Separate RDS read replica<br/>db.t3.micro · private subnet placement"]
        end
    end

    Operator -->|"SSH 22 from /32"| IGW
    IGW --> Source
    Source -->|"AWS API over HTTPS"| Secrets
    Source -->|"Private TCP 5432 · schema and checks"| Primary
    Source -->|"Private TCP 5432 · verification"| Replica
    Primary -->|"Subscriber connects to publisher · TCP 5432"| Source
    Primary -->|"Synchronous replication"| Standby
    Primary -->|"Asynchronous replication"| Replica
    KMS -.->|"Storage encryption"| Primary
    KMS -.-> Standby
    KMS -.-> Replica
```

The diagram shows the primary and standby before failover. RDS manages standby placement and changes the primary endpoint's DNS target when it fails over. The separate read replica serves reads and can lag behind the primary. [AWS Multi-AZ deployments](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.MultiAZSingleStandby.html) · [AWS read replicas](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/USER_ReadRepl.html)

## Security, reliability, and cost

- **Private database access.** RDS has public access disabled. Its security group accepts PostgreSQL only from the source EC2 security group. The reverse connection is scoped to TCP 5432 between the two security groups so the RDS subscriber can connect to the source publisher.
- **Restricted administration.** EC2 SSH is limited to a single public IPv4 `/32`, authentication uses a supplied SSH public key, and instance metadata requires IMDSv2. The migration script uses IMDSv2 to discover the source's private IPv4 address.
- **Scoped instance role.** The role can read only the lab's Secrets Manager secret, describe the lab's RDS instances, reboot only the primary, and describe snapshots within the configured account and Region.
- **Runtime credentials.** EC2 bootstrap generates the source password in a root-readable file. Terraform generates the default RDS password and stores it in Secrets Manager, where the scripts access it via the EC2 role. Terraform state contains the generated RDS credential in the default configuration. The PostgreSQL subscription stores the source connection credential, which the backup script excludes from the dump. Keep state files and dumps private.
- **Replication and recovery.** The source publishes changes through `erp_pub`, and RDS subscribes through `erp_sub`. Every ERP table has a primary key. The failover script checks the AZ change and compares row counts and fingerprints after reconnection. Automated backups have a one-day retention period. Backup validation checks archive readability and snapshot availability. A restore drill is a separate operation.
- **Cost controls.** The lab uses one small EC2 instance, small RDS instances, and no NAT gateway. The public subnet uses an Internet Gateway for EC2 bootstrap and AWS API access. RDS Multi-AZ, the read replica, EC2, the public IPv4 address, storage, KMS, and Secrets Manager can incur charges until cleanup.

## Deployment

### 1. Prepare your workstation

Use Bash with Git, Terraform 1.6 or newer, AWS CLI, and OpenSSH. Configure AWS credentials for an account that can provision the lab resources in `us-east-1`. Have an SSH key pair ready and use the public IPv4 address from which you will connect. The examples use `~/.ssh/id_ed25519`, so change the paths if you use a different key.

```bash
git clone https://github.com/paing-c/aws-rds-zero-downtime-dr.git
cd aws-rds-zero-downtime-dr

aws sts get-caller-identity
read -r -p 'Your public IPv4 address: ' PUBLIC_IPV4
export TF_VAR_my_ip_cidr="$PUBLIC_IPV4/32"
export TF_VAR_ssh_public_key="$(cat "$HOME/.ssh/id_ed25519.pub")"

terraform -chdir=infra fmt -check -recursive
terraform -chdir=infra init
terraform -chdir=infra validate
terraform -chdir=infra plan
terraform -chdir=infra apply
```

The full walkthrough uses `enable_read_replica = true` and `db_name = "erp_prod"`, both defaults. AWS blocks creating a PostgreSQL read replica while RDS manages the primary password. The default configuration uses a Terraform-generated credential in Secrets Manager to support the replica. Set `enable_read_replica = false` for the primary-only configuration with an RDS-managed password. The migration and failover comparison scripts require the read replica. [AWS Secrets Manager integration limitations](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/rds-secrets-manager.html)

### 2. Copy the lab files and load the outputs on EC2

Run this from the repository root on your workstation. The environment file contains the RDS endpoints, primary identifier, and secret ARN.

```bash
terraform -chdir=infra output
SOURCE_IP=$(terraform -chdir=infra output -raw source_ec2_public_ip)
SSH_KEY="$HOME/.ssh/id_ed25519"

scp -i "$SSH_KEY" -r scripts sql "ec2-user@$SOURCE_IP:~/"

{
  printf 'export SECRET_ARN=%q\n' "$(terraform -chdir=infra output -raw rds_secret_arn)"
  printf 'export RDS_PRIMARY_ENDPOINT=%q\n' "$(terraform -chdir=infra output -raw rds_primary_endpoint)"
  printf 'export RDS_REPLICA_ENDPOINT=%q\n' "$(terraform -chdir=infra output -raw rds_replica_endpoint)"
  printf 'export RDS_PRIMARY_ID=%q\n' "$(terraform -chdir=infra output -raw rds_primary_identifier)"
} | ssh -i "$SSH_KEY" "ec2-user@$SOURCE_IP" 'umask 077; cat > ~/lab-rds.env'

ssh -i "$SSH_KEY" "ec2-user@$SOURCE_IP"
```

On EC2, wait for bootstrap to finish and check the CLI tools and container.

```bash
source ~/lab-rds.env
sudo cloud-init status --wait
command -v aws jq curl psql pg_dump pg_restore
sudo docker exec source-pg pg_isready -U postgres
```

Run the remaining drills in this EC2 shell. In a new SSH session, load `~/lab-rds.env` again. The scripts derive the AWS Region from `SECRET_ARN` and use the instance role to fetch the password.

## Live Zero-Downtime Migration

```bash
cd ~
bash scripts/migrate_logical_rep.sh
```

The script seeds `customers`, `products`, and `sales_orders`, creates `erp_pub`, and restores a schema-only dump to the RDS primary. It creates `erp_sub` against the EC2 private IP, waits for the three tables to finish synchronizing, then inserts five new orders and updates existing order statuses on the source. After five seconds it starts comparing row counts and fingerprints across all three databases and waits for them to converge. A first run on a fresh lab should end with **6 customers, 5 products, and 65 orders** on each database. Rerunning the script applies another batch of live writes.

## DR Failover

Once the migration comparison succeeds, keep the ERP workload idle for a stable before-and-after comparison.

```bash
bash scripts/test_failover_dr.sh
```

The script checks that the primary and replica match, records the primary AZ, and calls `aws rds reboot-db-instance --force-failover`. It waits for the primary to report `available` in a different AZ, reconnects to the same RDS endpoint, and checks both databases against the pre-failover rows. The recorded run moved from **`us-east-1a` → `us-east-1b`** with no observed loss in the test dataset. Connection recovery during a forced failover is distinct from keeping the source writable during migration. [AWS Multi-AZ failover behavior](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/Concepts.MultiAZ.Failover.html)

## Backup Verification

```bash
mkdir -p ~/lab-backups
BACKUP_DIR="$HOME/lab-backups" bash scripts/verify_backup.sh
```

The script creates a nonempty custom-format `.dump` from the primary, validates its archive listing with `pg_restore --list`, and lists automated snapshots for `RDS_PRIMARY_ID`. If the automated snapshot list is empty on a fresh deployment, check again after RDS creates its first snapshot. Copy any dump you need to retain to secure storage before destroying the EC2 instance.

## Cost-Safe Teardown

Return to the local repository root and use the same AWS account, Terraform state, and variables as deployment. The RDS instances have deletion protection disabled and skip final snapshots, so preserve any needed data before confirming destruction.

```bash
terraform -chdir=infra plan -destroy
terraform -chdir=infra destroy
terraform -chdir=infra state list
```

An empty state list confirms Terraform has removed the managed resources from state. Review any backups you retained separately. The KMS key and the default Secrets Manager secret have seven-day deletion windows.

## Repository and CI

| Path | Purpose |
| --- | --- |
| [`infra/`](infra/) | Terraform network, EC2, RDS, KMS, IAM, and outputs |
| [`sql/`](sql/) | ERP schema, seed data, and live transaction workload |
| [`scripts/`](scripts/) | Migration, failover, backup, and shared RDS helpers |
| [`.github/workflows/ci.yml`](.github/workflows/ci.yml) | Terraform formatting and validation plus ShellCheck on pushes and pull requests to `main` |

## Verification Screenshots

### 1. Terraform validation

Terraform initialized the providers and validated the configuration.

![Terraform initialization and successful configuration validation](docs/screenshots/01-terraform-validate.png)

### 2. Deployment and outputs

Terraform completed the apply and printed the EC2 public IP, both RDS endpoints, the primary identifier, and the secret ARN.

![Terraform apply complete with the five lab outputs](docs/screenshots/02-terraform-apply-outputs.png)

### 3. Live migration

The initial copy and live writes converged at 65 sales orders across the source, primary, and read replica.

![Matching customer, product, and order counts across all three databases](docs/screenshots/03-zero-downtime-migration.png)

### 4. Failover and backup verification

The primary changed from `us-east-1a` to `us-east-1b`. The scripts verified the same ERP rows, read the dump archive listing, and found automated snapshots.

![Availability Zone switchover, matching ERP rows, and successful backup checks](docs/screenshots/04-rds-failover-and-backup.png)

### 5. RDS console

The console shows the PostgreSQL primary and separate read replica as available in `us-east-1`.

![Amazon RDS console showing both database instances available](docs/screenshots/05-aws-rds-console.png)

### 6. Secrets Manager

The console shows the lab's RDS credential secret and its retrieval timestamp.

![Secrets Manager listing the lab's RDS credential secret](docs/screenshots/06-secrets-manager.png)

### 7. Automated system snapshots

The RDS console shows three available system snapshots for the primary.

![Three available automated snapshots in the RDS console](docs/screenshots/07-rds-system-snapshots.png)

### 8. Teardown

Terraform completed the recorded cleanup with 28 resources destroyed.

![Terraform destroy completed successfully](docs/screenshots/08-terraform-destroy.png)
