# Task 4 crash test (run from PowerShell on Windows, in experiments/query_and_transactions):
#     powershell -ExecutionPolicy Bypass -File .\crash_test.ps1 | Tee-Object results/results_crash.txt
#
# Test A: a 2-statement money transfer (debit half the accounts, then credit the other half).
#         The container is killed between the two statements, before COMMIT.
#         InnoDB should roll the whole transaction back; Aria keeps the debit (money disappears).
# Test B: one long UPDATE statement is killed halfway through.
#         Both engines should undo the partial statement (Aria is crash-safe per statement).

$C = "mdb-fin"
$ENGINES = @("InnoDB", "Aria")

function Q([string]$sql) { docker exec $C mariadb -uroot -pfin -N tx -e $sql }
function Wait-Server {
    for ($i = 0; $i -lt 60; $i++) {
        docker exec $C mariadb-admin -uroot -pfin ping 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { return }
        Start-Sleep -Seconds 1
    }
    Write-Host "Server did not come back within 60 s"
}
function Crash-And-Restart {
    Write-Host ">>> docker kill $C  (simulated crash)"
    docker kill $C | Out-Null
    Start-Sleep -Seconds 2
    docker start $C | Out-Null
    Wait-Server
    Write-Host ">>> server restarted"
}

Wait-Server
docker exec $C mariadb -uroot -pfin -e "CREATE DATABASE IF NOT EXISTS tx;"

foreach ($E in $ENGINES) {
    $T = "crash_" + $E.ToLower()

    # ---------------- Test A ----------------
    Write-Host ""
    Write-Host "=============== TEST A ($E): crash in the middle of a 2-statement transaction ==============="
    Q "DROP TABLE IF EXISTS $T; CREATE TABLE $T (id INT PRIMARY KEY, bal INT NOT NULL) ENGINE=$E; INSERT INTO $T SELECT seq, 100 FROM seq_1_to_100000;"
    Write-Host "Before: total balance =" (Q "SELECT SUM(bal) FROM $T")

    $job = Start-Job -ScriptBlock {
        param($C, $T)
        docker exec $C mariadb -uroot -pfin tx -e "START TRANSACTION; UPDATE $T SET bal = bal - 10 WHERE id <= 50000; SELECT SLEEP(30); UPDATE $T SET bal = bal + 10 WHERE id > 50000; COMMIT;"
    } -ArgumentList $C, $T
    Start-Sleep -Seconds 6          # debit has run, transaction is sleeping, not committed
    Crash-And-Restart
    Stop-Job $job; Remove-Job $job -Force

    Write-Host "After restart: total balance =" (Q "SELECT SUM(bal) FROM $T") "(expected 10000000 if atomic)"
    Write-Host "Rows debited and still debited =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 90")
    Write-Host "Rows credited                  =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 110")

    # ---------------- Test B ----------------
    Write-Host ""
    Write-Host "=============== TEST B ($E): crash in the middle of ONE long UPDATE statement ==============="
    Q "UPDATE $T SET bal = 100;"
    # SLEEP(0.0002) per row makes the single statement run for ~20 s
    $job = Start-Job -ScriptBlock {
        param($C, $T)
        docker exec $C mariadb -uroot -pfin tx -e "UPDATE $T SET bal = bal + 1 + 0 * SLEEP(0.0002);"
    } -ArgumentList $C, $T
    Start-Sleep -Seconds 6
    Crash-And-Restart
    Stop-Job $job; Remove-Job $job -Force

    Write-Host "After restart: rows updated (bal = 101) =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 101") "of 100000"
    Write-Host "               rows untouched (bal = 100) =" (Q "SELECT COUNT(*) FROM $T WHERE bal = 100")
}

Write-Host ""
Write-Host "=============== Recovery messages from the server log ==============="
docker logs --tail 200 $C 2>&1 | Select-String -Pattern "recover|Recover|rollback|Rolled back|Aria|crash|Starting final batch|log sequence" | Select-Object -Last 40
