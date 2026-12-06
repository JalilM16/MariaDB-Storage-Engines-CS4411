# Starts the native Windows MariaDB 11.8 server (replaces `docker compose up -d`).
# The server log goes to data\mariadbd.err (the equivalent of `docker logs`).
$base = $PSScriptRoot
$bin  = Join-Path $base "mariadb-11.8.10-winx64\bin"
$ini  = Join-Path $base "data\my.ini"
$err  = Join-Path $base "data\mariadbd.err"

Start-Process -FilePath (Join-Path $bin "mariadbd.exe") `
    -ArgumentList "--defaults-file=`"$ini`"", "--log-error=`"$err`"", "--console=0" `
    -WindowStyle Hidden | Out-Null

for ($i = 0; $i -lt 60; $i++) {
    & (Join-Path $bin "mariadb-admin.exe") -uroot -pfin --port=3307 --protocol=TCP ping 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) { Write-Host "server is up"; exit 0 }
    Start-Sleep -Seconds 1
}
Write-Host "Server did not come up within 60 s; see $err"
exit 1
