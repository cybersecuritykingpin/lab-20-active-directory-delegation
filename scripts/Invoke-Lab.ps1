#Requires -Version 5.1
#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy

param(
    [Parameter(Mandatory)]
    [ValidateSet('Seed', 'Baseline', 'Grant', 'Verify', 'Revoke')]
    [string]$Action
)

$ErrorActionPreference = 'Stop'
$expectedDomain = 'corp.example.test'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if ($computer.Name -ne 'LAB20-DC' -or $computer.Domain -ne $expectedDomain -or $computer.DomainRole -ne 5) {
    throw 'Run this script on the lab domain controller after forest promotion.'
}

$domain = Get-ADDomain -Identity $expectedDomain
$root = "OU=Second Instance,$($domain.DistinguishedName)"
$users = "OU=Users,$root"
$employees = "OU=Employees,$users"
$privileged = "OU=Privileged,$users"
$support = "OU=Support,$users"
$workstations = "OU=Workstations,$root"
$pilot = "OU=Pilot,$workstations"
$servers = "OU=Servers,$root"
$helpDeskGroup = 'Lab20 Help Desk'
$gpoName = 'Lab20 Workstation Baseline'

function Initialize-Fixtures {
    & "$PSScriptRoot\Test-OrganizationalUnits.ps1"

    $fixtures = @(
        @{ Name = 'lab-employee'; Path = $employees }
        @{ Name = 'lab-outside'; Path = $users }
        @{ Name = 'lab-privileged'; Path = $privileged }
        @{ Name = 'lab-helpdesk'; Path = $support }
    )

    foreach ($fixture in $fixtures) {
        $name = $fixture.Name
        $account = Get-ADUser -LDAPFilter "(sAMAccountName=$name)"
        if (-not $account) {
            New-ADUser -Name $name -SamAccountName $name -Path $fixture.Path -Enabled:$false
        } elseif ($account.DistinguishedName -ne "CN=$name,$($fixture.Path)") {
            throw "The fixture $name already exists outside its expected OU."
        }
    }

    if (-not (Get-ADGroup -LDAPFilter "(sAMAccountName=$helpDeskGroup)")) {
        New-ADGroup -Name $helpDeskGroup -SamAccountName $helpDeskGroup `
            -GroupScope Global -GroupCategory Security -Path $support
    }

    if (-not (Get-ADGroupMember $helpDeskGroup | Where-Object SamAccountName -eq 'lab-helpdesk')) {
        Add-ADGroupMember $helpDeskGroup -Members 'lab-helpdesk'
    }

    # RID 512 identifies Domain Admins even if the localized group name varies.
    $domainAdmins = "$($domain.DomainSID.Value)-512"
    if (-not (Get-ADGroupMember $domainAdmins | Where-Object SamAccountName -eq 'lab-privileged')) {
        Add-ADGroupMember $domainAdmins -Members 'lab-privileged'
    }

    if (-not (Get-GPO -All | Where-Object DisplayName -eq $gpoName)) {
        New-GPO -Name $gpoName | Out-Null
    }

    Set-GPRegistryValue -Name $gpoName -Key 'HKLM\Software\Policies\SecondInstance\Lab20' `
        -ValueName 'WorkstationBaseline' -Type DWord -Value 1 | Out-Null

    $link = (Get-GPInheritance -Target $workstations).GpoLinks | Where-Object DisplayName -eq $gpoName
    if ($link) {
        Set-GPLink -Name $gpoName -Target $workstations -LinkEnabled Yes | Out-Null
    } else {
        New-GPLink -Name $gpoName -Target $workstations -LinkEnabled Yes | Out-Null
    }

    Write-Output 'PASS: Fictional accounts, groups, and the workstation GPO are ready.'
}

function Set-HelpDeskDelegation {
    param([bool]$Grant)

    $group = Get-ADGroup -Identity $helpDeskGroup
    $ouPath = "AD:\$employees"
    $acl = Get-Acl -Path $ouPath

    $resetPassword = [guid]'00299570-246d-11d0-a768-00aa006e0529'
    $userClass = [guid]'bf967aba-0de6-11d0-a285-00aa003049e2'
    $rule = [System.DirectoryServices.ActiveDirectoryAccessRule]::new(
        $group.SID,
        [System.DirectoryServices.ActiveDirectoryRights]::ExtendedRight,
        [System.Security.AccessControl.AccessControlType]::Allow,
        $resetPassword,
        [System.DirectoryServices.ActiveDirectorySecurityInheritance]::Descendents,
        $userClass
    )

    $matchingRules = $acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier]) |
        Where-Object {
            $_.IdentityReference -eq $rule.IdentityReference -and
            $_.ActiveDirectoryRights -eq $rule.ActiveDirectoryRights -and
            $_.AccessControlType -eq $rule.AccessControlType -and
            $_.ObjectType -eq $rule.ObjectType -and
            $_.InheritedObjectType -eq $rule.InheritedObjectType -and
            $_.InheritanceType -eq $rule.InheritanceType
        }

    if ($Grant -and -not $matchingRules) {
        $acl.AddAccessRule($rule)
        Set-Acl -Path $ouPath -AclObject $acl
    } elseif (-not $Grant -and $matchingRules) {
        foreach ($match in $matchingRules) {
            $acl.RemoveAccessRuleSpecific($match)
        }
        Set-Acl -Path $ouPath -AclObject $acl
    }

    if ($Grant) {
        Write-Output 'PASS: Lab20 Help Desk has Reset Password on descendant users of Employees.'
    } else {
        Write-Output 'PASS: The lab delegation rule has been removed from Employees.'
    }
}

