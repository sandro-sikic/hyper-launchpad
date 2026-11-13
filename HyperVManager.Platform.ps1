# Thin wrappers around Windows-only .NET calls. Kept separate so the logic in
# HyperVManager.Core.ps1 can be unit tested on any OS (tests mock these).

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
