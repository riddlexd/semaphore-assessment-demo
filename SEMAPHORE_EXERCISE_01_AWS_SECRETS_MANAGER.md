# Exercise 01 — AWS Secrets Manager Integration with Semaphore UI

**Technical lab / Enterprise presales demonstration**  
**Prepared by:** Abir Ebna Harun — Sales Engineer, Semaphore UI  
**Execution date:** 4 December 2026  
**Tested version:** Semaphore UI v2.19.12  
**Status:** Successfully validated (Task #17)

> **Scope:** This is a disposable, non-production lab. All secret material used in the Ansible example is synthetic. No AWS credentials, account IDs, authentication URLs, real customer secrets, private keys or database backups are included. The AWS account is company-managed; use only the approved sandbox and resources.

## 1. Objective

Demonstrate that Semaphore UI can natively integrate with AWS Secrets Manager, retrieve an externally managed Ansible Vault password at runtime and execute a Git-managed Ansible playbook that decrypts and validates an encrypted test variable. The goal is to keep the Vault password outside the Git repository and avoid manually copying the password into Semaphore's database.

The lab also demonstrates the difference between an AWS API authentication failure, a missing Ansible Vault configuration and a successful automation run. It is an extension of the existing Semaphore assessment environment, not a rebuild.

## 2. Architecture

```mermaid
flowchart TD
    U[Operator] --> S[Semaphore UI]
    G[GitHub repository] -->|Playbook and encrypted test data| E[Ansible execution]
    S --> K[External Key Store reference]
    C[Temporary AWS credentials mounted in Docker] --> K
    K -->|GetSecretValue| A[AWS Secrets Manager - Mumbai]
    A -->|Vault password| K
    K -->|Runtime Vault credential| E
    E --> V[Decrypt and validate test variable]
    V --> L[Task log and result]
```

| Component | Lab configuration |
|---|---|
| Host | Windows 11, PowerShell, Docker Desktop / Compose |
| Semaphore UI | v2.19.12, localhost:3000, existing persistent data mount at `/var/lib/semaphore` |
| Project | Enterprise Operations Demo |
| Existing Docker services | `semaphore`, `ssh-target` (not used by this test) |
| AWS CLI | v2.43.2, profile `semaphore-lab` |
| AWS region | Asia Pacific (Mumbai), `ap-south-1` |
| AWS service | Secrets Manager; existing test secret `semaphore-lab/abir/test-token` |
| Authentication | AWS CLI browser-based local-development login; temporary credentials exported to a read-only Compose secret file |
| Git source | [riddlexd/semaphore-assessment-demo](https://github.com/riddlexd/semaphore-assessment-demo), `main` |
| Semaphore repository | Semaphore Assessment Git |
| Execution inventory | Static localhost, `ansible_connection=local` |
| New task template | AWS Secrets Manager Integration Test |

The existing assessment task and SSH target remain intact. This exercise runs Ansible on localhost **inside the Semaphore execution environment**, not against a separate remote machine. The AWS connector fetches the Vault password; Ansible decrypts the content. AWS Secrets Manager is not the Ansible Vault encryption engine.

## 3. AWS prerequisites and secret setup

### 3.1 Authentication and permissions

Use an authorized sandbox IAM identity. The original browser-based CLI login returned HTTP 400 until the administrator corrected access for local development. An AWS console login does not automatically grant CLI local-development access. The relevant AWS-managed permission policy is `SignInLocalDevelopmentAccess`. Do not grant yourself permissions or create static IAM access keys as a workaround.

The identity must be authorized to read the specific lab secret with `secretsmanager:GetSecretValue`. A customer-managed KMS key may additionally require appropriate `kms:Decrypt` authorization. This lab used the default AWS-managed `aws/secretsmanager` key. Automatic secret synchronization was disabled, so broad list permissions are not necessary for this test.

### 3.2 Install / verify AWS CLI

In Windows PowerShell, from the existing project directory:

```powershell
cd D:\semaphore_assessment_starter
aws --version
```

If the Windows PATH has not refreshed after installation, reopen PowerShell or use:

```powershell
$env:Path += ';C:\Program Files\Amazon\AWSCLIV2'
aws --version
```

Log in through the AWS browser flow and set the profile's default region:

```powershell
aws login --profile semaphore-lab --region ap-south-1
aws configure set region ap-south-1 --profile semaphore-lab
```

Complete the browser sign-in; never share an authorization URL, authorization code or credential output.

### 3.3 Create or update the demo secret

AWS Console → Secrets Manager → Store a new secret → Other type of secret. Use the AWS-managed encryption key, no automatic rotation, and a descriptive lab label. In the existing lab, the initial plain-text dummy token was later updated to a JSON object compatible with the `Login with password` key type. Use **Plaintext** mode and enter:

```json
{
  "login": "",
  "password": "REPLACE_WITH_A_DISPOSABLE_LAB_PASSWORD"
}
```

Secret name: `semaphore-lab/abir/test-token`. Choose a disposable password for a new lab; the exact value must match the password used when encrypting the Ansible Vault file. Do not use an actual API token, customer credential or AWS credential in this example. The secret already exists in the tested account; update it rather than create duplicates if reproducing that same lab with permission.

Verify the CLI can retrieve the secret without displaying its contents:

```powershell
aws secretsmanager get-secret-value --secret-id semaphore-lab/abir/test-token --region ap-south-1 --profile semaphore-lab --query Name --output text
```

Expected output is the secret name alone. This confirms the AWS CLI can read the secret, **not yet that Semaphore can**.

## 4. Provide temporary AWS credentials to Docker

The existing Semaphore Docker container cannot automatically use a Windows AWS CLI session. For the lab, we exported short-lived credentials into a file outside Git, mounted through Compose's secrets mechanism, and pointed the AWS SDK at that file. This avoids long-lived access keys and avoids putting credential values directly in container environment variables. The file still contains sensitive credentials; it must be protected and removed after the test.

### 4.1 Confirm the existing environment

```powershell
docker compose config --services
docker compose ps
docker inspect --format '{{range .Mounts}}{{println .Destination}}{{end}}' $(docker compose ps -q semaphore)
```

Expected: services `semaphore` and `ssh-target`, both running, with the Semaphore persistent data mount at `/var/lib/semaphore`.

### 4.2 Export temporary credentials (repeat after expiration)

Run the following in PowerShell, not inside the Linux container. Only export credentials for the approved sandbox identity. The command captures the credential output without printing it.

```powershell
$creds = aws configure export-credentials --profile semaphore-lab --format process | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or -not $creds.SessionToken) {
    throw "Temporary AWS credentials unavailable"
}

$labDir = Join-Path $env:LOCALAPPDATA "SemaphoreLab"
New-Item -ItemType Directory -Path $labDir -Force | Out-Null
$credPath = Join-Path $labDir "aws-credentials"

@(
    "[default]"
    "aws_access_key_id=$($creds.AccessKeyId)"
    "aws_secret_access_key=$($creds.SecretAccessKey)"
    "aws_session_token=$($creds.SessionToken)"
) | Set-Content -LiteralPath $credPath -Encoding ascii

$env:SEMAPHORE_LAB_CREDENTIALS_FILE = $credPath.Replace('\','/')
Write-Host "Credentials expire at: $($creds.Expiration)"
Remove-Variable creds
```

The file stays under the Windows user profile, outside the repository. Do not print it, inspect its values on a shared screen, upload it or place it in Git. AWS local-development credentials can expire after 15 minutes; the CLI may refresh its own session, but this exported static snapshot does not refresh itself.

### 4.3 Compose override

Leave the original `compose.yaml` unchanged. Create `compose.aws-lab.yaml` in `D:\semaphore_assessment_starter`:

```yaml
services:
  semaphore:
    environment:
      AWS_SHARED_CREDENTIALS_FILE: /run/secrets/aws_lab_credentials
      AWS_PROFILE: default
      AWS_REGION: ap-south-1
      AWS_DEFAULT_REGION: ap-south-1
    secrets:
      - aws_lab_credentials

secrets:
  aws_lab_credentials:
    file: ${SEMAPHORE_LAB_CREDENTIALS_FILE}
```

Validate and recreate only Semaphore, retaining the existing persistent data:

```powershell
docker compose -f compose.yaml -f compose.aws-lab.yaml config --quiet
docker compose -f compose.yaml -f compose.aws-lab.yaml up -d --no-deps semaphore
```

Check readiness without printing the credential file:

```powershell
docker compose -f compose.yaml -f compose.aws-lab.yaml exec -T semaphore sh -c 'test -r /run/secrets/aws_lab_credentials && echo AWS-credential-file-ready'
```

Expected output: `AWS-credential-file-ready`. This proves the file is readable in the container, not that the AWS token is valid. Never use `docker compose down -v` with the assessment environment.

## 5. Configure the native AWS Secrets Manager connector

Open the existing project in Semaphore at `http://localhost:3000`.

### 5.1 Key Store → Storages → New Storage → AWS Secrets Manager

| Field | Value |
|---|---|
| Name | AWS-Secrets-Lab |
| Region | `ap-south-1` |
| Endpoint URL | Empty (standard AWS endpoint) |
| Use IAM Role / Instance Profile | Enabled |
| Sync keys enabled | Disabled |
| Read only | Enabled |

The IAM role checkbox instructs Semaphore to use the AWS SDK's ambient credential chain. In this local lab the provider is a mounted shared credentials file, **not an actual EC2 instance profile**. On AWS, a properly scoped workload role is preferable to the temporary file approach.

### 5.2 Key Store → Keys → New Key

| Field | Value |
|---|---|
| Key Name | AWS-Lab-Test-Token |
| Source | Storage |
| Storage | AWS-Secrets-Lab |
| Source Key | `semaphore-lab/abir/test-token` |
| Type | Login with password (`login_password`) |

The v2.19.12 UI offered SSH Key, Login with password and None. We selected Login with password with an empty login because the value is used as an Ansible Vault password. We did not need an upgrade or the newer String key type. Saving this key registers a reference; actual retrieval is proven by running the automation.

## 6. Prepare the Git-based Ansible demonstration

Reuse the existing repository on `main`, preserving `automation.yml`, `inventory.ini` and the original README. Add only the two new files; no private material belongs in the public Git repository, even encrypted real secrets.

### 6.1 Create the playbook inside the Semaphore container

From PowerShell:

```powershell
docker compose -f compose.yaml -f compose.aws-lab.yaml exec semaphore sh
```

Inside the Linux container:

```bash
mkdir -p /var/lib/semaphore/aws-vault-lab
cd /var/lib/semaphore/aws-vault-lab
ansible-vault --version

cat > aws-vault-test.yml <<'PLAYBOOK'
---
- name: AWS Secrets Manager Integration Test
  hosts: localhost
  connection: local
  gather_facts: false

  vars_files:
    - vault.yml

  tasks:
    - name: Validate decrypted variable
      ansible.builtin.assert:
        that:
          - lab_validation_marker == 'aws-vault-demo-ok'
      no_log: true

    - name: Confirm successful integration
      ansible.builtin.debug:
        msg: "SUCCESS: Ansible Vault decryption verified."
PLAYBOOK
```

The assertion uses a synthetic validation marker, and `no_log: true` suppresses the assertion details. The following debug task prints only a generic success message.

### 6.2 Encrypt the dummy data with Ansible Vault

Inside the container:

```bash
printf '%s\n' 'lab_validation_marker: aws-vault-demo-ok' > vault.yml
ansible-vault encrypt vault.yml
head -n 1 vault.yml
```

At the interactive password prompts, enter the same disposable password stored in the AWS secret, twice. The plaintext marker is intentionally harmless. Verify the file starts with `$ANSIBLE_VAULT;1.1;AES256`. Do not create a password file in the repository. Exit the container with `exit`.

### 6.3 Upload the files to the existing repository

From PowerShell:

```powershell
New-Item -ItemType Directory -Path .\aws-vault-demo -Force | Out-Null
docker compose -f compose.yaml -f compose.aws-lab.yaml cp semaphore:/var/lib/semaphore/aws-vault-lab/aws-vault-test.yml ./aws-vault-demo/
docker compose -f compose.yaml -f compose.aws-lab.yaml cp semaphore:/var/lib/semaphore/aws-vault-lab/vault.yml ./aws-vault-demo/
Get-Content .\aws-vault-demo\vault.yml -TotalCount 1
```

Upload only `aws-vault-test.yml` and the encrypted `vault.yml` through GitHub → Add file → Upload files and commit them to `main`. The actual screenshot showed the two files alongside the original assessment files in commit `5d8feaf` (short SHA).

```text
semaphore-assessment-demo/
├── README.md
├── SEMAPHORE_ASSESSMENT_README.md
├── automation.yml
├── inventory.ini
├── aws-vault-test.yml
└── vault.yml
```

**Important:** The public repository contains only synthetic encrypted data. Do not upload the AWS credential file, the lab password, `.env`, SSH keys or real secrets.

## 7. Create the Semaphore task template

### 7.1 Static inventory

Inventory → New Inventory:

| Field | Value |
|---|---|
| Name | AWS Vault Lab - Localhost |
| Type | Static |
| User Credentials | Public GitHub Access (type None) |

```ini
[local]
localhost ansible_connection=local
```

### 7.2 Variable group

Variable Groups → New Group → `AWS Lab Variables`. Leave extra variables and environment variables empty (`{}`); leave the Secrets tab empty. The externally managed password is bound separately, not stored as a variable-group secret.

### 7.3 Ansible template

Task Templates → New Template → Ansible Playbook:

| Field | Value |
|---|---|
| Name | AWS Secrets Manager Integration Test |
| Repository | Semaphore Assessment Git (`main`) |
| Path to playbook file | `aws-vault-test.yml` |
| Inventory | AWS Vault Lab - Localhost |
| Variable Groups | AWS Lab Variables |
| Vaults → + Add Vault | Select password-based vault and `AWS-Lab-Test-Token` |
| Vault ID | Default / unlabeled vault as applicable to the form |
| Runner / executor | Existing local execution configuration |

Save the template, then click Run.

## 8. Observed results and troubleshooting

| Attempt | Observed outcome | Diagnosis / action |
|---|---|---|
| AWS CLI initial login | HTTP 400 Bad Request | Administrator corrected IAM local-development sign-in access; subsequent profile login succeeded. |
| Task #15 | Failed: `Attempting to decrypt but no vault secrets found` | Repository and inventory were prepared, but Vaults section was empty; added external key to template. |
| Task #16 | Failed: `Secrets Manager: GetSecretValue` / `ExpiredTokenException` | Semaphore was now invoking AWS's native secret retrieval, but the exported temporary session token had expired. Refreshed AWS CLI login and exported a new snapshot. |
| Browser after restart | HTTP 401 Unauthorized in the New Task form | Likely stale Semaphore web session following recreation. Hard refresh / sign-in and retry. This was separate from the AWS API error. |
| **Task #17** | **Success** | Native external credential retrieval and Ansible Vault decryption validated. |

### 8.1 Credential refresh procedure

When the exported AWS credentials expire, log in again and repeat §4.2. Then force recreation of only Semaphore to reload the refreshed file and AWS SDK session:

```powershell
aws login --profile semaphore-lab --region ap-south-1
# Repeat the export block in Section 4.2.
docker compose -f compose.yaml -f compose.aws-lab.yaml up -d --no-deps --force-recreate semaphore
```

Refresh the browser and reauthenticate to Semaphore if needed. Run before the printed expiration time. No changes to the AWS secret, Git repository or playbook were necessary for this recovery.

### 8.2 Final observed execution

**Task #17** — 4 December 2026, 19:34:39–19:34:42 Dhaka time (13:34 UTC), approximately three seconds.

```text
PLAY [AWS Secrets Manager Integration Test]
TASK [Validate decrypted variable]
ok: [localhost]
TASK [Confirm successful integration]
ok: [localhost] =>
    msg: 'SUCCESS: Ansible Vault decryption verified.'
PLAY RECAP
localhost : ok=2 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0
```

| Success criterion | Result |
|---|---|
| Git repository checkout | PASS |
| Static inventory initialized | PASS |
| External AWS Vault key usable during execution | PASS |
| Encrypted file decrypted and marker validated | PASS |
| Secret not printed in the observed task log | PASS |
| No managed-state changes | PASS (`changed=0`) |
| CloudTrail event independently checked | Not yet verified |

Missing Galaxy requirements files were informational messages, not errors; the playbook had no external Galaxy dependencies.

### 8.3 Optional independent audit verification (not performed yet)

In AWS Console → CloudTrail → Event history, select Mumbai, remove the default Read-only: False filter if present, and filter Event name = `GetSecretValue`. Locate the successful request for the lab secret around 13:34 UTC and check that it has no error code. Verify identity / request context so a CLI or console request is not mistaken for Semaphore's request. Allow for event delivery delay. This requires authorized CloudTrail read access; do not change account permissions or create a trail just for this verification.

## 9. Enterprise value and limitations

**Customer-facing explanation:** Semaphore UI integrates with AWS Secrets Manager so organizations can retain centralized management of their credentials. An operator launches a Git-based task; Semaphore retrieves an authorized Vault password and Ansible decrypts protected variables at runtime. The sample demonstrates this with an externally managed dummy password and a successful validation task, without printing the password in the observed logs.

| Customer concern | Capability / implication |
|---|---|
| Credentials scattered across teams | Centralized external source and a Key Store reference |
| Secrets hardcoded in Git | Only synthetic encrypted vault data is committed in this demo |
| Manual password handling | Runtime retrieval via authorized AWS identity |
| Troubleshooting | Distinct errors for missing Vault configuration and expired AWS credentials |
| Security governance | IAM scoping, read-only connector configuration, optional CloudTrail evidence |

**Not proven in this lab:** production workload identity or automatic credential refresh; automatic secret rotation or synchronization; production-scale execution; HA; least-privilege operator role enforcement; external runner isolation; complete audit retention. The local user session was a temporary credential export and does not represent the recommended production design. A read-only connector setting is not a substitute for narrowly scoped IAM permissions. Real password rotation requires coordination with Ansible Vault rekeying, unless the consumer's rotation design handles it independently.

## 10. Cleanup and production recommendation

When testing is finished, remove the mount by recreating only Semaphore with the original Compose file, then remove the local temporary credentials file and clear the environment variable. Do not delete volumes or the original demo.

```powershell
docker compose -f compose.yaml up -d --no-deps --force-recreate semaphore
$credPath = Join-Path $env:LOCALAPPDATA "SemaphoreLab\aws-credentials"
if (Test-Path -LiteralPath $credPath) { Remove-Item -LiteralPath $credPath }
Remove-Item Env:SEMAPHORE_LAB_CREDENTIALS_FILE -ErrorAction SilentlyContinue
aws logout --profile semaphore-lab
```

The lab template and AWS key reference may remain for future authorized demonstrations; with the temporary credentials removed, the AWS-dependent template will not run until authentication is restored. Retire the dummy AWS secret with the account owner when no longer needed to avoid recurring charges. Do not remove other resources in the company account. If used again, restore the approved authentication flow first.

For an AWS-hosted production deployment, use a scoped IAM workload role (e.g., EC2 instance profile or EKS workload identity), restrict retrieval to required secrets, ensure secure logging and access control, and confirm the enterprise deployment and licensing requirements with the customer. Do not use manually exported session credentials as a permanent solution.

## 11. References

- [Semaphore UI — AWS Secrets Manager secret storage](https://semaphoreui.com/docs/user-guide/key-store/aws-secrets-manager)
- [Semaphore UI — Key Store](https://semaphoreui.com/docs/user-guide/key-store)
- [Semaphore UI — Ansible templates and Vault passwords](https://semaphoreui.com/docs/user-guide/apps/ansible)
- [AWS CLI — Login for AWS local development](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html)
- [AWS — Login credentials provider](https://docs.aws.amazon.com/sdkref/latest/guide/feature-login-credentials.html)
- [AWS CLI — export-credentials](https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html)
- [Docker Compose — Manage secrets securely](https://docs.docker.com/compose/how-tos/use-secrets/)
- [AWS Secrets Manager — Logging with CloudTrail](https://docs.aws.amazon.com/secretsmanager/latest/userguide/monitoring-cloudtrail.html)

**Next exercise:** Kubernetes ephemeral task executors on an authorized cloud Kubernetes environment. Confirm sandbox, permissions and budget before provisioning billable EKS resources.
