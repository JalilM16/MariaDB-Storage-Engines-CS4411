# Task 4 crash test, NATIVE WINDOWS version of ..\crash_test.ps1. Run from experiments/query_and_transactions:
#     powershell -ExecutionPolicy Bypass -File .\native-win\crash_test.ps1 | Tee-Object results/results_crash.txt
#
# Same tests and SQL as the Docker version. Differences:
#   * "docker kill mdb-fin" is replaced by "taskkill /F /IM mariadbd.exe" (TerminateProcess: no shutdown,
#     no buffer flush, the same effect on the server as the SIGKILL that docker kill sends);
#   * the restart uses start_server.ps1, and the recovery messages come from data\mariadbd.err
#     instead of "docker logs";
#   * one extra read-only line before each crash shows how far the work had got when the server was
#     killed (so an unchanged total after restart cannot be mistaken for "the debit never ran").
#
# Test A: a 2-statement money transfer (debit half the accounts, then credit the other half).
#         The server is killed between the two statements, before COMMIT.
# Test B: one long UPDATE statement is killed halfway through.

$Base    = $PSScriptRoot
$Bin     = Join-Path $Base "mariadb-11.8.10-winx64\bin"
$Mariadb = Join-Path $Bin "mariadb.exe"
$ErrLog  = Join-Path $Base "data\mariadbd.err"
$ENGINES = @("InnoDB", "Aria")

function Q([string]$sql) { & $Mariadb --port=3307 --protocol=TCP -uroot -pfin -N tx -e $sql }
# Read-only peek with short timeouts, so it cannot hang on Aria's table lock
function Peek([string]$sql) {
    & $Mariadb --port=3307 --protocol=TCP -uroot -pfin -N tx -e "SET SESSION lock_wait_timeout=2; SET SESSION max_statement_time=2; SET SESSION TRANSACTION ISOLATION LEVEL READ UNCOMMITTED; $sql" 2>&1 |
        ForEach-Object { "$_" }
}
function Wait-Server {
    for ($i = 0; $i -lt 60; $i++) {
        & (Join-Path $Bin "mariadb-admin.exe") --port=3307 --protocol=TCP -uroot -pfin ping 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    Write-Host "Server did not come back within 60 s"
}
function Crash-And-Restart {
    Write-Host ">>> taskkill /F /IM mariadbd.exe  (simulated crash)"
    taskkill /F /IM mariadbd.exe | Out-Null
    Start-Sleep -Seconds 2
    & (Join-Path $Base "start_server.ps1") | Out-Null
    Wait-Server
    Write-Host ">>> server restarted"
}

$logStart = if (Test-Path $ErrLog) { (Get-Content $ErrLog).Count } else { 0 }

Wait-Server
& $Mariadb --port=3307 --protocol=TCP -uroot -pfin -e "CREATE DATABASE IF NOT EXISTS tx;"

foreach ($E in $ENGINES) {
    $T = "crash_" + $E.ToLower()

    # ---------------- Test A ----------------
    Write-Host ""
    Write-Host "=============== TEST A ($E): crash in the middle of a 2-statement transaction ==============="
    Q "DROP TABLE IF EXISTS $T; CREATE TABLE $T (id INT PRIMARY KEY, bal INT NOT NULL) ENGINE=$E; INSERT INTO $T SELECT seq, 100 FROM seq_1_to_100000;"
    Write-Host "Before: total balance =" (Q "SELECT SUM(bal) FROM $T")

    $job = Start-Job -ScriptBlock {
        param($Mariadb, $T)
        & $Mariadb --port=3307 --protocol=TCP -uroot -pfin tx -e "START TRANSACTION; UPDATE $T SET bal = bal - 10 WHERE id <= 50000; SELECT SLEEP(30); UPDATE $T SET bal = bal + 10 WHERE id > 50000; COMMIT;"
    } -ArgumentList $Mariadb, $T
    Start-Sleep -Seconds 6          # debit has run, transaction is sleeping, not committed
    Write-Host "Just before crash (READ UNCOMMITTED peek): rows debited =" (Peek "SELECT COUNT(*) FROM $T WHERE bal = 90")
    Crash-And-Restart
    Stop-Job $job; Remove-Job $job -Force

    Write-Host "After restart: total balance =" (Q "SELECT SUM(bal) FROM $T") "(expected 10000000 if atomic)"
    Write-Host "Rows debited and still debited =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 90")
    Write-Host "Rows credited                  =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 110")

    # ---------------- Test B ----------------
    Write-Host ""
    Write-Host "=============== TEST B ($E): crash in the middle of ONE long UPDATE statement ==============="
    Q "UPDATE $T SET bal = 100;"
    # The Docker version used SLEEP(0.0002) on every row (~20 s on Linux). On Windows a 0.2 ms wait is
    # rounded down to 0 ms, so that statement finished in < 1 s, before the crash (see
    # results_crash_run1_testB_invalid.txt). Sleeping 10 ms on every 50th row (2,000 sleeps) gives ~20-30 s.
    $job = Start-Job -ScriptBlock {
        param($Mariadb, $T)
        & $Mariadb --port=3307 --protocol=TCP -uroot -pfin tx -e "UPDATE $T SET bal = bal + 1 + 0 * IF(id % 50 = 0, SLEEP(0.01), 0);"
    } -ArgumentList $Mariadb, $T
    Start-Sleep -Seconds 6
    Write-Host "Just before crash (READ UNCOMMITTED peek): rows updated so far =" (Peek "SELECT COUNT(*) FROM $T WHERE bal = 101")
    Crash-And-Restart
    Stop-Job $job; Remove-Job $job -Force

    Write-Host "After restart: rows updated (bal = 101) =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 101") "of 100000"
    Write-Host "               rows untouched (bal = 100) =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 100")
}

Write-Host ""
Write-Host "=============== Recovery messages from the server log (data\mariadbd.err) ==============="
Get-Content $ErrLog | Select-Object -Skip $logStart |
    Select-String -Pattern "recover|Recover|rollback|Rolled back|Aria|crash|Starting final batch|log sequence" |
    Select-Object -Last 40
