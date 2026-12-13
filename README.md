# BMO IaaC — Automated AWS Cloud Infrastructure & Security Provisioner

**By:** Nour Sabri BinBreak  
**Course:** Cloud Security  
**Instructor:** Prof. Abdullah Barfa'ah  
**Repository:** [https://github.com/naerler/bmo-iaac](https://github.com/naerler/bmo-iaac)  
**Target Environment:** Ubuntu Linux / Bash + AWS CLI v2  

---

## 1. Overview

**BMO IaaC** (`cloud-deployment.sh`) is an idempotent, state-aware Infrastructure-as-Code (IaC) Bash CLI tool built on top of the **AWS CLI**. It automates the end-to-end provisioning, security auditing, and reverse-dependency teardown of an isolated multi-tier AWS network architecture without relying on hardcoded credentials or static resource identifiers.

### Provisioned Architecture & Security Controls

| # | AWS Resource | Configuration & CIDR / Spec | Applied Security Control |
| :--- | :--- | :--- | :--- |
| **1** | **VPC** | `10.0.0.0/16` (DNS Hostnames enabled) | Isolated virtual network boundary tagged with `Owner` & `DeployID` |
| **2** | **Public Subnet** | `10.0.1.0/24` (AZ 1, Auto-assign Public IP) | Hosts internet-facing compute instances |
| **3** | **Private Subnet** | `10.0.2.0/24` (AZ 2, Multi-AZ redundancy) | Fully isolated; no route to Internet Gateway |
| **4** | **Internet Gateway** | Attached to custom VPC | Controlled external ingress/egress point |
| **5** | **Route Table** | `0.0.0.0/0` $\rightarrow$ `IGW` | Associated **only** with the Public Subnet |
| **6** | **Security Group** | Stateful VPC firewall | Least-privilege ingress: **TCP 22 (SSH)** & **TCP 80 (HTTP)** only |
| **7** | **EC2 Instance** | `t3.micro` (Amazon Linux 2023) | Latest patched AMI resolved dynamically via AWS SSM Parameter Store |
| **8** | **S3 Bucket** | Globally unique (`bmo-iaac-<id>-<epoch>`) | **Block All Public Access** enforced + **SSE-AES256** encryption |

---

## 2. Core Engineering & Security Logic

1. **Zero-Hardcoded Credentials (Pre-Flight Auth Check):**
   Before rendering the UI or executing API calls, the script verifies active IAM session credentials via `aws sts get-caller-identity`. It adapts automatically to the evaluator's configured AWS profile and region (`${AWS_REGION:-us-east-1}`).
2. **Idempotency & Crash Recovery (Checkpointing):**
   During provisioning, every completed step writes its resource ID and configuration state to an ephemeral checkpoint file (`~/.bmo_iaas_checkpoint.env`). If network connectivity drops mid-deployment, re-running the script detects the interrupted session and resumes from the exact last completed step without duplicating existing AWS resources.
3. **Multi-Stack State Management:**
   Completed deployments are assigned a unique identifier (`BMO-XXXX`) and persisted as pipe-delimited records in `~/.bmo_iaas_state.db`. This allows multiple independent stacks to coexist, be audited individually, and be cleanly destroyed without manual ID lookups.
4. **Reverse-Dependency Cleanup (`Destroy`):**
   AWS enforces strict dependency constraints during deletion. The teardown engine empties and deletes the S3 bucket first, terminates the EC2 instance and blocks (`aws ec2 wait instance-terminated`) until its Elastic Network Interface (ENI) detaches, then sequentially removes the Security Group, Subnets, Route Table, Internet Gateway, and VPC.

---

## 3. Prerequisites & Quick Setup (Ubuntu)

The script uses standard GNU utilities pre-installed on Ubuntu (`bash` $\ge$ 4.0, `awk`, `grep`, `sed`) alongside **AWS CLI v2**.

### Clone Repository & Configure AWS CLI on Ubuntu
```bash
# 1. Clone the repository
git clone [https://github.com/naerler/bmo-iaac.git](https://github.com/naerler/bmo-iaac.git)
cd bmo-iaac

# 2. Install AWS CLI v2 (if not already installed)
sudo apt update && sudo apt install -y curl unzip
curl "[https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip](https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip)" -o "awscliv2.zip"
unzip -q awscliv2.zip
sudo ./aws/install
rm -rf aws awscliv2.zip

# 3. Configure IAM credentials
aws configure
```

*(Optional)* Override the default region (`us-east-1`) at runtime:
```bash
export AWS_REGION="us-east-1"
```

---

## 4. Usage Guide

Grant execution permissions once:
```bash
chmod +x cloud-deployment.sh
```

### Mode A: Interactive Menu
Launch the tool without arguments to use the interactive CLI menu:
```bash
./cloud-deployment.sh
```
* **`01` Deploy Infrastructure:** Provisions a new stack (or resumes an interrupted deployment).
* **`02` List Deployments:** Displays a formatted table of all active `BMO-XXXX` stacks from the state database.
* **`03` Audit by ID:** Queries live AWS APIs to inspect network routing, Security Group ingress rules, EC2 state, and S3 encryption/public-access posture.
* **`04` Destroy by ID:** Prompts for confirmation and executes reverse-order deletion of all resources tied to the specified ID.
* **`00` Exit:** Exits the CLI cleanly.

### Mode B: Direct CLI Flags (Non-Interactive)
For automated evaluation or scripting, pass flags directly:
```bash
./cloud-deployment.sh --deploy              # Provision full infrastructure
./cloud-deployment.sh --list                # List active Deployment IDs
./cloud-deployment.sh --audit BMO-4812      # Run security & resource audit report
./cloud-deployment.sh --destroy BMO-4812    # Tear down stack and update state
```

---

## 5. File & State Architecture

| Path | Purpose | Persistence |
| :--- | :--- | :--- |
| `./cloud-deployment.sh` | Main executable IaC provisioner and auditor | Delivered source file |
| `~/.bmo_iaas_state.db` | Stores active deployment records (`ID\|VPC\|Subnets\|IGW\|RTB\|SG\|EC2\|S3`) | Auto-created on host; updated on deploy/destroy |
| `~/.bmo_iaas_checkpoint.env` | Tracks step-by-step progress during active provisioning | Auto-deleted upon successful completion |
