# BMO IaC — AWS Cloud Security Provisioner

<img width="1316" height="846" alt="image" src="https://github.com/user-attachments/assets/cdbbb18f-52cd-4c7e-880d-3e9640b8fdcb" />


A modular, idempotent **Infrastructure as Code (IaC)** Bash framework built on **AWS CLI** to provision, audit, and tear down a segmented, security-hardened AWS cloud architecture.

- **By:** Nour Sabri BinBreak
- **Platform:** Amazon Web Services (AWS)
- **Environment:** Linux / Kali Linux (`bash` 4+, `aws-cli` v2)

---

## Architecture & Security Controls

Each deployment generates a unique tracking ID (`BMO-XXXX`) and provisions seven interconnected resources in dependency order:

| Step | AWS Resource | Configuration & CIDR / Specs | Security & Resilience Control |
| :--- | :--- | :--- | :--- |
| **1** | **VPC** | `10.0.0.0/16` (DNS hostnames enabled) | Network isolation from default VPCs |
| **2** | **Subnets** | Public (`10.0.1.0/24`) & Private (`10.0.2.0/24`) | Multi-AZ placement (`AZ1` / `AZ2`); Private subnet has no auto-assigned public IP |
| **3** | **Internet Gateway** | Attached to custom VPC | Controlled external ingress/egress gateway |
| **4** | **Route Table** | `0.0.0.0/0` -> IGW | Associated exclusively with the Public Subnet; Private Subnet remains isolated |
| **5** | **Security Group** | Stateful firewall attached to VPC | Restricted port exposure: TCP `22` (SSH) & TCP `80` (HTTP) |
| **6** | **EC2 Instance** | `t3.micro` (Amazon Linux 2023) | Dynamically queries AWS SSM Parameter Store for the latest patched AMI |
| **7** | **S3 Bucket** | `bmo-iaas-<id>-<timestamp>` | All 4 Public Access Block flags enabled + AES-256 server-side encryption |

---

## Key Engineering Features

- **Fault-Tolerant Checkpoints (Resumable Deployment):** Saves resource IDs incrementally to `~/.bmo_iaas_checkpoint.env`. If connectivity drops mid-deployment, re-running the script resumes from the last completed step without duplicating existing resources.
- **No Hardcoded Identifiers:** Dynamically resolves Availability Zones, latest Amazon Linux 2023 AMIs via SSM, and the active AWS region (`AWS_REGION` -> `AWS_DEFAULT_REGION` -> `aws configure` -> fallback `us-east-1`).
- **Live Security & Compliance Auditing:** Queries live AWS APIs using JMESPath (`--query`) to generate formatted audit tables verifying route tables, ingress rules, instance states, S3 public access blocks, and encryption settings.
- **Reverse-Dependency Teardown:** Deletes resources in reverse creation order (`S3` -> `EC2` -> `SG` -> `Subnets` -> `Route Table` -> `IGW` -> `VPC`), waiting (`aws ec2 wait instance-terminated`) for ENI release to avoid `DependencyViolation` errors.

---

## Prerequisites & Setup

1. **Install AWS CLI:**
   ```bash
   sudo apt update && sudo apt install -y awscli
   ```

2. **Authenticate AWS Session:**
   ```bash

   aws configure
   # Verify active credentials
   aws sts get-caller-identity
   ```

3. **Grant Execution Permission:**
   ```bash
   chmod +x bmo-iaac.sh
   ```

---

## Usage

### 1. Interactive Menu Mode
Launch the terminal UI to manage deployments interactively:
```bash
./cloud-deployment.sh
```
- `01` — **Deploy Infrastructure:** Provision a new stack or resume an interrupted deployment.
- `02` — **List Deployments:** View active Deployment IDs and core resource mappings.
- `03` — **Audit by ID:** Run a live security and configuration audit report for a specific `BMO-XXXX` ID.
- `04` — **Destroy by ID:** Execute clean reverse-order deletion of all resources under a `BMO-XXXX` ID.
- `00` — **Exit**

### 2. Direct CLI Mode (Automation)
Run operations directly via flags without interactive prompts:
```bash
./cloud-deployment.sh --deploy              # Provision stack
./cloud-deployment.sh --list                # List tracked deployments
./cloud-deployment.sh --audit BMO-4812      # Generate live audit report
./cloud-deployment.sh --destroy BMO-4812    # Tear down full stack
```

---

## State & Tracking Files

- `~/.bmo_iaac_state.db` — Persistent pipe-delimited registry storing completed deployments (`ID|VPC|PUB_SUBNET|PRIV_SUBNET|IGW|RTB|SG|EC2|BUCKET`).
- `~/.bmo_iaac_checkpoint.env` — Temporary recovery state file automatically removed once deployment completes.
