# DevOps Automation

Three deliverables: software lifecycle diagram, EC2 automation, and Kubernetes troubleshooter.

## 1. Software Lifecycle Workflow

**File:** `workflow/software-lifecycle-workflow.drawio`

Professional CI/CD pipeline diagram demonstrating full software development lifecycle. Clean design using Courier New font with sky blue (#87CEEB) for infrastructure and pink for build/deploy stages.

**Main Pipeline (8 stages):**
1. **SOURCE CONTROL** - Git repository, branch strategy, pull requests, code review
2. **CI TRIGGER** - Webhook events, Jenkins/GitLab CI, auto build, pipeline start
3. **BUILD** - Compile code, dependencies, unit tests, static analysis
4. **TEST** - Integration tests, security scan, code coverage, quality gates
5. **PACKAGE** - Build artifacts, Docker images, version tagging, push to registry
6. **STAGING** - Deploy to staging, E2E tests, UAT validation, smoke tests
7. **PRODUCTION** - Blue/green deploy, canary release, rolling update, health checks
8. **MONITOR** - Logs & metrics, APM tracing, alerting, dashboards

**Infrastructure & Operations Layer:**
- Infrastructure as Code (Terraform, Ansible, CloudFormation)
- Container Platform (Kubernetes, Docker Swarm, ECS/EKS)
- Artifact Repository (Docker Registry, Artifactory, Nexus/Harbor)
- Observability Stack (Prometheus, Grafana, ELK/Datadog)
- Security & Compliance (SAST/DAST, Vault, policy checks)
- State Management (S3 backend, remote state, state locking)
- Rollback & Recovery (auto-revert, backup/restore, disaster recovery)

Shows continuous feedback loop from monitoring back to source control.

View at https://app.diagrams.net/

## 2. EC2 Web Server Automation

**Directory:** `ec2-automation/`

Single script that handles everything: Terraform creates EC2, Ansible configures Nginx, script verifies.

**What it does:**
- Creates S3 bucket for Terraform state (with versioning and encryption)
- Creates DynamoDB table for state locking
- Generates SSH keys
- Creates/uses default VPC
- Deploys EC2 with Terraform
- Configures Nginx with Ansible
- Downloads index page and shows content
- Verifies everything works end-to-end

**Run it:**
```bash
cd ec2-automation
./setup-terraform.sh
```

Walks you through the process, shows you what will be created, waits for approval.

**Cleanup:**
```bash
./cleanup-aws.sh
```

Removes everything: EC2, S3 bucket, DynamoDB table, security groups, keys, local state.

**Settings:**
- Region: eu-west-2
- OS: Ubuntu 22.04 LTS
- Instance: t2.micro (free tier)

## 3. Kubernetes Troubleshooter

**Directory:** `k8s-troubleshooter/`

Finds broken pods, checks node health, pulls events and logs. Saves everything to JSON.

**Usage:**
```bash
cd k8s-troubleshooter
python3 -m venv venv
source venv/bin/activate  # or venv/bin/activate on Windows
pip install -r requirements.txt
python3 k8s_pod_troubleshooter.py
```

**What it does:**
- Identifies non-running pods (Pending, Failed, CrashLoopBackOff, etc.)
- Shows which nodes are affected
- Lists Kubernetes events for pods and nodes
- Extracts last 100 lines of logs from each container
- Saves logs to `logs/` directory
- Generates JSON report

**Requirements:**
- kubectl configured
- Permissions to read pods, events, and logs cluster-wide

## Prerequisites

**AWS automation:**
- AWS CLI configured (`aws configure`)
- Terraform 1.0+
- Ansible 2.9+

**Kubernetes troubleshooter:**
- kubectl configured
- Python 3.8+
- Cluster access with proper RBAC

**Verify:**
```bash
aws sts get-caller-identity
kubectl cluster-info
kubectl auth can-i get pods --all-namespaces
```

## Project Structure

```
devops-automation/
├── workflow/
│   └── software-lifecycle-workflow.drawio
├── ec2-automation/
│   ├── setup-terraform.sh             # Main automation script
│   ├── cleanup-aws.sh                 # Complete cleanup
│   ├── destroy-terraform.sh           # Destroy Terraform resources only
│   ├── ansible/
│   │   ├── playbook.yml               # Nginx configuration
│   │   ├── ansible.cfg
│   │   └── inventory_template
│   └── terraform/
│       ├── main.tf
│       ├── variables.tf
│       └── outputs.tf
└── k8s-troubleshooter/
    ├── k8s_pod_troubleshooter.py
    ├── install-kubernetes.sh          # K3s setup for testing
    ├── test-pods.yaml                 # Test pods with various issues
    └── requirements.txt
```

## Testing the Kubernetes Script

Need a cluster to test against? The `install-kubernetes.sh` script sets up K3s:

```bash
cd k8s-troubleshooter
sudo ./install-kubernetes.sh
kubectl apply -f test-pods.yaml
python3 k8s_pod_troubleshooter.py
```

Creates pods with ImagePullBackOff, CrashLoopBackOff, resource constraints, and init failures.

## Troubleshooting

**AWS credentials missing:** Run `aws configure`

**Terraform backend changed:** Run `./cleanup-aws.sh` then start over

**kubectl connection refused:** Check `kubectl config view` and verify cluster is up

**EC2 not responding:** Wait 2-3 minutes for cloud-init to finish. SSH in and check `sudo systemctl status nginx` if still broken

**No default VPC:** The script creates one automatically now

## Cost

t2.micro is free tier eligible (750 hours/month for 12 months). After that it's about $8.50/month if left running. S3 and DynamoDB state management costs less than $0.02/month.

Clean up resources when done.

## Notes

The EC2 automation uses Terraform with proper state management. The troubleshooter is read-only and safe in production.

All scripts have error handling. Read the errors.
