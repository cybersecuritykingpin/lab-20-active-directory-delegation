#Requires -Version 5.1
#Requires -Modules ActiveDirectory

$ErrorActionPreference = 'Stop'
$domain = Get-ADDomain -Identity 'corp.example.test'
$baseDn = $domain.DistinguishedName

$expectedOus = @(
    'OU=Second Instance'
    'OU=Users,OU=Second Instance'
    'OU=Employees,OU=Users,OU=Second Instance'
    'OU=Support,OU=Users,OU=Second Instance'
    'OU=Privileged,OU=Users,OU=Second Instance'
    'OU=Workstations,OU=Second Instance'
    'OU=Pilot,OU=Workstations,OU=Second Instance'
    'OU=Servers,OU=Second Instance'
)

$ousByDn = @{}
$directoryOus = Get-ADOrganizationalUnit -Filter * -SearchBase $baseDn -SearchScope Subtree `
    -Server $domain.PDCEmulator -Properties ProtectedFromAccidentalDeletion
foreach ($ou in $directoryOus) {
    $ousByDn[$ou.DistinguishedName] = $ou
}

$failed = 0
foreach ($relativeDn in $expectedOus) {
    $dn = "$relativeDn,$baseDn"
    $ou = $ousByDn[$dn]

    if ($null -eq $ou) {
        Write-Output "FAIL  Missing at the expected path: $relativeDn"
        $failed++
    } elseif (-not $ou.ProtectedFromAccidentalDeletion) {
        Write-Output "FAIL  Enable protection from accidental deletion: $relativeDn"
        $failed++
    } else {
        Write-Output "PASS  $relativeDn"
    }
}

if ($failed -gt 0) {
    throw "$failed of $($expectedOus.Count) required OUs failed verification. Review the paths and protection settings, then rerun this script."
}

Write-Output "PASS  All $($expectedOus.Count) OUs are correctly placed and protected."
