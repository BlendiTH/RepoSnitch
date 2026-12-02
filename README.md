<p align="center"> <img src="docs/RepoSnitch-Header.png" alt="RepoSnitch — Detect exposed secrets and vulnerable dependencies" width="100%"> </p> 

<p align="center"><small><i>Background photo by <a href="https://unsplash.com/@theshubhamdhage?utm_source=unsplash&utm_medium=referral&utm_content=creditCopyText">Shubham Dhage</a> on <a href="https://unsplash.com/photos/abstract-gradient-of-pink-purple-and-blue-hues-qQU2hOFtygg?utm_source=unsplash&utm_medium=referral&utm_content=creditCopyText">Unsplash</a></i></small></p>

<p align="center"> <b>Paste a public GitHub repository URL. Get back every leaked secret and every vulnerable dependency, ranked by severity.</b> </p> 

<p align="center">
  <img alt="Python 3.9+" src="https://img.shields.io/badge/Python-3.9%2B-3776AB?logo=python&logoColor=white">
  <img alt="Flask 3.0" src="https://img.shields.io/badge/Flask-3.0-3b808b?logo=flask&logoColor=white">
  <img alt="PostgreSQL" src="https://img.shields.io/badge/PostgreSQL-ready-4169E1?logo=postgresql&logoColor=white">
  <img alt="Terraform" src="https://img.shields.io/badge/IaC-Terraform-844FBA?logo=terraform&logoColor=white">
  <img alt="AWS" src="https://img.shields.io/badge/Cloud-AWS-FF9900">
  <img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-green">
</p> 

<p align="center">
  <a href="#demo">Demo</a> · 
  <a href="#features">Features</a> · 
  <a href="#how-it-works">How it works</a> · 
  <a href="#quick-start">Quick start</a> · 
  <a href="#deploying-to-aws-with-terraform">AWS deployment</a> · 
  <a href="#limitations">Limitations</a> 
</p>

---

## What is RepoSnitch?
 
Two of the most common _(and most preventable)_ security mistakes in software projects are **credentials committed to a repository** and **dependencies with known vulnerabilities**. RepoSnitch checks for both in a single scan:
 
1. **Secrets scan** → searches the repository's files for AWS keys, GitHub tokens, private keys and hardcoded passwords.
2. **Dependency scan** → reads the project's `requirements.txt` and `package.json` and checks every package version against the [OSV.dev](https://osv.dev) vulnerability database.
It is a small, readable cousin of tools like Gitleaks, TruffleHog and GitGuardian, built with a **web → app → storage** architecture (defaulting to **SQLite**, **PostgreSQL-ready** via `DATABASE_URL`) and deployed to **AWS entirely with Terraform** as a cloud-architecture course project.

## Project Showcase
 
See how RepoSnitch scans GitHub repositories for exposed secrets and vulnerable dependencies.

<a href="https://youtu.be/FmSG2ZvZZRQ">
  <img src="https://img.youtube.com/vi/FmSG2ZvZZRQ/maxresdefault.jpg"
       alt="RepoSnitch: A Closer Look"
       width="700">
</a>

> *Click the thumbnail to watch the video on YouTube.*

---

## Features

