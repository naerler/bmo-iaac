#!/bin/bash
set -euo pipefail
export AWS_PAGER=""

# 1. GLOBAL CONFIGURATION & STATE STORAGE

REGION="${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null || true)}}"
REGION="${REGION:-us-east-1}"
OWNER="Nour Sabri"
STATE_FILE="$HOME/.bmo_iaac_state.db"
CHECKPOINT_FILE="$HOME/.bmo_iaac_checkpoint.env"
touch "$STATE_FILE"

# Terminal Colors
WHITE='\033[1;37m'
CYAN='\033[0;36m'
RED='\033[0;31m'
NC='\033[0m'
LAVENDER='\033[38;5;141m'


# 2. ASCII BANNER

print_banner() {
    echo -e "${CYAN}"
    cat << 'EOF'
 ____  __  __   ___     ___                ____  ✫
| __ )|  \/  | / _ \   |_ _|     _      _ / ___|  ✫
|  _ \| |\/| || | | |   | |  / _` | / _` | |      ✫
| |_) | |  | || |_| |   | | | (_| || (_| | |___   ✫
|____/|_|  |_| \___/   |___| \__,_| \__,_|\____| ✫

              ★·.·´¯`·.·★  BMO Cloud Provisioner ★·.·´¯`·.·★
EOF
    echo -e "${NC}"
}


# 3. CHECKPOINT HELPER (RESUMABLE DEPLOYMENT SUPPORT)

save_checkpoint() {
    cat > "$CHECKPOINT_FILE" << EOF
DEPLOY_ID="${DEPLOY_ID:-}"
VPC_ID="${VPC_ID:-}"
PUB_SUBNET_ID="${PUB_SUBNET_ID:-}"
PRIV_SUBNET_ID="${PRIV_SUBNET_ID:-}"
IGW_ID="${IGW_ID:-}"
RTB_ID="${RTB_ID:-}"
RTB_CONFIGURED="${RTB_CONFIGURED:-false}"
SG_ID="${SG_ID:-}"
SG_CONFIGURED="${SG_CONFIGURED:-false}"
EC2_ID="${EC2_ID:-}"
BUCKET_NAME="${BUCKET_NAME:-}"
EOF
}


# 4. AUTOMATED & IDEMPOTENT INFRASTRUCTURE DEPLOYMENT

deploy_stack() {
    local DEPLOY_ID="" VPC_ID="" PUB_SUBNET_ID="" PRIV_SUBNET_ID=""
    local IGW_ID="" RTB_ID="" RTB_CONFIGURED="false"
    local SG_ID="" SG_CONFIGURED="false" EC2_ID="" BUCKET_NAME=""

    # Check for an interrupted deployment to resume from last checkpoint
    if [[ -s "$CHECKPOINT_FILE" ]]; then
        # shellcheck disable=SC1090
        source "$CHECKPOINT_FILE"
        echo -e "${RED}[!] Unfinished deployment detected: ${DEPLOY_ID}${NC}"
        read -r -p "Resume from last completed step? (y/n): " RESUME_CHOICE
        if [[ ! "$RESUME_CHOICE" =~ ^[Yy]$ ]]; then
            rm -f "$CHECKPOINT_FILE"
            DEPLOY_ID="" VPC_ID="" PUB_SUBNET_ID="" PRIV_SUBNET_ID=""
            IGW_ID="" RTB_ID="" RTB_CONFIGURED="false"
            SG_ID="" SG_CONFIGURED="false" EC2_ID="" BUCKET_NAME=""
        fi
    fi

    if [[ -z "$DEPLOY_ID" ]]; then
        DEPLOY_ID="BMO-$((RANDOM % 9000 + 1000))"
        save_checkpoint
    fi

    echo -e "${CYAN}[*] Deploying infrastructure | ID: ${DEPLOY_ID} | Region: ${REGION}${NC}\n"

    # [Step 1] Create VPC and enable DNS hostnames
    if [[ -n "$VPC_ID" ]]; then
        echo -e "${LAVENDER}[1/7] VPC Already Exists (Skipped):${NC} $VPC_ID"
    else
        VPC_ID=$(aws ec2 create-vpc \
            --cidr-block 10.0.0.0/16 \
            --region "$REGION" \
            --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=${DEPLOY_ID}-VPC},{Key=Owner,Value=${OWNER}}]" \
            --query 'Vpc.VpcId' --output text)
        aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames '{"Value":true}' --region "$REGION"
        save_checkpoint
        echo -e "${WHITE}[1/7] VPC Created:${NC} $VPC_ID (10.0.0.0/16)"
    fi

    # [Step 2] Create Public & Private Subnets across two Availability Zones
    if [[ -n "$PUB_SUBNET_ID" && -n "$PRIV_SUBNET_ID" ]]; then
        echo -e "${LAVENDER}[2/7] Subnets Already Exist (Skipped):${NC} Public=$PUB_SUBNET_ID | Private=$PRIV_SUBNET_ID"
    else
        local AZ1 AZ2
        AZ1=$(aws ec2 describe-availability-zones --region "$REGION" --query 'AvailabilityZones[0].ZoneName' --output text)
        AZ2=$(aws ec2 describe-availability-zones --region "$REGION" --query 'AvailabilityZones[1].ZoneName' --output text)

        if [[ -z "$PUB_SUBNET_ID" ]]; then
            PUB_SUBNET_ID=$(aws ec2 create-subnet \
                --vpc-id "$VPC_ID" --cidr-block 10.0.1.0/24 --availability-zone "$AZ1" --region "$REGION" \
                --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${DEPLOY_ID}-Public-Subnet},{Key=Owner,Value=${OWNER}}]" \
                --query 'Subnet.SubnetId' --output text)
            aws ec2 modify-subnet-attribute --subnet-id "$PUB_SUBNET_ID" --map-public-ip-on-launch --region "$REGION"
            save_checkpoint
        fi

        if [[ -z "$PRIV_SUBNET_ID" ]]; then
            PRIV_SUBNET_ID=$(aws ec2 create-subnet \
                --vpc-id "$VPC_ID" --cidr-block 10.0.2.0/24 --availability-zone "$AZ2" --region "$REGION" \
                --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=${DEPLOY_ID}-Private-Subnet},{Key=Owner,Value=${OWNER}}]" \
                --query 'Subnet.SubnetId' --output text)
            save_checkpoint
        fi
        echo -e "${WHITE}[2/7] Subnets Created:${NC} Public=$PUB_SUBNET_ID ($AZ1) | Private=$PRIV_SUBNET_ID ($AZ2)"
    fi

    # [Step 3] Create Internet Gateway and attach it to the VPC
    if [[ -z "$IGW_ID" ]]; then
        IGW_ID=$(aws ec2 create-internet-gateway \
            --region "$REGION" \
            --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=${DEPLOY_ID}-IGW},{Key=Owner,Value=${OWNER}}]" \
            --query 'InternetGateway.InternetGatewayId' --output text)
        save_checkpoint
    fi

    local ATTACHED_VPC
    ATTACHED_VPC=$(aws ec2 describe-internet-gateways \
        --internet-gateway-ids "$IGW_ID" --region "$REGION" \
        --query 'InternetGateways[0].Attachments[0].VpcId' --output text)

    if [[ "$ATTACHED_VPC" != "$VPC_ID" ]]; then
        aws ec2 attach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID" --region "$REGION"
        echo -e "${WHITE}[3/7] Internet Gateway Created & Attached:${NC} $IGW_ID"
    else
        echo -e "${LAVENDER}[3/7] Internet Gateway Already Attached (Skipped):${NC} $IGW_ID"
    fi

    # [Step 4] Create Custom Route Table and route external traffic to the Public Subnet
    if [[ -z "$RTB_ID" ]]; then
        RTB_ID=$(aws ec2 create-route-table \
            --vpc-id "$VPC_ID" --region "$REGION" \
            --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=${DEPLOY_ID}-Public-RTB},{Key=Owner,Value=${OWNER}}]" \
            --query 'RouteTable.RouteTableId' --output text)
        save_checkpoint
    fi

    if [[ "$RTB_CONFIGURED" != "true" ]]; then
        aws ec2 create-route --route-table-id "$RTB_ID" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" --region "$REGION" >/dev/null 2>&1 || true
        aws ec2 associate-route-table --route-table-id "$RTB_ID" --subnet-id "$PUB_SUBNET_ID" --region "$REGION" >/dev/null
        RTB_CONFIGURED="true"
        save_checkpoint
        echo -e "${WHITE}[4/7] Route Table Configured:${NC} $RTB_ID -> Public Subnet ($PUB_SUBNET_ID)"
    else
        echo -e "${LAVENDER}[4/7] Route Table Already Configured (Skipped):${NC} $RTB_ID"
    fi

    # [Step 5] Create Security Group allowing SSH (22) and HTTP (80)
    if [[ -z "$SG_ID" ]]; then
        SG_ID=$(aws ec2 create-security-group \
            --group-name "${DEPLOY_ID}-SG" \
            --description "BMO IaaC Security Group - ${OWNER}" \
            --vpc-id "$VPC_ID" --region "$REGION" \
            --query 'GroupId' --output text)
        save_checkpoint
    fi

    if [[ "$SG_CONFIGURED" != "true" ]]; then
        aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --protocol tcp --port 22 --cidr 0.0.0.0/0 --region "$REGION" >/dev/null 2>&1 || true
        aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --protocol tcp --port 80 --cidr 0.0.0.0/0 --region "$REGION" >/dev/null
        SG_CONFIGURED="true"
        save_checkpoint
        echo -e "${WHITE}[5/7] Security Group Created:${NC} $SG_ID (Allowed Ports: 22, 80)"
    else
        echo -e "${LAVENDER}[5/7] Security Group Already Configured (Skipped):${NC} $SG_ID"
    fi

    # [Step 6] Fetch latest Amazon Linux 2023 AMI via SSM and launch EC2 Instance
    if [[ -n "$EC2_ID" ]]; then
        echo -e "${LAVENDER}[6/7] EC2 Instance Already Exists (Skipped):${NC} $EC2_ID"
    else
        local AMI_ID
        AMI_ID=$(aws ssm get-parameters \
            --names /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
            --region "$REGION" --query 'Parameters[0].Value' --output text)

        EC2_ID=$(aws ec2 run-instances \
            --image-id "$AMI_ID" --instance-type t3.micro \
            --subnet-id "$PUB_SUBNET_ID" --security-group-ids "$SG_ID" --region "$REGION" \
            --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${DEPLOY_ID}-EC2},{Key=Owner,Value=${OWNER}}]" \
            --query 'Instances[0].InstanceId' --output text)
        save_checkpoint
        echo -e "${WHITE}[6/7] EC2 Instance Launched:${NC} $EC2_ID (Type: t3.micro | AMI: $AMI_ID)"
    fi

    # [Step 7] Create S3 Bucket with Public Access Block and AES-256 Encryption
    if [[ -z "$BUCKET_NAME" ]]; then
        BUCKET_NAME="bmo-iaac-${DEPLOY_ID,,}-$(date +%s)"
        if [[ "$REGION" == "us-east-1" ]]; then
            aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$REGION" >/dev/null
        else
            aws s3api create-bucket --bucket "$BUCKET_NAME" --region "$REGION" \
                --create-bucket-configuration LocationConstraint="$REGION" >/dev/null
        fi
        save_checkpoint
    fi

    aws s3api put-public-access-block --bucket "$BUCKET_NAME" \
        --public-access-block-configuration "BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true"
    aws s3api put-bucket-encryption --bucket "$BUCKET_NAME" \
        --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
    echo -e "${WHITE}[7/7] S3 Bucket Secured:${NC} $BUCKET_NAME (Public Access Blocked + AES256)"

    # Commit completed deployment to permanent state file and clear checkpoint
    echo "${DEPLOY_ID}|${VPC_ID}|${PUB_SUBNET_ID}|${PRIV_SUBNET_ID}|${IGW_ID}|${RTB_ID}|${SG_ID}|${EC2_ID}|${BUCKET_NAME}" >> "$STATE_FILE"
    rm -f "$CHECKPOINT_FILE"
    echo -e "\n${LAVENDER} Deployment completed successfully! Deployment ID: ${DEPLOY_ID}${NC}"
}


