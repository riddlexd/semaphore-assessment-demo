# From AWS Secrets Manager to Ansible Vault: A hands-on guide with Semaphore UI

*How to retrieve an externally managed Vault password at runtime and validate encrypted Ansible data through a Git-based automation task.*

**Abir Ebna Harun — Enterprise Presales Manager, Semaphore UI**

Enterprise automation teams often already have a central system for managing credentials. When they introduce an automation platform, they should not have to copy those credentials into every repository, job or configuration file.

Semaphore UI Enterprise introduced native AWS Secrets Manager integration in [version 2.18](https://semaphoreui.com/releases/semaphore-v2_18). This gives teams a way to reference credentials managed in AWS through the Semaphore Key Store. This builds on the principle of [keeping secrets out of Git](https://semaphoreui.com/blog/why-storing-secrets-in-git-is-risky). In this walkthrough, we put that capability to the test: retrieve an Ansible Vault password from AWS Secrets Manager and use it to decrypt an encrypted variables file during a Semaphore task.

This is a hands-on, non-production proof of concept validated on Semaphore UI **v2.19.12** using Docker Compose, AWS CLI v2 and Ansible. The examples below use disposable data and generic names.

## How the integration works

AWS Secrets Manager holds the Ansible Vault password. Git holds the playbook and its encrypted test file, but not the password. At execution time, Semaphore resolves the Key Store reference through its AWS connector and supplies the password to Ansible. Ansible, rather than AWS Secrets Manager, decrypts the Vault file.

![Runtime credential flow](aws-secrets-manager-architecture.png)
**Figure 1.** Runtime credential flow. AWS credentials authenticate Semaphore's connector; the retrieved Vault password unlocks the encrypted file. These are two distinct credentials.

Unlike an Ansible playbook that calls the [AWS Secrets Manager lookup plugin](https://docs.ansible.com/projects/ansible/latest/collections/amazon/aws/secretsmanager_secret_lookup.html), this example uses Semaphore's native integration before Ansible needs to decrypt its variables. The playbook contains no AWS-specific lookup code.

## Prerequisites

- A working Semaphore UI Enterprise instance with an Ansible execution environment. This lab uses the Compose service name `semaphore` and runs Ansible locally inside the container.
- Docker Desktop/Compose and PowerShell on Windows for the local authentication example. Use a current AWS CLI v2 supporting `aws login`, or an approved equivalent authentication method.
- An authorized AWS sandbox identity, a Secrets Manager secret and permission to read that specific secret. For a customer-managed KMS key, additional `kms:Decrypt` authorization may be required. See [AWS GetSecretValue permissions](https://docs.aws.amazon.com/secretsmanager/latest/apireference/API_GetSecretValue.html).
- An accessible Git repository and a disposable password. Never put genuine credentials, plaintext or encrypted customer secrets, into a public example repository.

The lab uses the Mumbai AWS region (`ap-south-1`). Change the region consistently if your secret is elsewhere.

## 1. Prepare the secret in AWS

In AWS Secrets Manager, create a disposable secret using the **Other type of secret** option. In plaintext mode, enter a JSON object with an empty login and a password. Replace the placeholder interactively with a fresh, random lab-only password.

```json
{
  "login": "",
  "password": "REPLACE_WITH_A_RANDOM_LAB_PASSWORD"
}
```

Name the secret `semaphore-demo/ansible-vault`. Use the AWS-managed Secrets Manager encryption key for this lab and leave rotation disabled. Secret creation and the authorization to read the existing secret may be handled by different identities.

Sign in using your approved AWS identity and verify access without printing the secret value:

```powershell
aws login --profile semaphore-demo --region ap-south-1
aws secretsmanager get-secret-value `
  --secret-id semaphore-demo/ansible-vault `
  --region ap-south-1 --profile semaphore-demo `
  --query Name --output text
```

The expected output is the secret name. A successful CLI request confirms that the host identity can retrieve the secret, not yet that Semaphore can retrieve it. For details on browser-based authentication, see [AWS CLI local-development sign-in](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html). If access is denied, consult your AWS administrator rather than granting broader permissions or creating long-lived keys.

## 2. Make AWS authentication available to Semaphore

A container does not automatically inherit the host's authenticated AWS CLI session. In our Windows lab, we exported the temporary credentials to a file outside Git, then mounted it as a read-only Compose secret. This is a local testing workaround, not a recommended permanent production configuration.

For an AWS-hosted deployment, prefer an approved workload IAM role with access to only the required secrets; see [Semaphore's AWS storage guide](https://semaphoreui.com/docs/user-guide/key-store/aws-secrets-manager).

In a private PowerShell session, from the directory containing the existing Compose file, export the credentials without printing their values:

```powershell
$creds = aws configure export-credentials `
  --profile semaphore-demo --format process | ConvertFrom-Json
if ($LASTEXITCODE -ne 0 -or -not $creds.SessionToken) {
    throw "Temporary AWS credentials unavailable"
}
$dir = Join-Path $env:LOCALAPPDATA "SemaphoreDemo"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$path = Join-Path $dir "aws-credentials"
@(
    "[default]"
    "aws_access_key_id=$($creds.AccessKeyId)"
    "aws_secret_access_key=$($creds.SecretAccessKey)"
    "aws_session_token=$($creds.SessionToken)"
) | Set-Content -LiteralPath $path -Encoding ascii
$env:SEMAPHORE_DEMO_CREDENTIALS = $path.Replace('\','/')
Write-Host "Credentials expire at: $($creds.Expiration)"
Remove-Variable creds
```

The exported file contains sensitive values. Ensure OS-level access is restricted to the authorized user and required container process, exclude it from backups or shared folders, and never print or commit it. This snapshot does not automatically refresh when the CLI session refreshes. See [AWS CLI export-credentials](https://docs.aws.amazon.com/cli/latest/reference/configure/export-credentials.html).

Create a Compose override named `compose.aws-demo.yaml` alongside the existing `compose.yaml`. The original Compose file, volumes, licence and other services remain unchanged.

```yaml
services:
  semaphore:
    environment:
      AWS_SHARED_CREDENTIALS_FILE: /run/secrets/aws_demo_credentials
      AWS_PROFILE: default
      AWS_REGION: ap-south-1
      AWS_DEFAULT_REGION: ap-south-1
    secrets:
      - aws_demo_credentials

secrets:
  aws_demo_credentials:
    file: ${SEMAPHORE_DEMO_CREDENTIALS}
```

Validate the combined configuration, recreate only Semaphore in the lab and verify file readability:

```powershell
docker compose -f compose.yaml -f compose.aws-demo.yaml config --quiet
docker compose -f compose.yaml -f compose.aws-demo.yaml up -d --no-deps semaphore
docker compose -f compose.yaml -f compose.aws-demo.yaml `
  exec -T semaphore sh -c 'test -r /run/secrets/aws_demo_credentials && echo ready'
```

The output `ready` checks file access, not token validity. Compose secrets mount files into the container; the host source file still needs protection. See [Docker Compose secrets](https://docs.docker.com/compose/how-tos/use-secrets/).

## 3. Connect the native AWS secret storage

In your Semaphore project, open **Key Store → Storages → New Storage** and choose AWS Secrets Manager. Configure the storage as follows:

| Setting | Lab value |
|---|---|
| Name | AWS Demo Secrets |
| Region | ap-south-1 |
| Endpoint URL | Leave empty |
| Use IAM Role / Instance Profile | Enabled |
| Read only | Enabled |
| Sync keys | Disabled |

The IAM Role / Instance Profile option selects the AWS ambient credential chain. In this local example it uses the mounted shared credentials file; no EC2 instance profile is attached. Read-only mode is appropriate because this task only retrieves the secret.

Now open **Key Store → Keys → New Key** and configure a credential reference.

| Setting | Lab value |
|---|---|
| Key name | AWS Demo Vault Password |
| Source | Storage |
| Storage | AWS Demo Secrets |
| Source Key | semaphore-demo/ansible-vault |
| Type | Login with password |

Ansible Vault consumes the password credential type, with an empty login, as explained in the [Key Store documentation](https://semaphoreui.com/docs/user-guide/key-store). The AWS secret contains the corresponding JSON object; the Key Store entry points to its source. No Vault password is manually entered into Semaphore.

## 4. Prepare the Git-managed Ansible files

Create two files in a clean demonstration repository. The first is `aws-vault-test.yml`:

```yaml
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
```

The second file holds a harmless validation marker. In a shell where Ansible Vault is installed (for example, inside the lab container), create and encrypt it:

```bash
printf '%s\n' 'lab_validation_marker: aws-vault-demo-ok' > vault.yml
ansible-vault encrypt vault.yml
head -n 1 vault.yml
```

When prompted, enter the same disposable password stored in AWS Secrets Manager and confirm it. The first line should be an Ansible Vault header, such as `$ANSIBLE_VAULT;1.1;AES256`. If you created the files inside the container, copy them to your local repository using `docker compose cp` before committing. Commit only the playbook and the encrypted dummy file to your example repository. Do not include the password, the credential export, or any real secrets.

The assert task checks the decrypted marker without printing it. The debug task reports a generic success message. See [Ansible Vault documentation](https://docs.ansible.com/ansible/latest/vault_guide/index.html) for other encryption and key-management options.

## 5. Run the automation in Semaphore UI

Register the repository in Semaphore and set its branch (for example, `main`). Add a static inventory named **AWS Vault Demo — Localhost**:

```ini
[local]
localhost ansible_connection=local
```

Use a None credential for this local inventory if the UI requires one; the playbook does not authenticate to a remote host. Create an empty variable group if required by your version.

Navigate to **Task Templates → New Template → Ansible Playbook** and configure:

| Setting | Lab value |
|---|---|
| Name | AWS Secrets Manager Integration Test |
| Repository | Your demonstration repository |
| Playbook path | aws-vault-test.yml |
| Inventory | AWS Vault Demo — Localhost |
| Variable group | Empty / no secret variables |
| Vaults → Add Vault | AWS Demo Vault Password |
| Vault ID | Default / unlabeled password |

Under Vaults, explicitly attach the Key Store credential created in step 3. This is essential: the reference must be bound to the Ansible task. Save the template and run it. See [Semaphore Ansible task templates](https://semaphoreui.com/docs/user-guide/apps/ansible).

## 6. What happened in our test

On 4 December 2026, we ran the integration on Semaphore UI v2.19.12. The final task (run #17) finished successfully. The following is a concise extract of the observed output, with irrelevant log lines omitted:

```text
PLAY [AWS Secrets Manager Integration Test]
TASK [Validate decrypted variable]
ok: [localhost]
TASK [Confirm successful integration]
ok: [localhost] =>
    msg: 'SUCCESS: Ansible Vault decryption verified.'
PLAY RECAP
localhost : ok=2 changed=0 unreachable=0 failed=0
```

The assertion passed, showing that the encrypted variables file was successfully unlocked using the externally referenced password. The task made no managed-state changes. The password did not appear in the observed task output.

The integration was validated through runtime execution, not just by saving a connector configuration. We did not independently verify the CloudTrail event or test secret synchronization, rotation, production workload identity, or a remote runner.

## 7. Troubleshooting: distinguish configuration from authentication

Our first two task attempts failed in different ways. These errors are useful for identifying which stage of the integration needs attention.

| Observed symptom | Likely cause and resolution |
|---|---|
| AWS CLI browser sign-in returns HTTP 400 | In our lab the AWS administrator corrected local-development sign-in permissions. Check identity access; do not bypass sign-in controls. |
| Attempting to decrypt but no vault secrets found | The template had no Vault credential attached. Add the external login/password key in the Vaults section. |
| GetSecretValue: ExpiredTokenException | The exported AWS session credentials had expired. Sign in again, repeat the export in step 2 and recreate Semaphore with the same Compose override. |
| HTTP 401 in the Semaphore UI after recreation | Possible stale application session. Refresh or sign in again; distinguish this from AWS API authentication errors. |

To reload a refreshed credential snapshot after repeating the export:

```powershell
docker compose -f compose.yaml -f compose.aws-demo.yaml `
  up -d --no-deps --force-recreate semaphore
```

The successful retry required no change to the playbook or encrypted test file. On production infrastructure, use a managed identity with automatic credential renewal rather than this manual update cycle.

## 8. Moving from a lab to enterprise deployment

This integration pattern allows organizations already using AWS Secrets Manager to keep their credential source in AWS while orchestrating Ansible through Semaphore.

- **Use workload identity.** Prefer a scoped IAM role or equivalent supported workload identity over manually exported session credentials. Confirm the supported provider for your deployment.
- **Apply least privilege.** Limit `secretsmanager:GetSecretValue` to the intended secret ARN, with KMS permissions only when applicable. Read-only configuration in the UI does not replace IAM enforcement.
- **Protect runtime and logs.** Ansible must handle the decrypted data during execution. Use `no_log` where appropriate, restrict execution and log access, and review actual output; do not assume all sensitive values are automatically masked.
- **Audit retrieval.** AWS generates a CloudTrail record for GetSecretValue. Review the event, identity, secret resource and timing to corroborate retrieval. See [AWS CloudTrail logging for Secrets Manager](https://docs.aws.amazon.com/secretsmanager/latest/userguide/monitoring-cloudtrail.html). This is a recommended additional validation, not a result verified in our lab.
- **Coordinate rotation.** Changing the Ansible Vault password in AWS alone does not re-encrypt existing Vault files. Coordinate the new password with Ansible Vault rekeying and test the rollout.

When the disposable test ends, recreate the service using only the original Compose configuration to remove the mount, then delete the exported credentials file, clear its environment variable and log out of the demo CLI profile. Ask the resource owner to retire the demo secret when it is no longer needed. Keep the existing persistent volumes intact.

## Conclusion

The test illustrates how Semaphore UI Enterprise can integrate an existing AWS secret source with a Git-based Ansible workflow. The Vault password is managed in AWS, the repository contains only automation code and encrypted dummy data, and the task verifies that Ansible can decrypt that data at runtime.

For platform engineering and DevSecOps teams evaluating centralized automation, this is a practical starting point for validating native secret retrieval before introducing live infrastructure or sensitive data.

Explore the [Semaphore UI AWS Secrets Manager integration](https://semaphoreui.com/docs/user-guide/key-store/aws-secrets-manager) and [Enterprise capabilities](https://semaphoreui.com/enterprise).