| Feature | What it does |
|---|---|
| **Secrets scanning** | AWS access keys, GitHub tokens, private keys and hardcoded passwords |
| **Dependency scanning** | `requirements.txt` and `package.json` versions checked against [OSV.dev](https://osv.dev) |
| **Severity-ranked results** | A simple web UI lists every finding, most severe first |
| **Infrastructure as code** | The whole stack (VPC, EC2, S3, IAM, alerts) lives in `terraform/` |
| **Automated backups** | Daily EBS snapshots driven by a `systemd` timer |
| **Cost alerts** | AWS Budget → SNS → .NET 10 Lambda → Discord |

## How it works

```mermaid
flowchart LR
    subgraph VPC["VPC 10.0.0.0/16"]
        IGW["Internet Gateway"]
        subgraph Pub["Public subnet 10.0.1.0/24"]
            subgraph EC2["Public EC2"]
                Nginx["Nginx :80"] --> Gunicorn["Gunicorn :8000"] --> Flask["Flask app<br/>RepoSnitch"]
            end
            NAT["NAT Gateway"]
            EBS[("EBS snapshots<br/>7 days")]
        end
        subgraph Priv["Private subnet 10.0.11.0/24"]
            PEC2["Private EC2<br/>no public IP"]
            DB[("PostgreSQL<br/>optional via DATABASE_URL")]
        end
    end

    User([User]) --> IGW
    IGW --> Nginx
    Admin([Admin]) --> SSM["Systems Manager<br/>Session Manager"]
    SSM --> PEC2
    PEC2 --> NAT
    NAT --> IGW
    EC2 -. "daily (systemd)" .-> EBS
    S3[("S3<br/>public + protected SSE-S3")] -. bootstrap .-> PEC2
    Flask -. DATABASE_URL .-> DB

    Budgets["AWS Budgets"] --> SNS["SNS"] --> Lambda["Lambda<br/>.NET 10"]
    Secrets["Secrets Manager"] -.-> Lambda
    Lambda --> Discord["Discord webhook"]

    linkStyle 0,1,2,3 stroke:#3b82f6,stroke-width:2px
    linkStyle 4,5 stroke:#ec4899,stroke-width:2px
    linkStyle 6,7 stroke:#f59e0b,stroke-width:2px
    linkStyle 11,12,13,14 stroke:#10b981,stroke-width:2px
```

> **Blue** is the request path, **pink** is admin access through Session Manager (no SSH, no public IP), **orange** is outbound traffic from the private tier via the NAT gateway, and **green** is the cost-alert chain.

Findings are stored in a local SQLite file by default; set `DATABASE_URL` to a PostgreSQL connection string to use PostgreSQL instead.

## Project structure

```text
RepoSnitch/
├── app/
│   ├── app.py                      # Flask routes
│   ├── scanner.py                  # clone, secret rules, OSV.dev lookups
│   ├── requirements.txt
│   ├── static/                     # JS and favicon
│   └── templates/
│       ├── index.html
│       └── results.html
├── terraform/
│   ├── main.tf                     # all infrastructure
│   ├── variables.tf
│   ├── scripts/
│   │   ├── ec2-bootstrap.sh        # user-data for the private EC2
│   │   ├── ebs-backup.sh           # snapshot + 7-day cleanup
│   │   ├── rs-ebs-backup.service   # systemd unit
│   │   ├── rs-ebs-backup.timer     # daily schedule
│   │   ├── deploy-ebs-backup.ps1   # installs the backup via SSM
│   │   └── s3-buckets-*.ps1        # create, destroy and probe the buckets
│   └── lambda/
│       └── discord-notifier/       # .NET 10 Lambda (Budget alert → Discord)
│           ├── DiscordNotifier.csproj
│           └── Function.cs
├── docs/
├── LICENSE
└── README.md
```

## Quick start

Requires **Python 3.9+** and `git` (the scanner runs `git clone --depth 1`).

```bash
git clone https://github.com/BlendiTH/RepoSnitch.git
cd RepoSnitch/app
python -m venv .venv
source .venv/bin/activate        # Windows PowerShell: .venv\Scripts\Activate.ps1
pip install -r requirements.txt
python app.py
```

Open <http://127.0.0.1:5000>, paste a public GitHub repository URL and hit scan.

Without `DATABASE_URL` set, RepoSnitch uses a local SQLite file. To use PostgreSQL:

```bash
export DATABASE_URL="postgresql://user:password@localhost:5432/reposnitch"
```

## Deploying to AWS with Terraform

### Prerequisites

- [Terraform](https://developer.hashicorp.com/terraform/install) `>= 1.5`
- [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html), configured with valid credentials
- [.NET 10 SDK](https://dotnet.microsoft.com/download) (to publish the Lambda)
- PowerShell (a few resources are created through `local-exec` scripts)
- An SSH public key (its path goes in `ssh_public_key_path`)

### Deploy

Terraform zips the published Lambda, so publish it before planning:

```bash
cd terraform
dotnet publish lambda/discord-notifier -c Release -o lambda/discord-notifier/publish
```

Set `ssh_public_key_path` (and any other variable you want to change) in `terraform.tfvars`, then:

```bash
terraform init
terraform plan
terraform apply
```

### Set the Discord webhook secret

The webhook URL is **never** stored in Terraform or Git. Terraform creates an empty secret; set its value after the first apply:

```bash
aws secretsmanager put-secret-value \
  --secret-id reposnitch/discord-webhook \
  --secret-string "https://discord.com/api/webhooks/<id>/<token>"
```

The secret name comes from the `discord_secret_name` variable. In PowerShell, use a backtick instead of `\` for line breaks.

### Security highlights

- **IMDSv2 enforced** on both EC2 instances.
- **S3 hardening:** both buckets use AES256 (SSE-S3) and BucketOwnerEnforced. The protected bucket blocks all public access; the public bucket allows only anonymous `s3:GetObject`.
- **7-day retention** on daily EBS snapshots.
- **Private tier has no public IP.** Admin access goes through Systems Manager Session Manager.
- **No secrets in code:** the Discord webhook lives in AWS Secrets Manager.

## Limitations

- **SQLite by default.** Without `DATABASE_URL`, findings live in a SQLite file on the instance. That is fine for a single-instance demo but not for several instances sharing one dataset.
- **Public GitHub repos only.** Private repositories are not supported.
- **Current files only.** Git history is not scanned, so a secret removed in an earlier commit won't be found.
- **Limited dependency coverage.** Only `requirements.txt` and `package.json` are checked.
- **Regex-based secret detection.** Expect some false positives and misses compared to mature tools.

## License

MIT. See [LICENSE](LICENSE).