# 5. LIST ACTIVE DEPLOYMENTS

list_deployments() {
    echo -e "                                            "
    echo -e "${LAVENDER}✫✫ Active Deployments in BMO IaaC ✫✫${NC}"
    echo -e "                                                "
    if [[ ! -s "$STATE_FILE" ]]; then
        echo -e "                                                "
        echo -e "✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫"
        echo "No active deployments recorded!"
        echo -e "✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫"
        echo -e "                                                "
        return
    fi

    awk -F'|' -v lav="${LAVENDER}" -v nc="${NC}" '
    BEGIN {
        printf "%s✫─────────────────────────────────────────────────────────────────────────────────────────────────✫%s\n", lav, nc
        printf "%s│ %-12s │ %-23s │ %-21s │ %-30s │%s\n", lav, "DEPLOY ID", "VPC ID", "EC2 INSTANCE", "S3 BUCKET", nc
        printf "%s├──────────────┼─────────────────────────┼───────────────────────┼────────────────────────────────┤%s\n", lav, nc
    }
    {
        printf "%s│%s %-12s %s│%s %-23s %s│%s %-21s %s│%s %-30s %s│%s\n", lav, nc, $1, lav, nc, $2, lav, nc, $8, lav, nc, $9, lav, nc
    }
    END {
        printf "%s✫─────────────────────────────────────────────────────────────────────────────────────────────────✫%s\n\n", lav, nc
    }' "$STATE_FILE"
}


