#Requires -Version 5.1
#Requires -RunAsAdministrator

param(
    [Parameter(Mandatory)]
    [string]$DomainAdministratorPassword,
    [Parameter(Mandatory)]
    [string]$RestoreModePassword,
    [Parameter(Mandatory)]
    [string]$VerifierBase64
)

$ErrorActionPreference = 'Stop'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
$domainName = 'corp.example.test'
$isLabDomainController = $computer.Domain -eq $domainName -and $computer.DomainRole -eq 5

if ($computer.Name -ne 'LAB20-DC' -or
    (-not $isLabDomainController -and ($computer.PartOfDomain -or $computer.DomainRole -ne 2))) {
    throw 'This bootstrap only runs on the standalone LAB20-DC or its promoted lab domain controller.'
}

New-Item -ItemType Directory -Path 'C:\Lab20' -Force | Out-Null
[System.IO.File]::WriteAllBytes(
    'C:\Lab20\Test-OrganizationalUnits.ps1',
    [System.Convert]::FromBase64String($VerifierBase64)
)

if ($isLabDomainController) {
    Write-Output 'The lab forest already exists. The OU verifier was refreshed.'
    return
}

$administrator = Get-LocalUser | Where-Object { $_.SID.Value.EndsWith('-500') }
$administratorPassword = ConvertTo-SecureString $DomainAdministratorPassword -AsPlainText -Force
$restorePassword = ConvertTo-SecureString $RestoreModePassword -AsPlainText -Force

Set-LocalUser -SID $administrator.SID -Password $administratorPassword
Enable-LocalUser -SID $administrator.SID

$features = Install-WindowsFeature -Name AD-Domain-Services, GPMC -IncludeManagementTools
if (-not $features.Success) {
    throw 'AD DS or Group Policy Management failed to install.'
}

Install-ADDSForest -DomainName $domainName -DomainNetbiosName 'LAB20' `
    -InstallDns -CreateDnsDelegation:$false -SafeModeAdministratorPassword $restorePassword `
    -NoRebootOnCompletion -Force | Out-Null

Write-Output 'The lab forest was installed. Restart the VM to complete promotion.'
