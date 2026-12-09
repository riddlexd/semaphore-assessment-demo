# How to use AWS Secrets Manager with Ansible Vault in Semaphore UI

*Manage your Ansible Vault password in AWS and retrieve it at runtime through the Semaphore UI Key Store.*

**Abir Ebna Harun — Enterprise Presales Manager, Semaphore UI**

If your organization already manages credentials in AWS Secrets Manager, you can use those credentials in Semaphore UI without manually copying the Ansible Vault password into your automation repository or task configuration.

Semaphore UI Enterprise supports a [native AWS Secrets Manager integration](https://semaphoreui.com/docs/user-guide/key-store/aws-secrets-manager) through the Key Store. This guide shows you how to configure an external secret reference, attach it to an Ansible task template and verify that Ansible can decrypt an encrypted variables file at runtime.

By the end, you will have a working task that retrieves its Vault password from AWS Secrets Manager, validates an encrypted sample variable and reports a successful result. The example uses disposable data and runs on localhost, so you can follow it in a sandbox without modifying managed infrastructure.

## How the integration works

AWS Secrets Manager holds the Ansible Vault password. Your Git repository holds the playbook and its encrypted example file, but not the password. At execution time, Semaphore resolves the Key Store reference through its AWS connector and supplies the password to Ansible. Ansible, rather than AWS Secrets Manager, decrypts the Vault file.

![Runtime credential flow](aws-secrets-manager-architecture.png)
**Figure 1.** Runtime credential flow. AWS credentials authenticate Semaphore's connector; the retrieved Vault password unlocks the encrypted file. These are two distinct credentials.

Unlike an Ansible playbook that calls the [AWS Secrets Manager lookup plugin](https://docs.ansible.com/projects/ansible/latest/collections/amazon/aws/secretsmanager_secret_lookup.html), this example uses Semaphore's native integration before Ansible needs to decrypt its variables. The playbook contains no AWS-specific lookup code.

## Prerequisites

- A working Semaphore UI Enterprise instance with an Ansible execution environment. The examples use Semaphore UI v2.19.12 or a compatible later version.
- An AWS workload identity for an AWS-hosted deployment, or Docker Desktop/Compose, PowerShell on Windows and a current AWS CLI v2 supporting `aws login` for the optional local sandbox example.
- An authorized AWS sandbox identity, a Secrets Manager secret and permission to read that specific secret. For a customer-managed KMS key, additional `kms:Decrypt` authorization may be required. See [AWS GetSecretValue permissions](https://docs.aws.amazon.com/secretsmanager/latest/apireference/API_GetSecretValue.html).
- An accessible Git repository and a disposable password. Never put genuine credentials, plaintext or encrypted customer secrets, into a public example repository.

The examples use AWS Asia Pacific (Mumbai), `ap-south-1`. Replace it consistently with the region of your secret if necessary.

## 1. Prepare the secret in AWS

In AWS Secrets Manager, create a disposable secret using the **Other type of secret** option. In plaintext mode, enter a JSON object with an empty login and a password. Replace the placeholder interactively with a fresh, random lab-only password.

```json
{
  "login": "",
  "password": "REPLACE_WITH_A_RANDOM_LAB_PASSWORD"
}
```

Name the secret `semaphore-demo/ansible-vault`. For this disposable example, use the AWS-managed Secrets Manager encryption key and leave automatic rotation disabled. Secret creation and the authorization to read the existing secret may be handled by different identities.

For an optional local CLI access check, sign in using an approved AWS identity and retrieve only the secret name. If you already use an authenticated CLI profile, skip the login command and substitute that profile:

```powershell
aws login --profile semaphore-demo --region ap-south-1
aws secretsmanager get-secret-value `
  --secret-id semaphore-demo/ansible-vault `
  --region ap-south-1 --profile semaphore-demo `
  --query Name --output text
```

The expected output is the secret name. A successful CLI request confirms that the host identity can retrieve the secret, not yet that Semaphore can retrieve it. For details on browser-based authentication, see [AWS CLI local-development sign-in](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html). If access is denied, consult your AWS administrator rather than granting broader permissions or creating long-lived keys.

## 2. Configure authentication for Semaphore

Choose the authentication method appropriate to your deployment.

**Option A — AWS-hosted deployment (recommended).** Configure a supported IAM workload role, such as an EC2 instance profile or ECS task role, for the Semaphore server. Grant that identity permission to retrieve the specific AWS secret, and configure the Key Store connector to use the ambient AWS credential chain. See [Semaphore's AWS storage guide](https://semaphoreui.com/docs/user-guide/key-store/aws-secrets-manager). If the role is already available to Semaphore, continue directly to step 3.

**Option B — Local Docker sandbox.** If you are evaluating the integration on Windows with Docker Compose, the container cannot automatically inherit your host's AWS CLI session. You can mount a short-lived credential snapshot for a temporary sandbox evaluation. Do not use this method as a permanent production configuration.

From the directory containing your existing Compose file (with a service named `semaphore`), run the following in a private PowerShell session to export the credentials without printing their values:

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

Create a Compose override named `compose.aws-demo.yaml` alongside the existing `compose.yaml`. Keep the original Compose file and persistent volumes intact.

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

Validate the combined configuration, recreate only the Semaphore service in your sandbox and verify file readability:

```powershell
docker compose -f compose.yaml -f compose.aws-demo.yaml config --quiet
docker compose -f compose.yaml -f compose.aws-demo.yaml up -d --no-deps semaphore
docker compose -f compose.yaml -f compose.aws-demo.yaml `
  exec -T semaphore sh -c 'test -r /run/secrets/aws_demo_credentials && echo ready'
```

The output `ready` checks file access, not token validity. Compose secrets mount files into the container; the host source file still needs protection. See [Docker Compose secrets](https://docs.docker.com/compose/how-tos/use-secrets/).

## 3. Connect the native AWS secret storage

In your Semaphore project, open **Key Store → Storages → New Storage** and choose AWS Secrets Manager. Configure the storage as follows:

| Setting | Example value |
|---|---|
| Name | AWS Demo Secrets |
| Region | ap-south-1 |
| Endpoint URL | Leave empty |
| Use IAM Role / Instance Profile | Enabled |
| Read only | Enabled |
| Sync keys | Disabled |

The IAM Role / Instance Profile option selects the AWS ambient credential chain. Depending on the authentication method selected in step 2, this uses the configured workload role or the temporary shared credentials file. Read-only mode is appropriate because this task only retrieves the secret.

Now open **Key Store → Keys → New Key** and configure a credential reference.

| Setting | Example value |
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

The second file holds a harmless validation marker. In a shell where Ansible Vault is installed (for example, inside your Semaphore container), create and encrypt it:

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

| Setting | Example value |
|---|---|
| Name | AWS Secrets Manager Integration Test |
| Repository | Your demonstration repository |
| Playbook path | aws-vault-test.yml |
| Inventory | AWS Vault Demo — Localhost |
| Variable group | Empty / no secret variables |
| Vaults → Add Vault | AWS Demo Vault Password |
| Vault ID | Default / unlabeled password |

Under Vaults, explicitly attach the Key Store credential created in step 3. This is essential: the reference must be bound to the Ansible task. Save the template and run it. See [Semaphore Ansible task templates](https://semaphoreui.com/docs/user-guide/apps/ansible).

## 6. Verify successful execution

Launch the task and open its execution log. When the external Vault password is retrieved and the encrypted file is decrypted successfully, you should see output similar to the following:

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

A successful assertion confirms that Ansible unlocked the encrypted variables file using the password referenced by the task. The expected recap is two successful tasks, zero changes and zero failures. The validation marker and Vault password should not appear in the example task output.

For an additional audit check, you can corroborate the retrieval by locating the corresponding successful `GetSecretValue` event in AWS CloudTrail.

## 7. Troubleshooting: distinguish configuration from authentication

If the task does not complete successfully, use the following checks to distinguish AWS authentication problems from Key Store or template configuration issues.

| Error or symptom | What to check |
|---|---|
| AWS CLI browser sign-in returns HTTP 400 | Verify that your AWS identity is permitted to use local-development sign-in. Contact your AWS administrator if access is denied. |
| Attempting to decrypt but no vault secrets found | Check that the external login/password credential is attached in the template’s Vaults section. |
| GetSecretValue: ExpiredTokenException | For the local sandbox option, the temporary credential snapshot may have expired. Sign in again, repeat the export and recreate Semaphore with the same Compose override. |
| AccessDeniedException from AWS Secrets Manager | Check the secret name or ARN, region, workload identity, IAM policy and applicable KMS permissions. Do not broaden access unnecessarily. |
| Vault decryption failed | Confirm that the AWS secret contains the password used when encrypting vault.yml and that the key is configured as Login with password. |

To reload a refreshed credential snapshot after repeating the export:

```powershell
docker compose -f compose.yaml -f compose.aws-demo.yaml `
  up -d --no-deps --force-recreate semaphore
```

If the only problem is an expired AWS session, there should be no need to change your playbook or encrypted file. For production, prefer a workload identity with managed credential renewal.

## 8. Recommended practices for production

This integration pattern allows organizations already using AWS Secrets Manager to keep their credential source in AWS while orchestrating Ansible through Semaphore.

- **Use workload identity.** Prefer a scoped IAM role or equivalent supported workload identity over manually exported session credentials. Confirm the supported provider for your deployment.
- **Apply least privilege.** Limit `secretsmanager:GetSecretValue` to the intended secret ARN, with KMS permissions only when applicable. Read-only configuration in the UI does not replace IAM enforcement.
- **Protect runtime and logs.** Ansible must handle the decrypted data during execution. Use `no_log` where appropriate, restrict execution and log access, and review actual output; do not assume all sensitive values are automatically masked.
- **Audit retrieval.** AWS generates a CloudTrail record for GetSecretValue. Review the event, identity, secret resource and timing to corroborate retrieval. See [AWS CloudTrail logging for Secrets Manager](https://docs.aws.amazon.com/secretsmanager/latest/userguide/monitoring-cloudtrail.html). Use the event to corroborate an authorized retrieval without exposing the secret value.
- **Coordinate rotation.** Changing the Ansible Vault password in AWS alone does not re-encrypt existing Vault files. Coordinate the new password with Ansible Vault rekeying and test the rollout.

## Clean up the example

If you used the local Docker sandbox option, remove the temporary credential mount by recreating the Semaphore service with your original Compose configuration. Then delete the exported file, clear the environment variable and sign out of the demo CLI profile. Keep your original persistent volumes intact.

Ask your AWS resource owner to retire the disposable secret when it is no longer needed. Retire or disable the example task and credential reference when appropriate; the task will no longer run after access to the secret is removed.

## Conclusion

With Semaphore UI Enterprise, you can use AWS Secrets Manager as the source of an Ansible Vault password and reference it directly from a task template. Your repository contains only the playbook and encrypted sample data, while Semaphore retrieves the credential when the task needs it.

This approach helps platform engineering and DevSecOps teams extend existing AWS credential management into centralized automation without embedding AWS-specific lookup code in each playbook.

Explore the [Semaphore UI AWS Secrets Manager integration](https://semaphoreui.com/docs/user-guide/key-store/aws-secrets-manager) and [Enterprise capabilities](https://semaphoreui.com/enterprise).