# 6. INFRASTRUCTURE AUDIT & SECURITY ANALYSIS

style_table() {
    awk -v w="${WHITE}" -v lav="${LAVENDER}" -v nc="${NC}" '
    /^[[:space:]|+-]+$/ {
        gsub(/\+/, "✫")
        print w $0 nc
        next
    }
    {
        gsub(/\+/, "✫")
        gsub(/\|/, w "|" lav)
        print lav $0 nc
    }'
}

audit_stack() {
    local TARGET_ID="${1:-}"
    if [[ -z "$TARGET_ID" ]]; then
        echo -e "${RED}[!] Error: Please provide a valid Deployment ID.${NC}"
        return
    fi

    local RECORD
    RECORD=$(grep -E "^${TARGET_ID}\|" "$STATE_FILE" || true)
    if [[ -z "$RECORD" ]]; then
        echo -e "${RED}[!] Error: Deployment ID '${TARGET_ID}' not found.${NC}"
        return
    fi

    IFS='|' read -r DEPLOY_ID VPC_ID PUB_SUBNET_ID PRIV_SUBNET_ID IGW_ID RTB_ID SG_ID EC2_ID BUCKET_NAME <<< "$RECORD"

    echo -e "${CYAN}   INFRASTRUCTURE & SECURITY AUDIT REPORT :: ${DEPLOY_ID}${NC}"
    echo -e "${CYAN}✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫✫${NC}"

    echo -e "\n${LAVENDER}[1] Virtual Private Cloud (VPC):${NC}"
    aws ec2 describe-vpcs --vpc-ids "$VPC_ID" --region "$REGION" \
        --query 'Vpcs[*].{VPC_ID:VpcId,CIDR:CidrBlock,State:State}' --output table | style_table

    echo -e "\n${LAVENDER}[2] Subnets (Public & Private):${NC}"
    aws ec2 describe-subnets --subnet-ids "$PUB_SUBNET_ID" "$PRIV_SUBNET_ID" --region "$REGION" \
        --query 'Subnets[*].{Subnet_ID:SubnetId,CIDR:CidrBlock,AZ:AvailabilityZone,AutoPublicIP:MapPublicIpOnLaunch}' --output table | style_table

    echo -e "\n${LAVENDER}[3] Internet Gateway & Routing:${NC}"
    aws ec2 describe-internet-gateways --internet-gateway-ids "$IGW_ID" --region "$REGION" \
        --query 'InternetGateways[*].{IGW_ID:InternetGatewayId,AttachedVPC:Attachments[0].VpcId,State:Attachments[0].State}' --output table | style_table
    aws ec2 describe-route-tables --route-table-ids "$RTB_ID" --region "$REGION" \
        --query 'RouteTables[*].Routes[*].{Destination:DestinationCidrBlock,Target:GatewayId,State:State}' --output table | style_table

    echo -e "\n${LAVENDER}[4] Security Group Ingress Rules:${NC}"
    aws ec2 describe-security-groups --group-ids "$SG_ID" --region "$REGION" \
        --query 'SecurityGroups[*].IpPermissions[*].{Protocol:IpProtocol,FromPort:FromPort,ToPort:ToPort,Source:IpRanges[0].CidrIp}' --output table | style_table

    echo -e "\n${LAVENDER}[5] Compute Instance (EC2):${NC}"
    aws ec2 describe-instances --instance-ids "$EC2_ID" --region "$REGION" \
        --query 'Reservations[*].Instances[*].{Instance_ID:InstanceId,Type:InstanceType,State:State.Name,PublicIP:PublicIpAddress,PrivateIP:PrivateIpAddress}' --output table | style_table

    echo -e "\n${LAVENDER}[6] S3 Bucket Security Configuration (${BUCKET_NAME}):${NC}"
    if ! aws s3api get-public-access-block --bucket "$BUCKET_NAME" --region "$REGION" --output table 2>/dev/null | style_table; then
        echo "Unable to retrieve Public Access Block settings."
    fi
    if ! aws s3api get-bucket-encryption --bucket "$BUCKET_NAME" --region "$REGION" \
        --query 'ServerSideEncryptionConfiguration.Rules[*].ApplyServerSideEncryptionByDefault.{EncryptionAlgorithm:SSEAlgorithm}' --output table 2>/dev/null | style_table; then
        echo "Unable to retrieve Encryption settings."
    fi
}


