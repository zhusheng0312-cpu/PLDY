@echo off
echo ================================================================
echo   修复 PDF 打开方式（PLDY 用）
echo ================================================================
echo.
powershell -NoProfile -ExecutionPolicy Bypass -Command "$b=Join-Path $env:APPDATA 'PLDY\pdfassoc.bak'; if(-not (Test-Path -LiteralPath $b)){Write-Host '[OK] 没有待修复的记录，PDF 打开方式是好的。'; exit}; $l=Get-Content -LiteralPath $b -Encoding Default; if($l.Count -lt 2){Remove-Item -LiteralPath $b -Force; Write-Host '[OK] 记录已清空，无需修复。'; exit}; $id=$l[0]; $val=($l[1..($l.Count-1)] -join [char]10); $k='HKCU:\Software\Classes\'+$id+'\shell\open\command'; New-Item -Path $k -Force | Out-Null; Set-ItemProperty -Path $k -Name '(default)' -Value $val; Remove-Item -LiteralPath $b -Force; Write-Host ('[OK] 已恢复: '+$id)"
echo.
echo 双击任意一个 PDF 试试能不能打开，能打开就说明修好了。
pause