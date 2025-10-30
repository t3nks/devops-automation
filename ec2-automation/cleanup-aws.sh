#!/bin/bash
set -e

#############################################################################
# Complete Cleanup Script
#
# This script removes ALL resources related to the EC2 automation:
#   - EC2 instances
#   - Security groups
#   - Key pairs (AWS and local files)
#   - Terraform state and cache
#   - Downloaded artifacts
#
# Use this to completely reset and start fresh.
#############################################################################

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

AWS_REGION="${AWS_REGION:-eu-west-2}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo -e "${BLUE}======================================================================${NC}"
echo -e "${BLUE}  Complete Cleanup - EC2 Automation${NC}"
echo -e "${BLUE}======================================================================${NC}"
echo ""

print_success() {
    echo -e "${GREEN}✓${NC} $1"
}

print_error() {
    echo -e "${RED}✗${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}⚠${NC} $1"
}

echo -e "${YELLOW}This script will remove EVERYTHING:${NC}"
echo ""
echo "AWS Resources:"
echo "  • EC2 instances (tagged Purpose=Terraform-Automation)"
echo "  • Security group: webserver-terraform-sg"
echo "  • Key pair: ec2-webserver-terraform-key"
echo ""
echo "Local Files:"
echo "  • SSH keys (private and public)"
echo "  • Terraform state and cache"
echo "  • Terraform configuration files"
echo "  • Downloaded artifacts"
echo ""
echo -e "${RED}This will completely reset everything. Make sure nothing is in use!${NC}"
echo ""
echo "Proceeding with cleanup..."
echo ""

# Find and terminate EC2 instances
echo -e "${BLUE}[1/4] Checking for EC2 instances...${NC}"
INSTANCE_IDS=$(aws ec2 describe-instances \
    --filters "Name=tag:Purpose,Values=Terraform-Automation" \
              "Name=instance-state-name,Values=running,pending,stopping,stopped" \
    --query 'Reservations[*].Instances[*].InstanceId' \
    --output text \
    --region "$AWS_REGION" 2>/dev/null || echo "")

if [ -n "$INSTANCE_IDS" ]; then
    echo "  Found instances: $INSTANCE_IDS"
    echo "  Terminating instances..."
    aws ec2 terminate-instances --instance-ids $INSTANCE_IDS --region "$AWS_REGION"
    print_success "Terminating instances..."
    echo "  Waiting for instances to terminate..."
    aws ec2 wait instance-terminated --instance-ids $INSTANCE_IDS --region "$AWS_REGION" 2>/dev/null || true
    print_success "Instances terminated"
else
    print_success "No EC2 instances found"
fi

# Delete security group
echo ""
echo -e "${BLUE}[2/4] Checking for security group...${NC}"
SG_ID=$(aws ec2 describe-security-groups \
    --filters "Name=group-name,Values=webserver-terraform-sg" \
    --query 'SecurityGroups[0].GroupId' \
    --output text \
    --region "$AWS_REGION" 2>/dev/null || echo "")

if [ -n "$SG_ID" ] && [ "$SG_ID" != "None" ]; then
    echo "  Found security group: $SG_ID"
    echo "  Deleting security group..."
    # Retry deletion in case of dependencies
    max_attempts=5
    for i in $(seq 1 $max_attempts); do
        if aws ec2 delete-security-group --group-id "$SG_ID" --region "$AWS_REGION" 2>/dev/null; then
            print_success "Deleted security group"
            break
        else
            if [ $i -lt $max_attempts ]; then
                echo "  Attempt $i/$max_attempts failed, retrying in 5s..."
                sleep 5
            else
                print_error "Failed to delete security group (may have dependencies)"
            fi
        fi
    done
else
    print_success "No security group found"
fi

# Delete key pair from AWS
echo ""
echo -e "${BLUE}[3/4] Checking for key pair in AWS...${NC}"
KEY_EXISTS=$(aws ec2 describe-key-pairs \
    --key-names "ec2-webserver-terraform-key" \
    --query 'KeyPairs[0].KeyName' \
    --output text \
    --region "$AWS_REGION" 2>/dev/null || echo "")

if [ -n "$KEY_EXISTS" ] && [ "$KEY_EXISTS" != "None" ]; then
    echo "  Found key pair: $KEY_EXISTS"
    echo "  Deleting key pair..."
    aws ec2 delete-key-pair --key-name "ec2-webserver-terraform-key" --region "$AWS_REGION"
    print_success "Deleted key pair from AWS"
else
    print_success "No key pair found in AWS"
fi

# Delete local key files
echo ""
echo -e "${BLUE}[4/5] Cleaning up local SSH keys...${NC}"
KEY_FILES=("$SCRIPT_DIR/terraform/ec2-webserver-terraform-key" \
           "$SCRIPT_DIR/terraform/ec2-webserver-terraform-key.pub")

removed_count=0
for key_file in "${KEY_FILES[@]}"; do
    if [ -f "$key_file" ]; then
        rm -f "$key_file"
        removed_count=$((removed_count + 1))
    fi
done

if [ $removed_count -gt 0 ]; then
    print_success "Deleted $removed_count local key file(s)"
else
    print_success "No local key files found"
fi

# Clean up Terraform state and cache
echo ""
echo -e "${BLUE}[5/5] Cleaning up Terraform state, cache, and artifacts...${NC}"
TERRAFORM_DIR="$SCRIPT_DIR/terraform"

# Remove all Terraform files
removed_count=0
if [ -d "$TERRAFORM_DIR/.terraform" ]; then
    rm -rf "$TERRAFORM_DIR/.terraform"
    removed_count=$((removed_count + 1))
fi

TERRAFORM_FILES=(
    "$TERRAFORM_DIR/.terraform.lock.hcl"
    "$TERRAFORM_DIR/terraform.tfstate"
    "$TERRAFORM_DIR/terraform.tfstate.backup"
    "$TERRAFORM_DIR/tfplan"
    "$TERRAFORM_DIR/backend-config.tfvars"
    "$TERRAFORM_DIR/terraform.tfvars"
    "$TERRAFORM_DIR/downloaded_index.html"
    "$TERRAFORM_DIR/outputs.json"
)

for tf_file in "${TERRAFORM_FILES[@]}"; do
    if [ -f "$tf_file" ]; then
        rm -f "$tf_file"
        removed_count=$((removed_count + 1))
    fi
done

if [ $removed_count -gt 0 ]; then
    print_success "Deleted $removed_count Terraform file(s) and directories"
else
    print_success "No Terraform files found to clean"
fi

echo ""
echo -e "${GREEN}======================================================================${NC}"
echo -e "${GREEN}  Complete Cleanup Finished!${NC}"
echo -e "${GREEN}======================================================================${NC}"
echo ""
echo "Everything has been removed. You now have a clean slate."
echo ""
echo "Next steps:"
echo "  1. Run './setup-terraform.sh' to deploy fresh infrastructure"
echo ""

