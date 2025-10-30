#!/bin/bash
set -e

#############################################################################
# EC2 Web Server Terraform Setup Script
#
# This script:
# 1. Creates an S3 bucket for Terraform state storage
# 2. Generates SSH key pair if not exists
# 3. Initializes Terraform with S3 backend
# 4. Applies Terraform configuration to create EC2 web server
# 5. Downloads the index page via HTTP
#############################################################################

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
AWS_REGION="${AWS_REGION:-eu-west-2}"
BUCKET_NAME="${TF_STATE_BUCKET:-terraform-state-ec2-webserver-$(date +%s)}"
DYNAMODB_TABLE="${TF_STATE_LOCK_TABLE:-terraform-state-lock-ec2}"
KEY_NAME="ec2-webserver-terraform-key"
TERRAFORM_DIR="$(cd "$(dirname "$0")/terraform" && pwd)"

echo -e "${BLUE}======================================================================${NC}"
echo -e "${BLUE}  EC2 Web Server Terraform Automation${NC}"
echo -e "${BLUE}======================================================================${NC}"
echo ""

#############################################################################
# Function: Print step
#############################################################################
print_step() {
    echo -e "${BLUE}[Step $1]${NC} $2"
}

print_success() {
    echo -e "${GREEN}[OK]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

print_warning() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

#############################################################################
# Function: Check prerequisites
#############################################################################
check_prerequisites() {
    print_step "1/10" "Checking prerequisites..."
    
    local missing_tools=()
    
    # Check for AWS CLI
    if ! command -v aws &> /dev/null; then
        missing_tools+=("aws-cli")
    fi
    
    # Check for Terraform
    if ! command -v terraform &> /dev/null; then
        missing_tools+=("terraform")
    fi
    
    # Check for Ansible
    if ! command -v ansible-playbook &> /dev/null; then
        missing_tools+=("ansible")
    fi
    
    # Check for ssh-keygen
    if ! command -v ssh-keygen &> /dev/null; then
        missing_tools+=("ssh-keygen")
    fi
    
    # Check for curl
    if ! command -v curl &> /dev/null; then
        missing_tools+=("curl")
    fi
    
    if [ ${#missing_tools[@]} -ne 0 ]; then
        print_error "Missing required tools: ${missing_tools[*]}"
        echo ""
        echo "Please install the missing tools:"
        echo "  - AWS CLI: https://aws.amazon.com/cli/"
        echo "  - Terraform: https://www.terraform.io/downloads"
        echo "  - Ansible: pip install ansible (or apt/brew install ansible)"
        echo "  - ssh-keygen: Usually comes with openssh"
        echo "  - curl: Usually pre-installed"
        exit 1
    fi
    
    # Check AWS credentials
    if ! aws sts get-caller-identity &> /dev/null; then
        print_error "AWS credentials not configured or invalid"
        echo ""
        echo "Please configure AWS credentials:"
        echo "  aws configure"
        exit 1
    fi
    
    local aws_account=$(aws sts get-caller-identity --query Account --output text)
    local aws_user=$(aws sts get-caller-identity --query Arn --output text)
    
    print_success "AWS CLI installed and configured"
    print_success "Terraform installed ($(terraform version -json | grep -o '"version":"[^"]*' | cut -d'"' -f4))"
    echo "  AWS Account: $aws_account"
    echo "  AWS User: $aws_user"
    echo "  Region: $AWS_REGION"
    echo ""
}

#############################################################################
# Function: Create default VPC if needed
#############################################################################
create_default_vpc() {
    print_step "2/10" "Checking for default VPC..."
    
    # Check if default VPC exists
    local default_vpc=$(aws ec2 describe-vpcs \
        --filters "Name=isDefault,Values=true" \
        --query 'Vpcs[0].VpcId' \
        --output text \
        --region "$AWS_REGION" 2>/dev/null || echo "")
    
    if [ -n "$default_vpc" ] && [ "$default_vpc" != "None" ]; then
        print_success "Default VPC exists: $default_vpc"
    else
        print_warning "No default VPC found. Creating one..."
        
        # Create default VPC
        aws ec2 create-default-vpc --region "$AWS_REGION" &>/dev/null || true
        
        # Wait a moment for it to be created
        sleep 2
        
        default_vpc=$(aws ec2 describe-vpcs \
            --filters "Name=isDefault,Values=true" \
            --query 'Vpcs[0].VpcId' \
            --output text \
            --region "$AWS_REGION" 2>/dev/null || echo "")
        
        if [ -n "$default_vpc" ] && [ "$default_vpc" != "None" ]; then
            print_success "Created default VPC: $default_vpc"
        else
            print_warning "Could not create default VPC (may already have VPCs)"
            echo "  Terraform will use an existing VPC"
        fi
    fi
    
    echo ""
}

#############################################################################
# Function: Create S3 bucket for Terraform state
#############################################################################
create_s3_bucket() {
    print_step "3/10" "Creating S3 bucket for Terraform state..."
    
    # Check if bucket already exists
    if aws s3 ls "s3://$BUCKET_NAME" 2>/dev/null; then
        print_warning "S3 bucket '$BUCKET_NAME' already exists"
    else
        # Create bucket
        if [ "$AWS_REGION" = "us-east-1" ]; then
            aws s3api create-bucket \
                --bucket "$BUCKET_NAME" \
                --region "$AWS_REGION" \
                2>/dev/null
        else
            aws s3api create-bucket \
                --bucket "$BUCKET_NAME" \
                --region "$AWS_REGION" \
                --create-bucket-configuration LocationConstraint="$AWS_REGION" \
                2>/dev/null
        fi
        print_success "Created S3 bucket: $BUCKET_NAME"
    fi
    
    # Enable versioning
    aws s3api put-bucket-versioning \
        --bucket "$BUCKET_NAME" \
        --versioning-configuration Status=Enabled
    print_success "Enabled versioning on bucket"
    
    # Enable encryption
    aws s3api put-bucket-encryption \
        --bucket "$BUCKET_NAME" \
        --server-side-encryption-configuration '{
            "Rules": [{
                "ApplyServerSideEncryptionByDefault": {
                    "SSEAlgorithm": "AES256"
                }
            }]
        }'
    print_success "Enabled encryption on bucket"
    
    # Block public access
    aws s3api put-public-access-block \
        --bucket "$BUCKET_NAME" \
        --public-access-block-configuration \
            BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
    print_success "Configured public access block"
    
    echo ""
}

#############################################################################
# Function: Create DynamoDB table for state locking
#############################################################################
create_dynamodb_table() {
    print_step "4/10" "Creating DynamoDB table for state locking..."
    
    # Check if table exists
    if aws dynamodb describe-table --table-name "$DYNAMODB_TABLE" --region "$AWS_REGION" &>/dev/null; then
        print_warning "DynamoDB table '$DYNAMODB_TABLE' already exists"
    else
        aws dynamodb create-table \
            --table-name "$DYNAMODB_TABLE" \
            --attribute-definitions AttributeName=LockID,AttributeType=S \
            --key-schema AttributeName=LockID,KeyType=HASH \
            --billing-mode PAY_PER_REQUEST \
            --region "$AWS_REGION" \
            --tags Key=Purpose,Value=Terraform-State-Lock \
            &>/dev/null
        
        print_success "Created DynamoDB table: $DYNAMODB_TABLE"
        
        # Wait for table to be active
        echo -n "  Waiting for table to be active"
        aws dynamodb wait table-exists --table-name "$DYNAMODB_TABLE" --region "$AWS_REGION"
        echo " Done"
    fi
    
    echo ""
}

#############################################################################
# Function: Generate SSH key pair
#############################################################################
generate_ssh_key() {
    print_step "5/10" "Setting up SSH key pair..."
    
    local key_path="$TERRAFORM_DIR/$KEY_NAME"
    
    if [ -f "$key_path" ] && [ -f "$key_path.pub" ]; then
        print_warning "SSH key pair already exists: $key_path"
    else
        ssh-keygen -t rsa -b 4096 -f "$key_path" -N "" -C "terraform-ec2-webserver" -q
        chmod 400 "$key_path"
        chmod 644 "$key_path.pub"
        print_success "Generated SSH key pair: $key_path"
    fi
    
    echo "  Public key: $key_path.pub"
    echo "  Private key: $key_path"
    echo ""
}

#############################################################################
# Function: Initialize Terraform
#############################################################################
initialize_terraform() {
    print_step "6/10" "Initializing Terraform..."
    
    cd "$TERRAFORM_DIR"
    
    # Create backend configuration file
    cat > backend-config.tfvars << EOF
bucket         = "$BUCKET_NAME"
key            = "ec2-webserver/terraform.tfstate"
region         = "$AWS_REGION"
encrypt        = true
EOF
    
    print_success "Created backend configuration"
    
    # Initialize Terraform with backend config
    echo ""
    echo "Initializing Terraform (this may take a moment)..."
    
    # Try with reconfigure first (handles backend changes)
    if terraform init -backend-config=backend-config.tfvars -reconfigure -upgrade 2>&1 | tee /tmp/terraform-init.log; then
        print_success "Terraform initialized successfully"
    else
        echo ""
        print_warning "Initial attempt failed, checking error..."
        
        # Check if it's a network/timeout issue
        if grep -q "request canceled\|timeout\|Timeout\|connection" /tmp/terraform-init.log; then
            print_warning "Network timeout detected. Retrying in 5 seconds..."
            sleep 5
            
            if terraform init -backend-config=backend-config.tfvars -reconfigure -upgrade; then
                print_success "Terraform initialized successfully on retry"
            else
                print_error "Terraform initialization failed after retry"
                echo ""
                echo "Troubleshooting:"
                echo "  1. Check your internet connection"
                echo "  2. Try again in a few minutes (Terraform registry may be slow)"
                echo "  3. Manually run: cd terraform && terraform init -reconfigure"
                exit 1
            fi
        else
            print_error "Terraform initialization failed"
            echo ""
            echo "Try running manually:"
            echo "  cd $TERRAFORM_DIR"
            echo "  terraform init -backend-config=backend-config.tfvars -reconfigure"
            exit 1
        fi
    fi
    
    rm -f /tmp/terraform-init.log
    
    echo ""
}

#############################################################################
# Function: Apply Terraform configuration
#############################################################################
apply_terraform() {
    print_step "7/10" "Applying Terraform configuration..."
    
    cd "$TERRAFORM_DIR"
    
    # Create terraform.tfvars if it doesn't exist
    if [ ! -f "terraform.tfvars" ]; then
        cat > terraform.tfvars << EOF
aws_region = "$AWS_REGION"
instance_type = "t2.micro"
key_name = "$KEY_NAME"
EOF
        print_success "Created terraform.tfvars"
    fi
    
    echo ""
    echo -e "${BLUE}Running terraform plan...${NC}"
    echo ""
    
    terraform plan -out=tfplan
    
    if [ $? -eq 0 ]; then
        echo ""
        echo -e "${BLUE}Applying Terraform plan...${NC}"
        echo ""
        
        terraform apply tfplan
        
        if [ $? -eq 0 ]; then
            echo ""
            print_success "Terraform applied successfully!"
            echo ""
            
            # Display outputs
            echo -e "${BLUE}======================================================================${NC}"
            echo -e "${BLUE}  Deployment Summary${NC}"
            echo -e "${BLUE}======================================================================${NC}"
            terraform output
            echo -e "${BLUE}======================================================================${NC}"
            
            # Save outputs to file
            terraform output -json > outputs.json
            print_success "Outputs saved to: $TERRAFORM_DIR/outputs.json"
            
        else
            print_error "Terraform apply failed"
            exit 1
        fi
    else
        print_error "Terraform plan failed"
        exit 1
    fi
    
    echo ""
}

#############################################################################
# Function: Configure with Ansible
#############################################################################
configure_with_ansible() {
    print_step "8/10" "Configuring web server with Ansible..."
    
    cd "$TERRAFORM_DIR"
    
    # Get outputs from Terraform
    local public_ip=$(terraform output -raw public_ip 2>/dev/null)
    local private_key="${TERRAFORM_DIR}/${KEY_NAME}"
    
    if [ -z "$public_ip" ]; then
        print_error "Could not get public IP from Terraform output"
        return 1
    fi
    
    echo "  Instance IP: $public_ip"
    echo "  Waiting for SSH to be ready..."
    
    # Wait for SSH to be ready
    local max_attempts=30
    local attempt=0
    while [ $attempt -lt $max_attempts ]; do
        attempt=$((attempt + 1))
        echo -n "  Attempt $attempt/$max_attempts: "
        
        if ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 -i "$private_key" ubuntu@$public_ip "echo 'SSH Ready'" &>/dev/null; then
            echo "Connected!"
            break
        else
            echo "Not ready yet..."
            sleep 5
        fi
    done
    
    # Wait for user-data to complete
    echo "  Waiting for initial setup to complete..."
    ssh -o StrictHostKeyChecking=no -i "$private_key" ubuntu@$public_ip \
        'while [ ! -f /tmp/user_data_complete.txt ]; do sleep 2; done' 2>/dev/null || true
    
    echo ""
    
    # Create Ansible inventory
    local ansible_dir="$(dirname "$TERRAFORM_DIR")/ansible"
    cd "$ansible_dir"
    
    cat > inventory << EOF
[webserver]
$public_ip ansible_user=ubuntu ansible_ssh_private_key_file=$private_key ansible_ssh_common_args='-o StrictHostKeyChecking=no'
EOF
    
    print_success "Created Ansible inventory"
    
    # Run Ansible playbook
    echo ""
    echo "Running Ansible playbook..."
    
    if command -v ansible-playbook &> /dev/null; then
        ansible-playbook -i inventory playbook.yml
        
        if [ $? -eq 0 ]; then
            print_success "Ansible configuration completed"
        else
            print_error "Ansible configuration failed"
            return 1
        fi
    else
        print_error "Ansible not installed"
        echo ""
        echo "Install Ansible:"
        echo "  # Ubuntu/Debian:"
        echo "  sudo apt install ansible"
        echo ""
        echo "  # macOS:"
        echo "  brew install ansible"
        echo ""
        echo "  # Other:"
        echo "  pip install ansible"
        return 1
    fi
    
    echo ""
}

#############################################################################
# Function: Download and verify web page
#############################################################################
download_and_verify_webpage() {
    print_step "9/10" "Downloading and verifying web page..."
    
    cd "$TERRAFORM_DIR"
    
    # Get public IP from Terraform output
    local public_ip=$(terraform output -raw public_ip 2>/dev/null)
    
    if [ -z "$public_ip" ]; then
        print_error "Could not get public IP from Terraform output"
        return 1
    fi
    
    echo "  Web server URL: http://$public_ip"
    echo ""
    
    # Download the index page
    if curl -s "http://$public_ip" -o downloaded_index.html; then
        print_success "Downloaded index page to: $TERRAFORM_DIR/downloaded_index.html"
        echo ""
        echo "Index page content:"
        echo "-------------------------------------------------------------------"
        cat downloaded_index.html
        echo "-------------------------------------------------------------------"
        echo ""
        print_success "Web server is accessible at: http://$public_ip"
    else
        print_error "Failed to download index page"
        echo ""
        echo "Troubleshooting:"
        echo "  1. Check security group allows HTTP (port 80)"
        echo "  2. SSH to instance: ssh -i terraform/$KEY_NAME ubuntu@$public_ip"
        echo "  3. Check Nginx: sudo systemctl status nginx"
        return 1
    fi
    
    echo ""
}

#############################################################################
# Function: Display cleanup instructions
#############################################################################
display_cleanup_instructions() {
    print_step "10/10" "Deployment Summary"
    
    echo ""
    echo -e "${YELLOW}======================================================================${NC}"
    echo -e "${YELLOW}  Cleanup Instructions${NC}"
    echo -e "${YELLOW}======================================================================${NC}"
    echo ""
    echo "To destroy the infrastructure when you're done:"
    echo ""
    echo "  cd $TERRAFORM_DIR"
    echo "  terraform destroy"
    echo ""
    echo "To also remove the S3 bucket and DynamoDB table:"
    echo ""
    echo "  # Delete all objects in bucket first"
    echo "  aws s3 rm s3://$BUCKET_NAME --recursive"
    echo "  # Delete the bucket"
    echo "  aws s3api delete-bucket --bucket $BUCKET_NAME --region $AWS_REGION"
    echo "  # Delete DynamoDB table"
    echo "  aws dynamodb delete-table --table-name $DYNAMODB_TABLE --region $AWS_REGION"
    echo ""
    echo -e "${YELLOW}======================================================================${NC}"
    echo ""
}

#############################################################################
# Main execution
#############################################################################
main() {
    check_prerequisites
    create_default_vpc
    create_s3_bucket
    create_dynamodb_table
    generate_ssh_key
    initialize_terraform
    apply_terraform
    configure_with_ansible
    download_and_verify_webpage
    display_cleanup_instructions
    
    echo -e "${GREEN}All done!${NC}"
    echo ""
}

# Run main function
main