# 7. REVERSE-DEPENDENCY CLEANUP (DESTROY)

destroy_stack() {
    local TARGET_ID="${1:-}"
    if [[ -z "$TARGET_ID" ]]; then
        echo -e "${RED}[!] Error: Please provide a valid Deployment ID.${NC}"
        return
    fi

    local RECORD
    RECORD=$(grep -E "^${TARGET_ID}\|" "$STATE_FILE" || true)
    if [[ -z "$RECORD" ]]; then
        echo -e "${RED}[!] Error: Deployment ID '${TARGET_ID}' not found.${NC}"
        return
    fi

    IFS='|' read -r DEPLOY_ID VPC_ID PUB_SUBNET_ID PRIV_SUBNET_ID IGW_ID RTB_ID SG_ID EC2_ID BUCKET_NAME <<< "$RECORD"

    read -r -p "Confirm permanent deletion of all resources under ${DEPLOY_ID}? (y/n): " CONFIRM
    if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
        echo -e "${WHITE}[!] Cleanup aborted.${NC}"
        return
    fi

    echo -e "\n${RED}[*] Starting reverse-order cleanup for ${DEPLOY_ID}...${NC}"

    aws s3 rb "s3://$BUCKET_NAME" --force --region "$REGION"
    echo -e "${WHITE}[1/7] S3 Bucket Deleted: $BUCKET_NAME${NC}"

    aws ec2 terminate-instances --instance-ids "$EC2_ID" --region "$REGION" >/dev/null
    echo -e "${WHITE}[...] Waiting for EC2 instance ($EC2_ID) to terminate and release ENI...${NC}"
    aws ec2 wait instance-terminated --instance-ids "$EC2_ID" --region "$REGION"
    echo -e "${WHITE}[2/7] EC2 Instance Terminated: $EC2_ID${NC}"

    aws ec2 delete-security-group --group-id "$SG_ID" --region "$REGION"
    echo -e "${WHITE}[3/7] Security Group Deleted: $SG_ID${NC}"

    aws ec2 delete-subnet --subnet-id "$PUB_SUBNET_ID" --region "$REGION"
    aws ec2 delete-subnet --subnet-id "$PRIV_SUBNET_ID" --region "$REGION"
    echo -e "${WHITE}[4/7] Subnets Deleted: $PUB_SUBNET_ID, $PRIV_SUBNET_ID${NC}"

    aws ec2 delete-route-table --route-table-id "$RTB_ID" --region "$REGION"
    echo -e "${WHITE}[5/7] Route Table Deleted: $RTB_ID${NC}"

    aws ec2 detach-internet-gateway --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID" --region "$REGION"
    aws ec2 delete-internet-gateway --internet-gateway-id "$IGW_ID" --region "$REGION"
    echo -e "${WHITE}[6/7] Internet Gateway Detached & Deleted: $IGW_ID${NC}"

    aws ec2 delete-vpc --vpc-id "$VPC_ID" --region "$REGION"
    echo -e "${WHITE}[7/7] VPC Deleted: $VPC_ID${NC}"

    grep -v -E "^${TARGET_ID}\|" "$STATE_FILE" > "${STATE_FILE}.tmp" || true
    mv "${STATE_FILE}.tmp" "$STATE_FILE"
    echo -e "\n${RED} Environment cleaned up and state updated successfully.${NC}"
}


