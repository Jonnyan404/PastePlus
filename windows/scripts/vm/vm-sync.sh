#!/bin/zsh
# 把 Mac 上的 windows/ 同步到虚拟机的 C:\dev\PastePlus\windows（经由共享的 ~/Downloads）。
set -e
root=${0:A:h:h:h}
rsync -a --delete --exclude bin --exclude obj --exclude publish --exclude releases --exclude .vs \
  $root/ ~/Downloads/PastePlus-win-sync/windows/
prlctl exec "Windows 11" --current-user cmd /c "robocopy Z:\Downloads\PastePlus-win-sync\windows C:\dev\PastePlus\windows /MIR /XD bin obj publish releases .vs /NFL /NDL /NJH /NJS /NP >nul & if errorlevel 8 (exit 1) else (exit 0)"
echo synced