function New-LabPassword {
    $bytes = [byte[]]::new(24)
    $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $generator.GetBytes($bytes)
        ConvertTo-SecureString ("La9!" + [Convert]::ToBase64String($bytes)) -AsPlainText -Force
    } finally {
        $generator.Dispose()
    }
}

function Test-PasswordReset {
    param(
        [string]$Identity,
        [pscredential]$Credential,
        [string]$DirectoryServer,
        [bool]$ShouldSucceed
    )

    try {
        Set-ADAccountPassword -Identity $Identity -Reset -NewPassword (New-LabPassword) `
            -Credential $Credential -Server $DirectoryServer
    } catch {
        # Reject unexpected failures, such as contact, authentication, or password policy errors.
        $accessDenied = $_.Exception -is [System.UnauthorizedAccessException] -or
            $_.CategoryInfo.Category -eq 'PermissionDenied' -or
            $_.FullyQualifiedErrorId -match '^ActiveDirectoryServer:(5|50|8344)(,|$)'
        if ($ShouldSucceed -or -not $accessDenied) {
            throw
        }

        Write-Output "PASS: Password reset denied for $Identity."
        return
    }

    if (-not $ShouldSucceed) {
        throw "FAIL: Help desk unexpectedly reset the password for $Identity."
    }
    Write-Output "PASS: Password reset allowed for $Identity."
}

function Test-GroupPolicyScope {
    $id = (Get-GPO -Name $gpoName).Id
    foreach ($target in @($workstations, $pilot)) {
        if (-not ((Get-GPInheritance -Target $target).InheritedGpoLinks | Where-Object GpoId -eq $id)) {
            throw "FAIL: $gpoName is missing from the active links for $target."
        }
    }

    foreach ($target in @($servers, $domain.DomainControllersContainer)) {
        if ((Get-GPInheritance -Target $target).InheritedGpoLinks | Where-Object GpoId -eq $id) {
            throw "FAIL: $gpoName reaches $target."
        }
    }
    Write-Output 'PASS: The workstation GPO reaches Workstations and Pilot, and is absent from Servers and Domain Controllers.'
}

function Test-Lab {
    param([bool]$Delegated)

    $directoryServer = $domain.PDCEmulator
    $password = New-LabPassword
    $credential = [pscredential]::new('LAB20\lab-helpdesk', $password)

    # Fresh credentials prevent the test from depending on an old session or password.
    Set-ADAccountPassword -Identity 'lab-helpdesk' -Reset -NewPassword $password -Server $directoryServer
    try {
        Enable-ADAccount -Identity 'lab-helpdesk' -Server $directoryServer
        Get-ADUser -Identity 'lab-helpdesk' -Credential $credential -Server $directoryServer | Out-Null

        Test-PasswordReset 'lab-employee' $credential $directoryServer $Delegated
        Test-PasswordReset 'lab-outside' $credential $directoryServer $false
        Test-PasswordReset 'lab-privileged' $credential $directoryServer $false
        Test-GroupPolicyScope
    } finally {
        Disable-ADAccount -Identity 'lab-helpdesk' -Server $directoryServer
        $password.Dispose()
    }
}

switch ($Action) {
    'Seed'     { Initialize-Fixtures }
    'Baseline' { Test-Lab -Delegated $false }
    'Grant'    { Set-HelpDeskDelegation -Grant $true }
    'Verify'   { Test-Lab -Delegated $true }
    'Revoke'   { Set-HelpDeskDelegation -Grant $false }
}
