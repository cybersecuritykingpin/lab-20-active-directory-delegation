# Lab 20 — Build an Active Directory OU structure

Deploy a fresh Active Directory forest in your own Azure subscription. Then use Active Directory Users and Computers to build an organizational unit (OU) hierarchy for a fictional company. A PowerShell script checks the hierarchy you create.

## 1. Deploy Active Directory

You need an Azure subscription with permission to manage a resource group, Windows VM, networking resources, and VM Run Command. Install Terraform 1.7 or later and Azure CLI locally. You'll also need a Remote Desktop client and your current public IPv4 address.

Run these commands locally from the repository root.

```sh
az login
terraform init
terraform apply
```

Enter your Azure subscription ID and your public IPv4 address with a `/32` suffix. Review and approve the plan. Terraform creates one Windows Server 2022 VM, restricts inbound RDP to that address, and runs the PowerShell script that installs AD DS and DNS and creates the `corp.example.test` forest. Azure charges apply while the lab resources exist.

After a successful apply, restart the server once to finish promotion.

```sh
az vm restart --ids "$(terraform output -raw vm_id)"
terraform output -raw rdp_address
terraform output -raw domain_admin_password
```

Connect to the displayed IP as `LAB20\Administrator` using the generated password. If you applied the update to a VM that was promoted with the earlier, manual version of the lab, use the domain administrator password you previously set.

Run the password command in a private terminal. The generated passwords are stored in Terraform state. Keep state, saved plans, and passwords private, and keep the state until teardown is complete.

## 2. Create the OU hierarchy

Microsoft recommends designing OUs around administrative delegation first, then using the hierarchy to scope Group Policy. This lab uses separate branches for user accounts, workstations, and servers. The Pilot OU provides a place to apply a policy to test workstations before wider rollout. Leave the built-in **Users**, **Computers**, and **Domain Controllers** locations in place. [Microsoft Learn OU design guidance](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/Creating-an-Organizational-Unit-Design) · [Microsoft Learn guidance for default containers and OUs](https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/plan/delegating-administration-of-default-containers-and-ous)

Create the eight OUs shown here.

```text
corp.example.test
└── Second Instance
    ├── Users
    │   ├── Employees
    │   ├── Support
    │   └── Privileged
    ├── Workstations
    │   └── Pilot
    └── Servers
```

1. Press **Windows + R**, enter `dsa.msc`, and expand **corp.example.test**.
2. Right-click **corp.example.test**, select **New → Organizational Unit**, and enter **Second Instance**. Leave **Protect container from accidental deletion** checked and click **OK**.
3. Right-click **Second Instance** and repeat those steps to create **Users**, **Workstations**, and **Servers** directly underneath it.
4. Under your new **Users** OU inside **Second Instance**, create **Employees**, **Support**, and **Privileged**. Under **Workstations**, create **Pilot**. Keep accidental deletion protection enabled on each OU.

## 3. Verify your work

Open **Windows PowerShell** on the VM and run the verifier installed during deployment.

```powershell
powershell.exe -NoProfile -File C:\Lab20\Test-OrganizationalUnits.ps1
```

The verifier reads Active Directory and reports `PASS` or `FAIL` for every required OU. It checks the full parent path and accidental deletion protection. For example, a **Pilot** OU directly under **Second Instance** fails because it belongs under **Workstations**. A successful run ends with `PASS  All 8 OUs are correctly placed and protected.`

If an OU is in the wrong place, check the path printed by the verifier and correct it in Active Directory Users and Computers. To inspect deletion protection on an existing OU, turn on **View → Advanced Features** and open **Properties → Object** for that OU. Rerun the verifier after making corrections.

## Optional extension — Help-desk delegation

Once the OU check passes, copy [Invoke-Lab.ps1](scripts/Invoke-Lab.ps1) to `C:\Lab20` on the VM using Remote Desktop clipboard or folder redirection. In an elevated Windows PowerShell window, run these actions in order.

```powershell
Set-Location C:\Lab20
.\Invoke-Lab.ps1 -Action Seed
.\Invoke-Lab.ps1 -Action Baseline
.\Invoke-Lab.ps1 -Action Grant
.\Invoke-Lab.ps1 -Action Verify
.\Invoke-Lab.ps1 -Action Revoke
.\Invoke-Lab.ps1 -Action Baseline
```

`Seed` adds fictional accounts and a workstation GPO to your existing OU hierarchy. `Grant` allows the test help-desk group to reset employee passwords in **Employees**. `Verify` checks that an employee's password can be reset and that two accounts outside that OU, including a disabled Domain Admin fixture, are still denied. It also checks that the workstation GPO reaches **Workstations** and **Pilot**. `Revoke` removes the delegation so that the final baseline check returns to denial.

## 4. Tear down

Run the following from your local repo. Record the resource group name and enter the same Terraform inputs you used for deployment when prompted.

```sh
terraform output -raw resource_group_name
terraform destroy
az group exists --name YOUR_LAB_RESOURCE_GROUP --subscription YOUR_SUBSCRIPTION_ID
```

The last command should return `false`. Once teardown is confirmed, remove local state backups and any saved plans or password copies.

## Troubleshooting

- **Forest setup fails during apply.** Check the `initialize-forest` Managed Run Command result on the VM. For command-line diagnostics, run `az vm run-command show --resource-group YOUR_LAB_RESOURCE_GROUP --vm-name lab20-dc --name initialize-forest --expand instanceView --subscription YOUR_SUBSCRIPTION_ID`.
- **RDP times out.** Confirm the VM is running and that your current public IP matches the one you entered. Apply again with your updated `/32` address if it changed.
- **The directory is unavailable after restart.** Wait for Active Directory Domain Services and Active Directory Web Services to start, then reconnect as `LAB20\Administrator` and try again.
- **Terraform reports a VM size restriction.** Try a size or region available to your subscription with `-var 'vm_size=YOUR_SIZE'` or `-var 'location=YOUR_REGION'`. Use the same values at teardown.

To check the Terraform configuration locally, run `terraform fmt -check -recursive`, `terraform validate`, and `terraform test` after `terraform init`.

## License

[MIT](LICENSE)
