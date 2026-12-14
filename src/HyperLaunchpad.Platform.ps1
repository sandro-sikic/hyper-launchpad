# Thin wrappers around Windows-only .NET calls. Kept separate so the logic in
# HyperLaunchpad.Core.ps1 can be unit tested on any OS (tests mock these).

function Add-HvmCertToStore([string]$StoreName, $Cert) {
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($StoreName, 'LocalMachine')
    $store.Open('ReadWrite')
    try {
        if (-not ($store.Certificates | Where-Object { $_.Thumbprint -eq $Cert.Thumbprint })) {
            $store.Add((New-Object System.Security.Cryptography.X509Certificates.X509Certificate2(, $Cert.RawData)))
        }
    } finally { $store.Close() }
}

# The program a Windows "App Paths" registry entry points to (installers register themselves there), or $null
function Get-HvmAppPath([string]$Exe) {
    foreach ($root in 'HKLM:', 'HKCU:') {
        $value = (Get-ItemProperty -LiteralPath "$root\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$Exe" -ErrorAction SilentlyContinue).'(default)'
        if ($value) { return "$value".Trim('"') }
    }
    $null
}

# Removes a certificate from a LocalMachine store (nothing happens when it is not there)
function Remove-HvmCertFromStore([string]$StoreName, [string]$Thumbprint) {
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($StoreName, 'LocalMachine')
    $store.Open('ReadWrite')
    try {
        foreach ($cert in @($store.Certificates | Where-Object { $_.Thumbprint -eq $Thumbprint })) { $store.Remove($cert) }
    } finally { $store.Close() }
}

# The permissions of a file or folder as plain data: the owner's SID and one entry per rule (SID, rights, allow or deny)
function Get-HvmAcl([string]$Path) {
    $acl = Get-Acl -LiteralPath $Path
    [pscustomobject]@{
        Owner = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
        Rules = @($acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]) | ForEach-Object {
            [pscustomobject]@{ Sid = $_.IdentityReference.Value; Rights = [int]$_.FileSystemRights; Allow = ($_.AccessControlType -eq 'Allow') }
        })
    }
}

# The Task Scheduler task with this name, or $null
function Get-HvmScheduledTask([string]$Name) { Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue }

# DOMAIN\user of this process
function Get-HvmCurrentUserName { [Security.Principal.WindowsIdentity]::GetCurrent().Name }

# Makes (or replaces) a task that runs $Command (Execute, Arguments, WorkingDirectory) with administrator rights when
# $User signs in. It may run on battery and is never stopped for running too long (the default limit is 3 days).
function Register-HvmLogonTask([string]$Name, $Command, [string]$User) {
    $actionArgs = @{ Execute = $Command.Execute; WorkingDirectory = $Command.WorkingDirectory }
    if ($Command.Arguments) { $actionArgs.Argument = $Command.Arguments }
    $action = New-ScheduledTaskAction @actionArgs
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $User
    $principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    [void](Register-ScheduledTask -TaskName $Name -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Starts Hyper Launchpad when you sign in (Settings > Run at startup).' -Force)
}

# Removes a task (nothing happens when it is not there)
function Unregister-HvmScheduledTask([string]$Name) {
    if (Get-ScheduledTask -TaskName $Name -ErrorAction SilentlyContinue) { Unregister-ScheduledTask -TaskName $Name -Confirm:$false }
}