# 8. INTERACTIVE MENU & CLI ROUTER

interactive_menu() {
    while true; do
        echo "  Choose✨                                                               "
        echo "  01 ▸ Deploy Infrastructure   "
        echo "  02 ▸ List Deployments        "
        echo "  03 ▸ Audit by ID             "
        echo "  04 ▸ Destroy by ID           "
        echo "  00 ▸ Exit"
        echo "                                                                "
        echo "                                                                "
        read -r -p "BMO-IaaC > Select an option: " CHOICE

        case "$CHOICE" in
            1|01) deploy_stack ;;
            2|02) list_deployments ;;
            3|03) read -r -p "Enter Deployment ID: " ID; audit_stack "$ID" ;;
            4|04) read -r -p "Enter Deployment ID to destroy: " ID; destroy_stack "$ID" ;;
            0|00) echo "Exiting BMO IaaC."; exit 0 ;;
            *) echo -e "${RED}[!] Invalid option.${NC}" ;;
        esac
    done
}


# 9. PRE-FLIGHT AUTH CHECK & ENTRYPOINT

if ! aws sts get-caller-identity >/dev/null 2>&1; then
    echo -e "${RED}[!] Error: AWS CLI is not authenticated. Run 'aws configure' first.${NC}"
    exit 1
fi

print_banner
case "${1:-}" in
    --deploy)  deploy_stack ;;
    --list)    list_deployments ;;
    --audit)   audit_stack "${2:?Please provide a Deployment ID}" ;;
    --destroy) destroy_stack "${2:?Please provide a Deployment ID}" ;;
    *)         interactive_menu ;;
esac